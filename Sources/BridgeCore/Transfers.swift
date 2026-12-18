import Foundation
import CryptoKit
import Darwin

public enum TransferStatus: Equatable {
    case waiting, queued, active, paused, interrupted, verifying, complete, stopped(String)
    public var finished: Bool {
        switch self {
        case .complete, .stopped: return true
        default: return false
        }
    }
    public var label: String {
        switch self {
        case .waiting: return "等待确认"
        case .queued: return "排队中"
        case .paused: return "已暂停"
        case .interrupted: return "等待重连"
        case .active: return "传输中"
        case .verifying: return "正在校验"
        case .complete: return "已完成"
        case .stopped(let text): return text
        }
    }
}

public struct TransferInfo: Identifiable, Equatable {
    public let id: UUID
    public let peerID: String
    public let name: String
    public let size: Int64
    public let incoming: Bool
    public let test: Bool
    public var progress: Double { size > 0 ? min(1, Double(bytes) / Double(size)) : (status == .complete ? 1 : 0) }
    public var bytes: Int64 = 0
    public var bytesPerSecond: Double = 0
    public var url: URL?
    public var status: TransferStatus = .waiting
    public var digest: String?
    public var resumeOffset: Int64 = 0
    public var resumable = false
}

final class Transfer {
    var info: TransferInfo
    var handle: FileHandle?
    var temporary: URL?
    var destination: URL?
    var sourceFolder: UUID?
    var hash = SHA256()
    var stamp: SourceStamp?
    var turn: UUID
    var checkpoints: [(Int64,SHA256)] = []
    var callback: ((TransferInfo) -> Void)?
    var canContinue: Bool { info.resumable && callback == nil && !info.test && sourceFolder == nil }
    var start = ProcessInfo.processInfo.systemUptime
    var lastProgress: TimeInterval = 0
    var updated = Date()
    var expired: Bool {
        switch info.status {
        case .queued,.paused: return false
        case .interrupted: return Date().timeIntervalSince(updated) > 3600
        default: return Date().timeIntervalSince(updated) > (info.status == .waiting ? 300 : 120)
        }
    }
    init(info: TransferInfo) { self.info = info; self.turn = info.id }

    func record(_ bytes: Int, final: Bool = false) -> Bool {
        info.bytes += Int64(bytes)
        updated = Date()
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastProgress < 0.12 && !final { return false }
        lastProgress = now
        info.bytesPerSecond = Double(info.bytes-info.resumeOffset) / max(0.001, now - start)
        return true
    }

    func discard() {
        try? handle?.close(); handle = nil
        if let file = temporary { try? FileManager.default.removeItem(at: file); temporary = nil }
    }
    deinit { discard() }
}

extension MeshNode {
    public func sendFile(_ source: URL, to id: String) { sendFile(source,toDevices:[id]) }

    public func sendFile(_ source:URL, toDevices ids:[String], opened:(()->Void)? = nil) {
        queue.async { [self] in
            defer { opened?() }
            for id in Set(ids) {
            do {
                guard let peer = peers[id], peer.info.ready else { throw BridgeError("请先连接并完成配对") }
                guard flows.count < 30 else { throw BridgeError("等待中的任务过多，请先完成已有传输") }
                let safe = try TextSafety.fileName(source.lastPathComponent)
                let input = try openSource(source)
                let size = input.1.size
                var info = TransferInfo(id: UUID(), peerID: id, name: safe, size: Int64(size), incoming: false, test: false, url: source)
                info.resumable = peer.info.advanced
                let flow = Transfer(info: info)
                flow.handle = input.0; flow.stamp = input.1
                flows[info.id] = flow; emit(.transfer(info))
                peer.send(Control(.offer, info.id, text: safe, value: info.size, details: peer.info.advanced ? ["continuity"] : nil))
            } catch { emit(.notice(error.localizedDescription)) }
            }
        }
    }

