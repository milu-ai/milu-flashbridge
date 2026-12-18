import Foundation
import Darwin

public enum JobPhase:Equatable {
    case queued, proposing, uploading, processing, returning, finished, failed(String)
    public var complete:Bool { switch self { case .finished,.failed:return true;default:return false } }
    public var title:String {
        switch self {
        case .queued:return "等待分配"
        case .proposing:return "等待节点"
        case .uploading:return "传送素材"
        case .processing:return "处理中"
        case .returning:return "回传结果"
        case .finished:return "已完成"
        case .failed(let reason):return reason
        }
    }
}
public struct MediaJob: Identifiable, Equatable {
    public let id:UUID
    public let name:String
    public let recipe:MediaRecipe
    public var worker:String?
    public let assisting:Bool
    public let origin:String
    public let size:Int64
    public var progress:Double = 0
    public var phase:JobPhase = .queued
    public var file:URL?
    public var output:URL?
    public var resultSize:Int64?
    public var date = Date()
}

private enum JobSignal:Codable {
    case submit(UUID,MediaRecipe,String,Int64,UUID)
    case upload(UUID)
    case progress(UUID,Double)
    case result(UUID,Int64,UUID)
    case download(UUID)
    case failed(UUID,String)
    case cancel(UUID)
}

/// Mutable fields are confined to MeshNode.queue. The render task only reads captured values.
final class RenderWork: @unchecked Sendable {
    var batch: UUID?
    var inputStamp: SourceStamp?
    var resultLimit: Int64?
    var item:MediaJob
    var choices:[String]
    let folder:URL
    let inputToken:UUID
    var outputToken:UUID?
    var task:Task<Void,Never>?
    var lastUpdate = Date()
    var isLocal:Bool { !item.assisting && item.worker == item.origin }
    var otherID:String? { item.assisting ? item.origin : item.worker }
    var temporary:URL?
    var result:URL?
    init(_ info:MediaJob,choices:[String],folder:URL,token:UUID = UUID()) {
        item = info; self.choices = choices; self.folder = folder; inputToken = token
    }
}

enum LocalFiles {
    static func scratch(_ kind:String, under folder:URL = FileManager.default.temporaryDirectory) throws -> URL {
        let root = folder.appendingPathComponent(".FlashBridge-\(kind)-\(UUID().uuidString)",isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        return root
    }
    static func deliver(_ file:URL,name:String,in directory:URL) throws -> URL {
        let safe = try TextSafety.fileName(name)
        let base = (safe as NSString).deletingPathExtension
        let ext = (safe as NSString).pathExtension
        for i in 1...5000 {
            let suffix = ext.isEmpty ? "" : "."+ext
            let dest = directory.appendingPathComponent(i == 1 ? safe : "\(base) (\(i))"+suffix)
            if renamex_np(file.path,dest.path,UInt32(RENAME_EXCL)) == 0 { return dest }
            if errno != EEXIST { throw BridgeError.system("无法交付文件") }
        }
        throw BridgeError("同名文件过多")
    }
}

extension MeshNode {
    public func processMedia(_ files:[URL],recipe:MediaRecipe,workers:[String],destination:URL) {
        queue.async { [self] in
            let options = Array(Set(workers)).filter { $0 == identity.deviceID || work.remote[$0]?.compute == true }.sorted()
            guard destination.isFileURL,!options.isEmpty else { emit(.notice("请选择可用的处理节点与输出目录")); return }
            guard !files.isEmpty, files.count + work.renders.count <= 500 else { emit(.notice("单次最多处理 500 份素材")); return }
            do { try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true) }
            catch { emit(.notice("输出目录不可用")); return }
            var failed = 0
            for file in files {
                do {
                    let name = try TextSafety.fileName(file.lastPathComponent)
                    guard recipe.accepts(name) else { failed += 1; continue }
                    let source = try openSource(file)
                    try source.0.close()
                    let info = MediaJob(id:UUID(),name:name,recipe:recipe,assisting:false,origin:identity.deviceID,size:source.1.size,file:file)
                    let entry = RenderWork(info,choices:options,folder:destination.resolvingSymlinksInPath())
                    work.renders[info.id] = entry; work.renderOrder.append(info.id)
                    workEvent(.job(info))
                } catch { failed += 1 }
            }
            if failed > 0 { emit(.notice("已跳过 \(failed) 个不兼容或不可读的文件")) }
            scheduleMedia()
        }
    }

    func stopMediaDelivery(to id:String) {
        if work.parallel?.info.kind.usesAI == false { excludeParallel(id,reason:"已停止向此设备分发素材") }
        for job in Array(work.renders.values) where !job.item.assisting && job.choices.contains(id) {
            job.choices.removeAll { $0 == id }
            if job.item.worker == id || (job.item.worker == nil && job.choices.isEmpty) {
                endJob(job,error:"已停止向此设备分发素材")
            }
        }
    }

