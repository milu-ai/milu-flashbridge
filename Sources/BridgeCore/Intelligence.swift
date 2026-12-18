import Foundation
#if canImport(FoundationModels) && arch(arm64)
import FoundationModels
#endif

public enum LanguageBackend:String,Sendable,Codable,Identifiable,CaseIterable {
    case apple = "Apple 设备端模型"
    case ollama = "Ollama"
    case studio = "LM Studio"
    case mlx = "MLX / 本地兼容服务"
    public var id:String { rawValue }
    public var port:Int {
        switch self { case .apple:return 0;case .ollama:return 11434;case .studio:return 1234;case .mlx:return 8080 }
    }
}

public struct LanguageConfig:Codable,Equatable,Sendable {
    public var service:LanguageBackend
    public var port:Int
    public var model:String
    public init(service:LanguageBackend = .apple,port:Int = 0,model:String = "") {
        self.service = service;self.port = port;self.model = model
    }
    public var configured:Bool {
        service == .apple ? LocalLanguage.appleStatus == nil :
            (1024...65535).contains(port) && !model.isEmpty && !model.lowercased().contains(":cloud")
    }
    public var label:String {
        if service == .apple { return service.rawValue }
        return service.rawValue + (model.isEmpty ? " · 待配置" : " · " + TextSafety.label(model,limit:70))
    }
}

public struct ChatTurn:Codable,Equatable,Sendable {
    public let question:String
    public let answer:String
    public init(question:String,answer:String) { self.question = question; self.answer = answer }
}

public struct Answer:Identifiable,Equatable {
    public let id:UUID
    public let peerID:String
    public let question:String
    public var engine:String
    public var output:String?
    public var error:String?
    public var duration:Double = 0
    public var pending:Bool { error == nil && output == nil }
}

private final class NoRedirects:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,
                    willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void) {
        completionHandler(nil)
    }
}

