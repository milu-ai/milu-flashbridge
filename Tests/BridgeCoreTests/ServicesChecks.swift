#if DEBUG
@testable import BridgeCore
import Foundation
import Darwin

private func httpReply(_ socket:SocketHandle) throws {
    try socket.prepare(timeout:4)
    var bytes = Data()
    let end = Data("\r\n\r\n".utf8)
    while !bytes.suffix(4).elementsEqual(end),bytes.count < 8192 { bytes += try socket.read(1) }
    let header = String(decoding:bytes,as:UTF8.self)
    let length = header.components(separatedBy:"\r\n").compactMap { line -> Int? in
        if line.lowercased().hasPrefix("content-length:") { return Int(line.dropFirst(15).trimmingCharacters(in:.whitespaces)) }
        return nil
    }.first ?? 0
    let data = length > 0 ? try socket.read(length):Data()
    let result:Data
    if header.hasPrefix("GET /v1/models ") {
        result = Data(#"{"data":[{"id":"example"},{"id":"ignored:cloud"}]}"#.utf8)
    } else if header.hasPrefix("POST /v1/chat/completions "),
              let json = try JSONSerialization.jsonObject(with:data) as? [String:Any],json["model"] as? String == "example",
              let chat = json["messages"] as? [[String:String]],chat.last?["content"] == "ping",chat.count >= 3 {
        result = Data(#"{"choices":[{"message":{"content":"合成响应 pong"}}]}"#.utf8)
    } else if header.hasPrefix("POST /v1/chat/completions "),
              let json = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let chat = json["messages"] as? [[String:String]],chat.count == 1,
              let prompt = chat.first?["content"], let text = prompt.components(separatedBy:"\n\n").last,
              let token = text.split(separator:" ").first, token.hasPrefix("Block") {
        if token == "Block0" { Thread.sleep(forTimeInterval:0.35) }
        result = try JSONSerialization.data(withJSONObject:["choices":[["message":["content":"reply-\(token)"]]]])
    } else if header.hasPrefix("GET /preview ") {
        result = Data(repeating:46,count:1_572_864)
    } else { throw BridgeError("测试请求异常") }
    try socket.write(Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: \(result.count)\r\n\r\n".utf8)+result)
}

extension TestCluster {
    func parallelAI(_ output:URL) throws {
        let server = try PreviewListener(queue:.global()) { socket in
            DispatchQueue.global().async { try? httpReply(socket) }
        }
        defer { withExtendedLifetime(server) {} }
        let file = temp.appendingPathComponent("分段.md")
        let text = (0..<6).map { "Block\($0) "+String(repeating:"word ",count:460)+"\n" }.joined()
        try Data(text.utf8).write(to:file)
        let config = LanguageConfig(service:.mlx,port:Int(server.port),model:"example")
        var grant = PeerAccess();grant.ai = true
        for node in nodes {
            node.localEngine(config)
            if node !== a { node.configureAccess([ids[0]:grant]) }
        }
        try ma.wait("已发现两台获授权的 AI 工作机") { $0.work.engines.values.filter { $0 == config.label }.count == 2 }
        let before = ma.state.work.answers
        for mode in [ParallelTask.summary,.translation] {
            let id = UUID()
            a.startParallel(mode,files:[file],workers:ids,destination:output,id:id)
            let batch = try batchResult(id,"处理单份文稿 · "+mode.title)
            guard let file = batch.output else { throw BridgeError(batch.issue ?? "AI 回传失败") }
            let written = try String(contentsOf:file,encoding:.utf8)
            let lines = written.components(separatedBy:"\n").filter { $0.hasPrefix("reply-") }
            try check(lines == (0..<6).map { "reply-Block\($0)" } && batch.participating == 3,"长文分发到三台，各段独立且输出顺序正确")
            try check(ma.state.work.answers == before && batch.transferred > 0,"模型请求不带聊天历史，分段结果不留在对话中")
        }
        for node in nodes { node.configureAccess([:]);node.localEngine(.init()) }
        try ma.wait("关闭测试服务后恢复模型配置") { $0.work.engines.isEmpty }
    }

    func serviceChecks() throws {
        let original = "视频素材需要备份到另一台 Mac。备份完成后请校验每份素材。\n明天由张三负责剪辑。明天需要整理会议纪要。\nProject review is ready."
        let summary = try Extract.analyze(original,maxSentences:2)
        try check(!summary.keywords.isEmpty && (1...2).contains(summary.sentences.count) && summary.sentences.allSatisfy { original.contains($0) },"离线摘要只摘取原文")
        try check(summary.actions.contains { $0.contains("张三") },"中英混合笔记提取待办候选")
        try expectFailure("忽略空白原文") { _ = try Extract.analyze(" \n") }
        let request = "GET /demo HTTP/1.1\r\nHost: localhost:4000\r\n"
        let rewritten = try LoopHTTP.firstRequest(Data((request+"\r\n").utf8),localPort:4000,target:5000)
        try check(rewritten == Data("GET /demo HTTP/1.1\r\nHost: 127.0.0.1:5000\r\n\r\n".utf8),"预览仅转到指定本机端口")
        try expectFailure("阻止跨站来源") {
            _ = try LoopHTTP.firstRequest(Data((request+"Origin: https://outside.example\r\n\r\n").utf8),localPort:4000,target:5000)
        }
        try expectFailure("拒绝 HTTP CONNECT") {
            _ = try LoopHTTP.firstRequest(Data("CONNECT /demo HTTP/1.1\r\nHost: localhost:4000\r\n\r\n".utf8),localPort:4000,target:5000)
        }
        try check(try LoopHTTP.firstRequest(Data(request.utf8),localPort:4000,target:5000) == nil,"等待分段请求头")
        guard CommandLine.arguments.contains("--loopback") else { return }
        let server = try PreviewListener(queue:.global()) { socket in
            DispatchQueue.global().async { try? httpReply(socket) }
        }
        defer { withExtendedLifetime(server) {} }
        b.publishWeb(name:"本地测试",port:Int(server.port),to:ids[0])
        try ma.wait("接收预览，默认不监听") { $0.work.web.first.map { $0.port == nil && !$0.publishing } == true }
        let key = ma.state.work.web[0].id
        try check(monitors[2].state.work.web.isEmpty,"只对指定设备发布")
        a.connectWeb(key)
        try ma.wait("创建客户端预览入口") { $0.work.web.first?.port != nil }
        let port = ma.state.work.web[0].port!
        let client = try LoopHTTP.dial(port);try client.prepare(timeout:6)
        try client.write(Data("GET /preview HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n".utf8))
        var received = Data()
        while true {
            var buffer = Data(count:8192)
            let n = buffer.withUnsafeMutableBytes { recv(client.fd,$0.baseAddress,$0.count,0) }
            if n <= 0 { break }
            received += buffer.prefix(n)
        }
        client.stop()
        try check(received.count > 1_572_864 && received.suffix(1_572_864).allSatisfy { $0 == 46 },"加密开发服务预览传输与流控")
        b.disconnectWeb(key)
        try ma.wait("停止发布关闭预览入口") { $0.work.web.isEmpty }
        var policy = PeerAccess();policy.ai = true
        let config = LanguageConfig(service:.mlx,port:Int(server.port),model:"example")
        let done = DispatchSemaphore(value:0)
        Task.detached {
            if (try? await LocalLanguage.models(config)) == ["example"] { done.signal() }
        }
        try check(done.wait(timeout:.now()+10) == .success,"读取本地模型列表并过滤云端标记")
        b.localEngine(config); b.configureAccess([ids[0]:policy])
        try ma.wait("AI 权限与引擎同步") { $0.work.engines[self.ids[1]] == config.label }
        a.ask("ping",history:[ChatTurn(question:"hi",answer:"hello")],worker:ids[1])
        try ma.wait("携带上下文的跨节点本地模型请求",timeout:12) { $0.work.answers.values.contains { $0.output == "合成响应 pong" } }
        b.configureAccess([:])
        try ma.wait("撤销后移除模型") { $0.work.engines.isEmpty && $0.work.policy[self.ids[1]]?.ai == false }
    }
}
#endif