    public func cancelJob(_ id:UUID) {
        queue.async { [self] in
            if let job = work.renders[id] { endJob(job,error:"已取消",notify:true) }
        }
    }

    func scheduleMedia() {
        guard !work.isFinishing else { return }
        var occupied = Set(work.renders.values.compactMap { $0.item.worker })
        let local = identity.deviceID
        for key in work.renderOrder {
            guard let job = work.renders[key],job.item.phase == .queued, !job.item.assisting else { continue }
            let eligible = job.choices.filter { $0 == local || (peers[$0]?.info.ready == true && work.remote[$0]?.compute == true) }
            guard !eligible.isEmpty else { endJob(job,error:"所选计算节点已离线或撤销权限",notify:false); continue }
            guard let worker = eligible.first(where:{ !occupied.contains($0) }) else { continue }
            job.item.worker = worker; occupied.insert(worker)
            if worker == local { render(job) }
            else if let peer = peers[worker] {
                update(job,.proposing,0)
                peer.transmit("media",JobSignal.submit(key,job.item.recipe,job.item.name,job.item.size,job.inputToken))
            }
        }
    }

    private func update(_ job: RenderWork,_ phase:JobPhase,_ fraction:Double) {
        guard work.renders[job.item.id] === job else { return }
        job.item.phase = phase; job.item.progress = min(1,max(0,fraction))
        job.lastUpdate = Date()
        publishJob(job)
    }

    private func publishJob(_ job:RenderWork) {
        if let batch = job.batch { parallelMedia(batch, item:job.item) }
        else { workEvent(.job(job.item)) }
    }

    private func render(_ job:RenderWork) {
        guard let input = job.item.file else { endJob(job,error:"没有可用的源文件"); return }
        do {
            if let stamp = job.inputStamp, try ParallelSource.stamp(input) != stamp {
                throw BridgeError("源文件在排队期间已修改")
            }
            let target:URL
            if job.item.assisting { target = job.folder }
            else { target = try LocalFiles.scratch("Render",under:job.folder); job.temporary = target }
            let recipe = job.item.recipe
            let dest = target.appendingPathComponent(UUID().uuidString+"."+recipe.outputExtension)
            update(job,.processing,job.isLocal ? 0:0.18)
            job.task = Task.detached(priority:.userInitiated) { [weak self,weak job] in
                guard let self,let job else { return }
                do {
                    try await MediaEngine.render(recipe,input:input,output:dest) { fraction in
                        self.queue.async {
                            guard self.work.renders[job.item.id] === job else { return }
                            self.update(job,.processing,job.isLocal ? fraction : 0.18+fraction*0.66)
                            if job.item.assisting {
                                self.peers[job.item.origin]?.transmit("media",JobSignal.progress(job.item.id,fraction))
                            }
                        }
                    }
                    self.queue.async { self.rendered(job,file:dest) }
                } catch {
                    self.queue.async { self.endJob(job,error:error.localizedDescription) }
                }
            }
        } catch { endJob(job,error:error.localizedDescription) }
    }

    private func rendered(_ job:RenderWork,file:URL) {
        guard work.renders[job.item.id] === job else { return }
        do {
            job.task = nil
            if let stamp = job.inputStamp, let source = job.item.file, try ParallelSource.stamp(source) != stamp {
                throw BridgeError("处理期间源文件已修改")
            }
            guard let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize else { throw BridgeError("结果文件不可用") }
            job.item.resultSize = Int64(size)
            if job.item.assisting,let peer = peers[job.item.origin] {
                let token = UUID()
                job.outputToken = token; job.result = file; update(job,.returning,0.84)
                peer.transmit("media",JobSignal.result(job.item.id,Int64(size),token))
            } else if job.isLocal {
                job.item.output = try LocalFiles.deliver(file,name:job.item.recipe.outputName(job.item.name),in:job.folder)
                endJob(job)
            } else { throw BridgeError("请求方已离线") }
        } catch { endJob(job,error:error.localizedDescription) }
    }

    private func routeProgress(_ job:RenderWork,flow:TransferInfo,returning:Bool) {
        guard work.renders[job.item.id] === job else { return }
        switch flow.status {
        case .stopped(let reason): endJob(job,error:reason)
        case .complete:
            if returning {
                if flow.incoming { job.item.output = flow.url }
                endJob(job)
            } else if flow.incoming {
                job.item.file = flow.url; render(job)
            } else if job.item.phase == .uploading { update(job,.processing,0.18) }
        default:
            if returning { update(job,.returning,0.84+0.16*flow.progress) }
            else if job.item.phase == .uploading { update(job,.uploading,0.18*flow.progress) }
        }
    }

