import Foundation
import Darwin
import CryptoKit

struct SourceStamp: Equatable {
    let device: dev_t
    let inode: ino_t
    let modified: Int
    let ns: Int
    let size: Int64
    init?(_ file: FileHandle) {
        var statbuf = stat()
        guard fstat(file.fileDescriptor,&statbuf) == 0, statbuf.st_mode & S_IFMT == S_IFREG else { return nil }
        device = statbuf.st_dev; inode = statbuf.st_ino; modified = statbuf.st_mtimespec.tv_sec
        ns = statbuf.st_mtimespec.tv_nsec; size = statbuf.st_size
    }
}

struct FilePromise {
    let peer: String
    let name: String
    let bytes: Int64
    let root: URL
    let callback: (TransferInfo) -> Void
}

extension MeshNode {
    func changed(_ flow:Transfer) {
        if let callback = flow.callback { callback(flow.info) }
        else { emit(.transfer(flow.info)) }
    }

    /// Only an already authorized job can reserve a destination and transfer ID.
    /// A remote peer cannot select a path or turn a regular file into a job.
    func reserve(_ id: UUID, from peer: Peer, name:String, size:Int64, at folder:URL,
                 callback:@escaping (TransferInfo) -> Void) throws {
        guard managed[id] == nil, flows[id] == nil, downloads[id] == nil, managed.count < 12,
              size >= 0, size <= 1_125_899_906_842_624, try TextSafety.fileName(name) == name else {
            throw BridgeError("不能预留传输任务")
        }
        managed[id] = FilePromise(peer:peer.info.id,name:name,bytes:size,root:folder,callback:callback)
    }

    func push(_ file: URL, token: UUID, name: String, to peer: Peer, expected:SourceStamp? = nil,
              callback:@escaping (TransferInfo) -> Void) throws {
        guard peer.info.ready, peer.info.advanced, peers[peer.info.id] === peer,
              flows.count < 30, flows[token] == nil, managed[token] == nil,
              try TextSafety.fileName(name) == name else { throw BridgeError("任务通道不可用") }
        let source = try openSource(file)
        if let expected, expected != source.1 { throw BridgeError("排队期间源文件已修改") }
        let info = TransferInfo(id:token,peerID:peer.info.id,name:name,size:source.1.size,incoming:false,test:false,url:file)
        let flow = Transfer(info:info)
        flow.handle = source.0; flow.stamp = source.1; flow.callback = callback
        flows[token] = flow
        peer.send(Control(.offer,token,text:name,value:info.size,details:["managed"]))
    }