    public func benchmark(_ id: String, megabytes: Int = 128) {
        queue.async { [self] in
            guard let peer = peers[id], peer.info.ready else { emit(.notice("请先选择已配对的 Mac")); return }
            guard !flows.values.contains(where: { $0.info.test && $0.info.peerID == id }) else { emit(.notice("正在测速")); return }
            let size = Int64(max(1, min(megabytes, 512))) * 1_048_576
            let item = TransferInfo(id: UUID(), peerID: id, name: "链路测速", size: size, incoming: false, test: true)
            flows[item.id] = Transfer(info: item)
            emit(.transfer(item)); peer.send(Control(.test, item.id, value: size))
        }
    }

    public func accept(_ token: UUID, directory: URL) {
        queue.async { [self] in
            guard let flow = flows[token], flow.info.incoming, flow.info.status == .waiting,
                  let peer = peers[flow.info.peerID] else { return }
            do {
                guard directory.isFileURL else { throw BridgeError("请选择本机接收目录") }
                let manager = FileManager.default
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                let root = directory.resolvingSymlinksInPath()
                let volume = try root.resourceValues(forKeys: [.isDirectoryKey])
                guard volume.isDirectory == true else { throw BridgeError("接收位置不是文件夹") }
                if let available = try? DiskSpace.available(at:root), available < flow.info.size {
                    throw BridgeError("磁盘可用空间不足")
                }
                let staging = root.appendingPathComponent(".flashbridge-\(UUID().uuidString).part")
                let fd = open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard fd >= 0 else { throw BridgeError.system("无法创建接收文件") }
                flow.handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                flow.temporary = staging; flow.destination = root
                acceptTurn(flow,peer:peer)
            } catch { cancelInternal(flow, reason: error.localizedDescription, notify: true) }
        }
    }

    public func cancel(_ token: UUID) {
        queue.async { [self] in
            guard let flow = flows[token] else { return }
            cancelInternal(flow, reason: "已取消", notify: true)
        }
    }

    func cancelInternal(_ flow: Transfer, reason: String, notify: Bool) {
        guard flows.removeValue(forKey: flow.info.id) != nil else { return }
        // The other end may see our control frame immediately. Retire incoming
        // staging files before either observers or the sender see completion.
        if flow.info.incoming { flow.discard() }
        if notify { peers[flow.info.peerID]?.send(Control(.cancel, flow.info.id)) }
        flow.info.status = .stopped(reason)
        changed(flow)
        // Outbound handles are kept alive by the background reader until it observes cancellation.
    }