public enum LocalLanguage {
    public static var appleStatus:String? {
        #if canImport(FoundationModels) && arch(arm64)
        if #available(macOS 26.0,*) {
            switch SystemLanguageModel.default.availability {
            case .available: return nil
            case .unavailable(.deviceNotEligible): return "此设备或地区不支持系统模型"
            case .unavailable(.appleIntelligenceNotEnabled): return "请在系统设置中启用 Apple 智能"
            case .unavailable(.modelNotReady):return "设备端模型尚未下载完成"
            default:return "设备端模型暂不可用"
            }
        }
        #endif
        return "需要支持 Apple 智能的 Apple 芯片 Mac 和 macOS 26+"
    }

    static func fetch(_ config:LanguageConfig,_ path:String,body:[String:Any]? = nil) async throws -> Data {
        guard config.service != .apple, (1024...65535).contains(config.port),
              let url = URL(string:"http://127.0.0.1:\(config.port)/v1/\(path)") else { throw BridgeError("本地服务端口无效") }
        let settings = URLSessionConfiguration.ephemeral
        settings.connectionProxyDictionary = [:]
        settings.httpCookieStorage = nil;settings.urlCache = nil;settings.urlCredentialStorage = nil
        settings.timeoutIntervalForRequest = body == nil ? 8:180
        settings.timeoutIntervalForResource = body == nil ? 8:240
        let session = URLSession(configuration:settings,delegate:NoRedirects(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url:url)
        if let body {
            request.httpMethod = "POST";request.setValue("application/json",forHTTPHeaderField:"Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject:body)
        }
        let (stream,response) = try await session.bytes(for:request)
        guard let response = response as? HTTPURLResponse,(200..<300).contains(response.statusCode) else {
            throw BridgeError("本地推理服务响应异常，请检查端口、模型和授权设置")
        }
        var buffer = Data()
        for try await byte in stream {
            if buffer.count >= 2_097_152 { throw BridgeError("本地响应过大") }
            buffer.append(byte)
        }
        return buffer
    }
    public static func models(_ config:LanguageConfig) async throws -> [String] {
        if config.service == .apple {
            if let issue = appleStatus { throw BridgeError(issue) }
            return [config.service.rawValue]
        }
        let data = try await fetch(config,"models")
        struct Row:Decodable { let id:String }
        struct Response:Decodable { let data:[Row] }
        let list = try JSONDecoder().decode(Response.self,from:data).data.prefix(300)
            .map(\.id).filter { !$0.isEmpty && $0.utf8.count <= 256 && !$0.lowercased().contains(":cloud") }
        guard !list.isEmpty else { throw BridgeError("本地服务没有列出可用模型") }
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }
    }

    public static func reply(_ question:String,history:[ChatTurn],using config:LanguageConfig) async throws -> String {
        guard !question.isEmpty,question.utf8.count <= 24_576,history.count <= 6,
              history.reduce(0, { $0+$1.question.utf8.count+$1.answer.utf8.count }) <= 35_000
        else { throw BridgeError("本轮上下文过长，请新建对话或缩短内容") }
        if config.service == .apple {
            #if canImport(FoundationModels) && arch(arm64)
            if #available(macOS 26.0,*) {
                if let issue = appleStatus { throw BridgeError(issue) }
                let session = LanguageModelSession(model:SystemLanguageModel.default)
                let prior = history.suffix(2).map { "用户\n\($0.question)\n助手\n\($0.answer)" }.joined(separator:"\n")
                let prompt = prior.isEmpty ? question : prior + "\n用户\n" + question
                let value = try await session.respond(to:prompt)
                return value.content
            }
            #endif
            throw BridgeError("本机系统模型不可用，请选用已运行的本地服务")
        }
        guard !config.model.isEmpty,!config.model.lowercased().contains(":cloud"),config.model.utf8.count <= 256 else {
            throw BridgeError("请在计算节点上选择本地模型")
        }
        var messages = history.flatMap { [["role":"user","content":$0.question],["role":"assistant","content":$0.answer]] }
        messages.append(["role":"user","content":question])
        let result = try await fetch(config,"chat/completions",body:["model":config.model,"messages":messages,"stream":false,"max_tokens":2048])
        struct Message:Decodable { let content:String }
        struct Choice:Decodable { let message:Message }
        struct Response:Decodable { let choices:[Choice] }
        guard let text = try JSONDecoder().decode(Response.self,from:result).choices.first?.message.content,
              !text.isEmpty else { throw BridgeError("模型没有返回文字") }
        return text
    }
}

private enum Inference:Codable {
    case engine(String?)
    case request(UUID,String,[ChatTurn])
    case output(UUID,String)
    case issue(UUID,String)
    case cancel(UUID)
}

final class InferenceTask {
    var batch: UUID?
    let key:UUID
    let peer:String
    let start = Date()
    var item:Answer?
    var task:Task<Void,Never>?
    init(_ key:UUID,peer:String,item:Answer?) { self.key = key;self.peer = peer;self.item = item }
}

extension MeshNode {
    public func localEngine(_ config:LanguageConfig) {
        queue.async { [self] in
            if work.ai != config,work.parallel?.info.kind.usesAI == true {
                excludeParallel(identity.deviceID,reason:"本机模型已更改")
            }
            work.ai = config
            for peer in peers.values { announceEngine(peer) }
        }
    }
    func announceEngine(_ peer:Peer) {
        let available = work.access[peer.info.id]?.ai == true && work.ai.configured
        peer.transmit("ai",Inference.engine(available ? work.ai.label:nil))
    }
    public func ask(_ question:String,history:[ChatTurn],worker:String) {
        queue.async { [self] in
            guard work.inference.count < 8, question.utf8.count <= 24_576,history.count <= 6 else {
                emit(.notice("内容过长或当前任务太多"));return
            }
            let local = worker == identity.deviceID
            guard local || (work.remote[worker]?.ai == true && peers[worker]?.info.ready == true) else {
                emit(.notice("该节点未授权使用本地 AI"));return
            }
            let key = UUID()
            let item = Answer(id:key,peerID:worker,question:question,engine:local ? work.ai.label : work.engines[worker] ?? "远程模型")
            let request = InferenceTask(key,peer:worker,item:item)
            work.inference[key] = request;workEvent(.answer(item))
            if local { runAI(key,question:question,history:history) }
            else { peers[worker]?.transmit("ai",Inference.request(key,question,history)) }
        }
    }