    func cancelManaged(_ token:UUID) {
        managed.removeValue(forKey:token)
        if let flow = flows[token], flow.callback != nil {
            flow.callback = { _ in }
            cancelInternal(flow,reason:"任务已停止",notify:true)
        }
    }
    func openSource(_ url:URL) throws -> (FileHandle,SourceStamp) {
        try Self.openRegularFile(url)
    }
    static func openRegularFile(_ url:URL) throws -> (FileHandle,SourceStamp) {
        guard url.isFileURL else { throw BridgeError("请选择本机文件") }
        let fd = open(url.path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
        guard fd >= 0 else { throw BridgeError.system("无法打开文件") }
        let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        guard let stamp = SourceStamp(file) else { throw BridgeError("只能发送普通文件") }
        return (file,stamp)
    }
    public func pauseFile(_ id: UUID) {
        queue.async { [self] in
            guard let flow = flows[id], let peer = peers[flow.info.peerID], peer.info.advanced,
                  flow.canContinue, [.queued,.active].contains(flow.info.status) else { return }
            suspend(flow,offline:false)
            peer.send(Control(.hold,id))
        }
    }
    func suspend(_ flow:Transfer,offline:Bool) {
        flow.turn = UUID()
        flow.info.status = offline ? .interrupted : .paused
        flow.info.bytesPerSecond = 0; flow.updated = Date()
        changed(flow)
    }
    public func resumeFile(_ id:UUID) {
        queue.async { [self] in
            guard let flow = flows[id],flow.canContinue,let peer = peers[flow.info.peerID],peer.info.ready,
                  peer.info.advanced,[.paused,.interrupted].contains(flow.info.status) else { return }
            if flow.info.incoming { acceptTurn(flow,peer:peer) }
            else { peer.send(Control(.proceed,id)) }
        }
    }

    func acceptTurn(_ flow:Transfer,peer:Peer) {
        let modern = peer.info.advanced && flow.canContinue
        guard flow.info.incoming, flow.handle != nil || flow.info.test else { return }
        flow.turn = modern ? UUID() : flow.info.id
        flow.info.resumeOffset = flow.info.bytes
        flow.info.status = .queued; flow.updated = Date(); flow.lastProgress = 0
        changed(flow)
        peer.send(Control(.accept,flow.info.id,text:modern ? flow.turn.uuidString : nil,value:flow.info.bytes))
    }

    func handleTurn(_ command: Control, flow: Transfer, peer: Peer) throws {
        switch command.kind {
        case .hold:
            if flow.canContinue, [.active,.queued,.interrupted].contains(flow.info.status) { suspend(flow,offline:false) }
        case .relink,.proceed:
            guard peer.info.advanced, flow.info.incoming, flow.canContinue else { return }
            if command.kind == .relink {
                guard flow.info.name == command.text, flow.info.size == command.value else {
                    cancelInternal(flow,reason:"续传文件不匹配",notify:true); return
                }
                if flow.info.status == .paused { peer.send(Control(.hold,flow.info.id)); return }
            }
            if [.interrupted,.paused].contains(flow.info.status) { acceptTurn(flow,peer:peer) }
        case .accept:
            guard !flow.info.incoming, [.waiting,.interrupted,.paused].contains(flow.info.status) else { return }
            let offset = command.value ?? 0
            guard offset >= 0, offset <= flow.info.size, offset == 0 || flow.canContinue,
                  flow.info.status != .waiting || offset == 0 else { throw BridgeError("续传位置超出文件大小") }
            flow.turn = (peer.info.advanced && flow.canContinue ? command.text.flatMap(UUID.init(uuidString:)) : nil) ?? flow.info.id
            flow.info.bytes = offset; flow.info.resumeOffset = offset
            flow.info.status = .queued; flow.updated = Date(); flow.lastProgress = 0
            changed(flow); sendChunks(flow,peer:peer)
        case .begin:
            guard flow.info.incoming, flow.info.status == .queued,
                  command.details?.first == flow.turn.uuidString || (flow.info.id == flow.turn && command.details == nil) else { return }
            flow.info.status = .active
            flow.start = ProcessInfo.processInfo.systemUptime; flow.updated = Date()
            changed(flow)
        default: break
        }
    }

    /// A fresh stream identifier on each resume discards in-flight blocks
    /// from earlier turns. Rebuild SHA-256 from the nearest local checkpoint.
    func sendChunks(_ flow: Transfer, peer: Peer) {
        let info = flow.info, token = info.id, handle = flow.handle, turn = flow.turn
        let header = withUnsafeBytes(of: turn.uuid) { Data([1]) + Data($0) }
        let checkpoint = flow.checkpoints.last(where:{ $0.0 <= info.resumeOffset })
        let initialStamp = flow.stamp
        peer.files.async { [weak self] in
            guard let self else { return }
            let chunk = 524_288
            let buffer = info.test ? Data(repeating:0xA9,count:chunk) : Data()
            var bytes: Int64 = checkpoint?.0 ?? 0
            var hash = checkpoint?.1 ?? SHA256()
            func read(_ n:Int) throws -> Data {
                if info.test { return buffer.prefix(n) }
                guard let handle else { throw BridgeError("源文件不可读") }
                var data = Data(count:n)
                let count = data.withUnsafeMutableBytes { pread(handle.fileDescriptor,$0.baseAddress,n,bytes) }
                guard count > 0 else { throw BridgeError("源文件内容已改变") }
                data.count = count
                hash.update(data:data)
                return data
            }
            func valid() -> Bool { self.flows[token] === flow && flow.turn == turn && self.peers[info.peerID] === peer }
            do {
                guard self.queue.sync(execute:valid) else { return }
                if let handle, let initialStamp, SourceStamp(handle) != initialStamp { throw BridgeError("源文件已修改，请重新发送") }
                while bytes < info.resumeOffset {
                    let data = try read(min(chunk,Int(info.resumeOffset-bytes)))
                    bytes += Int64(data.count)
                    if !self.queue.sync(execute:valid) { return }
                }
                guard self.queue.sync(execute:{
                    guard valid() else { return false }
                    flow.info.status = .active; flow.start = ProcessInfo.processInfo.systemUptime; flow.updated = Date()
                    self.changed(flow); return true
                }) else { return }
                let details = turn == token ? nil : [turn.uuidString]
                try peer.session.write(Control(.begin,token,details:details).packet())
                while bytes < info.size {
                    let data = try read(min(chunk,Int(info.size-bytes)))
                    try peer.session.write(header + data)
                    bytes += Int64(data.count)
                    let active = self.queue.sync { () -> Bool in
                        guard valid() else { return false }
                        if flow.canContinue && bytes - (flow.checkpoints.last?.0 ?? 0) >= 8*1_048_576 {
                            flow.checkpoints.append((bytes,hash))
                            if flow.checkpoints.count > 16 { flow.checkpoints.removeFirst() }
                        }
                        if flow.record(data.count) { self.changed(flow) }
                        return true
                    }
                    if !active { return }
                }
                if let handle, let initialStamp, SourceStamp(handle) != initialStamp { throw BridgeError("发送期间源文件已修改") }
                let digest = info.test ? nil : Data(hash.finalize()).hex
                self.queue.sync {
                    guard valid() else { return }
                    flow.info.status = .verifying; flow.info.digest = digest
                    self.changed(flow)
                    peer.send(Control(.end, token, text:digest,details:details))
                }
            } catch {
                self.queue.sync {
                    guard valid() else { return }
                    if flow.canContinue && (error.localizedDescription.contains("中断") || error.localizedDescription.contains("连接已关闭")) {
                        self.suspend(flow,offline:true)
                    } else { self.cancelInternal(flow,reason:error.localizedDescription,notify:true) }
                }
            }
        }
    }
}