    func receiveJob(_ data:Data,peer:Peer) throws {
        let message = try JSONDecoder().decode(JobSignal.self,from:data)
        let id = peer.info.id
        switch message {
        case .submit(let key,let recipe,let name,let size,let token):
            guard work.access[id]?.compute == true, work.renders[key] == nil,recipe.accepts(name),
                  !work.renders.values.contains(where: { $0.item.worker == identity.deviceID }),
                  name == (try? TextSafety.fileName(name)),size > 0, size <= 536_870_912_000 else {
                peer.transmit("media",JobSignal.failed(key,"节点忙碌、未获授权或素材不兼容")); return
            }
            do {
                let space = try DiskSpace.available(at:FileManager.default.temporaryDirectory)
                guard space >= size+max(64_000_000,size/3) else { throw BridgeError("计算节点可用空间不足") }
                let root = try LocalFiles.scratch("Worker")
                let info = MediaJob(id:key,name:name,recipe:recipe,worker:identity.deviceID,assisting:true,origin:id,size:size,phase:.uploading)
                let job = RenderWork(info,choices:[],folder:root,token:token)
                job.temporary = root; work.renders[key] = job; workEvent(.job(info))
                try reserve(token,from:peer,name:name,size:size,at:root) { [weak self,weak job] flow in
                    if let job { self?.routeProgress(job,flow:flow,returning:false) }
                }
                peer.transmit("media",JobSignal.upload(key))
            } catch {
                if let job = work.renders[key] { endJob(job,error:error.localizedDescription) }
                else { peer.transmit("media",JobSignal.failed(key,"工作目录不可用或空间不足")) }
            }
        case .upload(let key):
            guard let job = work.renders[key], !job.item.assisting, job.item.worker == id,
                  job.item.phase == .proposing,let source = job.item.file else { return }
            update(job,.uploading,0)
            do {
                try push(source,token:job.inputToken,name:job.item.name,to:peer,expected:job.inputStamp) { [weak self,weak job] flow in
                    if let job { self?.routeProgress(job,flow:flow,returning:false) }
                }
            } catch { endJob(job,error:error.localizedDescription) }
        case .progress(let key,let progress):
            guard let job = work.renders[key], !job.item.assisting,job.item.worker == id,
                  [.processing,.uploading].contains(job.item.phase),(0...1).contains(progress) else { return }
            update(job,.processing,0.18+progress*0.66)
        case .result(let key,let bytes,let token):
            guard let job = work.renders[key], !job.item.assisting,job.item.worker == id,
                  [.processing,.uploading].contains(job.item.phase),bytes > 0,bytes < 4_000_000_000_000 else { return }
            do {
                if let limit = job.resultLimit, bytes > limit { throw BridgeError("返回分片过大") }
                job.item.resultSize = bytes; job.outputToken = token
                try reserve(token,from:peer,name:job.item.recipe.outputName(job.item.name),size:bytes,at:job.folder) { [weak self,weak job] flow in
                    if let job { self?.routeProgress(job,flow:flow,returning:true) }
                }
                update(job,.returning,0.84)
                peer.transmit("media",JobSignal.download(key))
            } catch { endJob(job,error:error.localizedDescription) }
        case .download(let key):
            guard let job = work.renders[key],job.item.assisting,job.item.origin == id,let source = job.result,
                  let token = job.outputToken,flows[token] == nil else { return }
            do {
                try push(source,token:token,name:job.item.recipe.outputName(job.item.name),to:peer) { [weak self,weak job] flow in
                    if let job { self?.routeProgress(job,flow:flow,returning:true) }
                }
            } catch { endJob(job,error:error.localizedDescription) }
        case .failed(let key,let text):
            if let job = work.renders[key],job.otherID == id { endJob(job,error:TextSafety.label(text,limit:160),notify:false) }
        case .cancel(let key):
            if let job = work.renders[key],job.otherID == id { endJob(job,error:"对方已取消",notify:false) }
        }
    }

    func endJob(_ job:RenderWork,error:String? = nil,notify:Bool = true) {
        let id = job.item.id
        guard work.renders[id] === job else { return }
        work.renders[id] = nil
        work.renderOrder.removeAll { $0 == id }
        job.task?.cancel(); job.task = nil
        cancelManaged(job.inputToken)
        if let token = job.outputToken { cancelManaged(token) }
        if let error {
            job.item.phase = .failed(TextSafety.label(error,limit:160))
            if notify,let peer = job.otherID.flatMap({ peers[$0] }) {
                peer.transmit("media",JobSignal.failed(id,TextSafety.label(error,limit:160)))
            }
        } else { job.item.phase = .finished; job.item.progress = 1 }
        if let temp = job.temporary { try? FileManager.default.removeItem(at:temp) }
        if job.item.assisting { job.item.file = nil }
        publishJob(job)
        // Wait for the receiver's file acknowledgement to leave before issuing
        // another job to this worker.
        queue.asyncAfter(deadline:.now()+0.08) { [weak self] in self?.scheduleMedia() }
    }
}