    func requestParallelAI(_ key:UUID, batch:UUID, question:String, worker:String) {
        let local = worker == identity.deviceID
        let item = Answer(id:key,peerID:worker,question:question,engine:local ? work.ai.label : work.engines[worker] ?? "远程模型")
        let request = InferenceTask(key,peer:worker,item:item)
        request.batch = batch
        work.inference[key] = request
        if local { runAI(key,question:question,history:[]) }
        else { peers[worker]?.transmit("ai", Inference.request(key,question,[])) }
    }

    private func runAI(_ key:UUID,question:String,history:[ChatTurn]) {
        guard let pending = work.inference[key] else { return }
        let config = work.ai
        pending.task = Task.detached(priority:.userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let output = try await LocalLanguage.reply(question,history:history,using:config)
                let text = String(output.prefix(20_000))
                self.queue.async { self.finishAI(key,answer:text) }
            } catch {
                let issue = TextSafety.label(error.localizedDescription,limit:160)
                self.queue.async { self.finishAI(key,error:issue) }
            }
        }
    }
    public func cancelAI(_ key:UUID) {
        queue.async { [self] in
            stopInference(key,reason:"已停止")
        }
    }

    func stopInference(_ key:UUID,reason:String) {
        if let entry = work.inference[key],entry.item != nil { peers[entry.peer]?.transmit("ai",Inference.cancel(key)) }
        finishAI(key,error:reason)
    }

    func finishAI(_ key:UUID,answer:String? = nil,error:String? = nil) {
        guard let entry = work.inference.removeValue(forKey:key) else { return }
        if error != nil { entry.task?.cancel() }
        if var item = entry.item {
            item.duration = Date().timeIntervalSince(entry.start)
            item.output = answer;item.error = error
            if let batch = entry.batch { parallelAnswer(batch, item:item) }
            else { workEvent(.answer(item)) }
        } else {
            if let answer { peers[entry.peer]?.transmit("ai",Inference.output(key,answer)) }
            else { peers[entry.peer]?.transmit("ai",Inference.issue(key,"节点推理失败，请在对方检查模型与服务状态")) }
            workEvent(.servingAI(entry.peer,key,false))
        }
    }

    func receiveInference(_ data:Data,peer:Peer) throws {
        let id = peer.info.id
        switch try JSONDecoder().decode(Inference.self,from:data) {
        case .engine(let label):
            let active = work.remote[id]?.ai == true ? label.map { TextSafety.label($0,limit:110) }:nil
            if let previous = work.engines[id], previous != active, work.parallel?.info.kind.usesAI == true {
                excludeParallel(id,reason:"对方更改或关闭了模型")
            }
            work.engines[id] = active; workEvent(.engine(id,active))
        case .request(let key,let text,let history):
            guard work.access[id]?.ai == true, work.inference[key] == nil,work.inference.count < 4,
                  !work.inference.values.contains(where:{ $0.item == nil }) else {
                peer.transmit("ai",Inference.issue(key,"计算节点未授权或正在处理其他请求")); return
            }
            work.inference[key] = InferenceTask(key,peer:id,item:nil)
            workEvent(.servingAI(id,key,true))
            runAI(key,question:text,history:history)
        case .output(let key,let reply):
            if work.inference[key]?.peer == id,work.inference[key]?.item != nil { finishAI(key,answer:String(reply.prefix(20_000))) }
        case .issue(let key,let text):
            if work.inference[key]?.peer == id, work.inference[key]?.item != nil { finishAI(key,error:TextSafety.label(text,limit:160)) }
        case .cancel(let key):
            if work.inference[key]?.peer == id,work.inference[key]?.item == nil { finishAI(key,error:"已取消") }
        }
    }
}