    func receiveTransfer(_ command: Control, peer: Peer) throws {
        guard let token = command.token else { throw BridgeError("缺少传输编号") }
        let id = peer.info.id
        if command.kind == .offer || command.kind == .test {
            let test = command.kind == .test
            guard let size = command.value, size >= 0, flows[token] == nil,
                  flows.count < 30, size <= (test ? 536_870_912 : 1_125_899_906_842_624),
                  !test || !flows.values.contains(where: { $0.info.test && $0.info.peerID == id }) else {
                peer.send(Control(.cancel, token)); return
            }
            let name: String
            do { name = test ? "链路测速" : try TextSafety.fileName(command.text ?? "") }
            catch { peer.send(Control(.cancel, token)); return }
            var info = TransferInfo(id: token, peerID: id, name: name, size: size, incoming: true, test: test)
            info.resumable = !test && command.details == ["continuity"] && peer.info.advanced
            let flow = Transfer(info: info)
            if let entry = managed[token] {
                guard command.details == ["managed"], entry.peer == id, !test, entry.name == name, entry.bytes == size else {
                    peer.send(Control(.cancel,token)); return
                }
                managed[token] = nil; flow.callback = entry.callback
                flows[token] = flow; accept(token,directory:entry.root)
                return
            }
            if command.details == ["managed"] { peer.send(Control(.cancel,token)); return }
            flows[token] = flow
            if test { flow.info.status = .queued; peer.send(Control(.accept, token)) }
            else if let request = downloads[token], request.peer == id {
                downloads[token] = nil
                guard request.name == name, request.size == size, visibleFolders[id]?.shareID == request.share else {
                    cancelInternal(flow,reason:"文件有变化，请刷新目录",notify:true); return
                }
                accept(token,directory:request.folder)
                return
            }
            changed(flow)
            return
        }
        guard let flow = flows[token], flow.info.peerID == id else {
            if [.relink,.proceed].contains(command.kind) { peer.send(Control(.cancel,token)) }
            return
        }
        switch command.kind {
        case .accept,.hold,.proceed,.relink,.begin:
            try handleTurn(command,flow:flow,peer:peer)
        case .cancel: cancelInternal(flow, reason: "对方已取消", notify: false)
        case .end:
            guard flow.info.incoming, flow.info.status == .active,
                  command.details?.first == flow.turn.uuidString || (token == flow.turn && command.details == nil) else { return }
            do {
                guard flow.info.bytes == flow.info.size else { throw BridgeError("文件不完整") }
                if !flow.info.test {
                    let digest = Data(flow.hash.finalize()).hex
                    guard digest == command.text else { throw BridgeError("SHA-256 校验失败") }
                    flow.info.digest = digest
                    flow.info.url = try finishFile(flow)
                }
                _ = flow.record(0, final: true)
                flow.info.status = .complete
                flows[token] = nil; changed(flow)
                peer.send(Control(flow.info.test ? .testDone : .done, token, text: flow.info.digest))
            } catch { cancelInternal(flow, reason: error.localizedDescription, notify: true) }
        case .done, .testDone:
            guard !flow.info.incoming, flow.info.status == .verifying,
                  flow.info.test == (command.kind == .testDone), flow.info.digest == command.text else { return }
            _ = flow.record(0, final: true)
            flow.info.status = .complete; flows[token] = nil; changed(flow)
        default: throw BridgeError("无法识别的传输操作")
        }
    }

    private func finishFile(_ flow: Transfer) throws -> URL {
        guard let folder = flow.destination, let temp = flow.temporary, let file = flow.handle else {
            throw BridgeError("接收目录不可用")
        }
        let mark = "0083;\(String(Int(Date().timeIntervalSince1970), radix: 16));FlashBridge;\(UUID().uuidString)"
        let data = Data(mark.utf8)
        _ = data.withUnsafeBytes { fsetxattr(file.fileDescriptor, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0) }
        try file.synchronize()
        try file.close(); flow.handle = nil
        let name = flow.info.name as NSString
        let base = name.deletingPathExtension, ext = name.pathExtension
        for index in 1...999 {
            let filename = index == 1 ? flow.info.name : base + " (\(index))" + (ext.isEmpty ? "" : ".\(ext)")
            let target = folder.appendingPathComponent(filename, isDirectory: false)
            if renamex_np(temp.path, target.path, UInt32(RENAME_EXCL)) == 0 {
                flow.temporary = nil
                return target
            }
            guard errno == EEXIST else { throw BridgeError.system("保存文件失败") }
        }
        throw BridgeError("目录中同名文件过多")
    }

    func receiveChunk(_ packet: Data, peer: Peer) throws {
        guard peer.info.ready, packet.first == 1, packet.count > 17, packet.count <= 524_305 else {
            throw BridgeError("数据块格式无效")
        }
        let token = packet.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(fromByteOffset: 1, as: uuid_t.self)) }
        guard let flow = flows.values.first(where: { $0.turn == token && $0.info.peerID == peer.info.id }),
              flow.info.incoming, flow.info.status == .active else { return }
        let body = packet.dropFirst(17)
        guard Int64(body.count) <= flow.info.size - flow.info.bytes else { throw BridgeError("数据大小不符") }
        if !flow.info.test {
            do {
                guard let handle = flow.handle else { throw BridgeError("文件未打开") }
                try handle.write(contentsOf: body); flow.hash.update(data: body)
            } catch { cancelInternal(flow, reason: error.localizedDescription, notify: true); return }
        }
        if flow.record(body.count) { changed(flow) }
    }

}
