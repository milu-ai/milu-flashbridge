import Foundation
import Darwin

public struct NearbyMac: Identifiable, Equatable {
    public let id: String
    public var name: String
    public let model: String
    public let address: String
    public let verificationCode: String
    public var confirmedHere: Bool
    public var confirmedThere: Bool
    public var advanced: Bool = false
    public var inputCapable: Bool = false
    public var wallCapable: Bool = false
    public var accessCapable: Bool = false
    public var sharingInternet: Bool = false
    public var latency: Double?
    public var ready: Bool { confirmedHere && confirmedThere }
    public var fingerprint: String { String(id.prefix(10)).uppercased() }
}

public enum MeshEvent {
    case listening(String?)
    case devices([NearbyMac])
    case trusted(id: String, name: String)
    case forgotten(String)
    case text(from: String, String)
    case transfer(TransferInfo)
    case publishing(String, String?)
    case listing(String, FolderPage?)
    case networkRequest(String)
    case lease(from: String, InternetLease)
    case left(String)
    case joined(String)
    case denied(from: String, reason: String)
    case notice(String)
    case workspace(WorkEvent)
}

final class Peer {
    var info: NearbyMac
    var revoking = false
    let session: SecureSession
    var lastPing: (UUID, TimeInterval)?
    var rateWindow = Date()
    var controlCount = 0
    let sender = DispatchQueue(label: "cn.flashbridge.peer.output", qos: .userInitiated)
    let files = DispatchQueue(label: "cn.flashbridge.peer.files", qos: .userInitiated)
    let directory = DispatchQueue(label: "cn.flashbridge.peer.directory", qos: .utility)
    var directoryWork = 0

    init(session: SecureSession, name: String, model: String, host: String, trusted: Bool) {
        info = NearbyMac(id: session.peerID, name: name, model: model, address: host,
                         verificationCode: session.code, confirmedHere: trusted, confirmedThere: false)
        self.session = session
    }

    func send(_ message: Control) {
        sender.async { [session] in
            do {
                try session.write(message.packet())
            } catch { session.close() }
        }
    }
}

/// All mutable mesh state belongs to a single serial queue. Disk reads and
/// blocking socket writes run elsewhere. Read-side backpressure bounds memory.
public final class MeshNode: @unchecked Sendable {
    public let identity: Identity
    private var name: String
    private let model: String
    private var trusted: Set<String>
    let queue = DispatchQueue(label: "cn.flashbridge.mesh", qos: .userInitiated)
    let emit: (MeshEvent) -> Void
    let room = RoamRoom()
    let wall = WallRoom()
    private(set) var discovery: Discovery?
    private var timer: DispatchSourceTimer?
    private var generation = UUID()
    private var connecting = Set<String>()
    private var awaitingIdentity = Set<String>()
    private var negotiating: [UUID: SocketHandle] = [:]
    private var cooldown: [String: Date] = [:]
    private var lastError: (String, Date)?
    private var advertising = false
    private var internetPeers: Set<String>?
    private func offersInternet(to id:String) -> Bool { advertising && (internetPeers?.contains(id) ?? true) }
    private var loopback = false
    private var autoDiscover = true
    var peers: [String: Peer] = [:]
    var flows: [UUID: Transfer] = [:]
    let work = WorkState()
    var managed = [UUID:FilePromise]()
    var pendingShares = [String:UUID]()
    var offeredFolders = [String:ReadOnlyFolder]()
    var visibleFolders = [String:FolderPage]()
    var downloads = [UUID:DownloadRequest]()

    public init(identity: Identity, name: String, model: String, trusted: Set<String>,
                onEvent: @escaping (MeshEvent) -> Void) {
        self.identity = identity; self.name = TextSafety.label(name)
        self.model = TextSafety.label(model); self.trusted = trusted; self.emit = onEvent
    }
    deinit { timer?.cancel(); discovery?.stop(); peers.values.forEach { $0.session.close() } }

    public func start(bridge: BridgeInterface, discover: Bool = true) {
        queue.async { [self] in
            guard Hardware.isBridgeName(bridge.name), bridge.ready, if_nametoindex(bridge.name) == bridge.index
            else { emit(.notice("请先连接雷雳网桥")); return }
            startLocal(Endpoint(bridge.linkLocal, bridge.index, 0), auto: discover)
        }
    }

    /// This mode is only used by the diagnostics executable. It cannot contact a LAN.
    public func startLocalCheck() {
        queue.async { self.startLocal(Endpoint("::1", 0, 0), auto: false) }
    }

    #if DEBUG
    /// For UI smoke tests. No interface, Bonjour, trusted identity file, or IP routing is used.
    public func previewConnection(to other: MeshNode) throws {
        var descriptors = [Int32](repeating:-1,count:2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0 else {
            throw BridgeError("无法建立本机预览通道")
        }
        let one = try SocketHandle(descriptors[0]), two = try SocketHandle(descriptors[1])
        let loop = Endpoint("::1",0,0)
        queue.async { self.startHeartbeat(); self.negotiate(one,remote:loop,expected:other.identity.deviceID) }
        other.queue.async { other.startHeartbeat(); other.negotiate(two,remote:loop,expected:self.identity.deviceID) }
    }
    #endif

    private func startLocal(_ local: Endpoint, auto: Bool) {
        stopInternal()
        do {
            loopback = local.isLoopback
            autoDiscover = auto
            let service = try Discovery(endpoint: local, queue: queue, id: identity.deviceID)
            discovery = service
            service.onConnection = { [weak self] socket, from in
                self?.negotiate(socket, remote: from, expected: nil)
            }
            service.onBeacon = { [weak self] id, remote in self?.connect(remote, expected: id) }
            service.onError = { [weak self] text in self?.report(text) }
            emit(.listening(service.local.printed))
            if auto {
                do { try service.makeBeaconSocket() } catch { report(error.localizedDescription) }
            }
            startHeartbeat()
        } catch { report(error.localizedDescription) }
    }

    private func report(_ message: String) {
        if let (last, date) = lastError, last == message && Date().timeIntervalSince(date) < 45 { return }
        lastError = (message, Date())
        emit(.notice(message))
    }

    private func startHeartbeat() {
        guard timer == nil else { return }
        let tick = DispatchSource.makeTimerSource(queue: queue)
        tick.schedule(deadline:.now(), repeating:3, leeway:.milliseconds(150))
        tick.setEventHandler { [weak self] in self?.heartbeat() }
        tick.resume()
        timer = tick
    }

    private func heartbeat() {
        if autoDiscover { discovery?.announce() }
        cooldown = cooldown.filter { $0.value > Date() }
        for peer in peers.values {
            let id = UUID()
            peer.lastPing = (id, ProcessInfo.processInfo.systemUptime)
            peer.send(Control(.ping, id))
        }
        tickWork()
        for flow in Array(flows.values) where flow.expired {
            cancelInternal(flow, reason: "等待对方响应超时", notify: true)
        }
        if peers.isEmpty && discovery == nil && negotiating.isEmpty && !flows.values.contains(where:{ $0.info.status == .interrupted }) {
            timer?.cancel(); timer = nil
        }
    }

    public func rescan() { queue.async { self.cooldown.removeAll(); self.discovery?.announce() } }
    public func stop() { queue.async { self.stopInternal() } }
    public func shutdown() { queue.sync {
        stopInternal()
        for flow in Array(flows.values) { cancelInternal(flow,reason:"已退出",notify:false) }
        shutdownWork()
        timer?.cancel(); timer = nil
    } }

    private func stopInternal() {
        generation = UUID()
        timer?.cancel(); timer = nil
        discovery?.stop(); discovery = nil
        for channel in negotiating.values { channel.stop() }
        negotiating.removeAll(); connecting.removeAll(); awaitingIdentity.removeAll()
        for peer in Array(peers.values) { remove(peer) }
        if flows.values.contains(where:{ $0.info.status == .interrupted }) { startHeartbeat() }
        emit(.listening(nil))
    }

    public func connect(address: String) {
        queue.async { [self] in
            guard let local = discovery?.local else { emit(.notice("本机暂未连接雷雳网桥")); return }
            let address = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let parts = address.components(separatedBy: "]:")
            guard parts.count == 2, parts[0].first == "[", let port = UInt16(parts[1]), port > 1023
                else { emit(.notice("请粘贴另一台 Mac 的完整连接地址，包括方括号和端口号")); return }
            let remote = Endpoint(String(parts[0].dropFirst()), local.index, port)
            guard (loopback && remote.isLoopback && port != local.port)
                    || (!loopback && remote.isLocal && remote.host != local.host)
                else { emit(.notice("只接受另一台 Mac 的雷雳链路地址")); return }
            connect(remote, expected: nil)
        }
    }

    private func connect(_ remote: Endpoint, expected id: String?) {
        guard let local = discovery?.local else { return }
        if let id, peers[id] != nil || cooldown[id] != nil || awaitingIdentity.contains(id) { return }
        let key = remote.printed
        guard connecting.count < 8, !connecting.contains(key), peers.count < 8 else { return }
        connecting.insert(key)
        let current = generation
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try remote.dial(from: Endpoint(local.host, local.index, 0)) }
            guard let self else { return }
            self.queue.async {
                guard self.generation == current else { return }
                self.connecting.remove(key)
                switch result {
                case .success(let socket): self.negotiate(socket, remote: remote, expected: id)
                case .failure(let error): self.report(error.localizedDescription)
                }
            }
        }
    }

    private func negotiate(_ socket: SocketHandle, remote: Endpoint, expected id: String?) {
        guard negotiating.count < 8 else { socket.stop(); return }
        let token = UUID()
        if let id { awaitingIdentity.insert(id) }
        negotiating[token] = socket
        let hello = Control(.intro, text: name, details: [model, "FB2", Self.roamProtocol, Self.wallProtocol, Self.accessProtocol])
        let current = generation
        DispatchQueue.global(qos: .userInitiated).async { [weak self, identity] in
            do {
                let session = try SecureSession(socket, identity: identity, expected: id)
                try session.write(hello.packet())
                let intro = try Control.decode(session.read())
                guard intro.kind == .intro, let name = intro.text, name.utf8.count <= 512 else { throw BridgeError("设备介绍无效") }
                if let details = intro.details,details.first == Self.roamProtocol || details.first == Self.wallProtocol {
                    let accepted = self?.queue.sync { () -> Bool in
                        guard let self,self.generation == current else { return false }
                        self.negotiating[token] = nil
                        if let id { self.awaitingIdentity.remove(id) }
                        if details.first == Self.wallProtocol { return id == nil && self.acceptWall(session,from:remote,details:details) }
                        return id == nil && self.acceptRoaming(session,from:remote,details:details)
                    } ?? false
                    if !accepted { session.close() }
                    return
                }
                guard let peer = self?.queue.sync(execute: { [weak self] () -> Peer? in
                    guard let self, self.generation == current else { return nil }
                    self.negotiating.removeValue(forKey: token)
                    if let id { self.awaitingIdentity.remove(id) }
                    return self.add(session: session, host: remote.host, name: name, model: intro.details?.first ?? "Mac", advanced: intro.details?.dropFirst().contains("FB2") == true, input: intro.details?.dropFirst().contains(Self.roamProtocol) == true, screen: intro.details?.dropFirst().contains(Self.wallProtocol) == true, access:intro.details?.dropFirst().contains(Self.accessProtocol) == true)
                }) else { session.close(); return }
                self?.readLoop(peer)
            } catch {
                socket.stop()
                self?.queue.async { [weak self] in
                    guard let self, self.generation == current else { return }
                    self.negotiating.removeValue(forKey: token)
                    if let id { self.awaitingIdentity.remove(id) }
                    self.report("握手中断 · " + error.localizedDescription)
                }
            }
        }
    }

    private func add(session: SecureSession, host: String, name: String, model: String, advanced: Bool, input:Bool, screen:Bool, access:Bool) -> Peer? {
        let id = session.peerID
        guard cooldown[id] == nil, peers[id] != nil || peers.count < 8 else { return nil }
        if let existing = peers[id] {
            // Both ends make the same choice if two simultaneous connections race.
            guard session.sessionTag < existing.session.sessionTag else { return nil }
            remove(existing)
        }
        let safeName = TextSafety.label(name)
        let peer = Peer(session: session, name: safeName.isEmpty ? "Mac" : safeName,
                        model: TextSafety.label(model), host: host, trusted: trusted.contains(id))
        peer.info.advanced = advanced;peer.info.inputCapable = advanced && input
        peer.info.wallCapable = advanced && screen
        peer.info.accessCapable = advanced && access
        peers[id] = peer
        if peer.info.confirmedHere { peer.send(Control(.paired)) }
        publish()
        return peer
    }

    private func readLoop(_ peer: Peer) {
        do {
            while true {
                let packet = try peer.session.read()
                try queue.sync {
                    guard peers[peer.session.peerID] === peer else { throw BridgeError("连接已更新") }
                    if peer.revoking { return }
                    if packet.first == 0 { try receive(Control.decode(packet), peer: peer) }
                    else if packet.first == 2 { try receiveServicePacket(packet,peer:peer) }
                    else { try receiveChunk(packet, peer: peer) }
                }
            }
        } catch {
            queue.async { [weak self] in self?.remove(peer) }
        }
    }
    private func remove(_ peer: Peer) {
        peer.session.close()
        let id = peer.session.peerID
        guard peers[id] === peer else { return }
        peers[id] = nil
        workDisconnected(id)
        clearFolderState(id)
        for flow in Array(flows.values) where flow.info.peerID == id {
            if peer.info.advanced && flow.canContinue && flow.info.status != .waiting {
                if flow.info.status != .paused { suspend(flow, offline:true) }
            } else { cancelInternal(flow, reason: "连接中断", notify: false) }
        }
        publish()
    }

    private func publish() {
        emit(.devices(peers.values.filter { !$0.revoking }.map(\.info).sorted { $0.id < $1.id }))
    }

    public func confirm(id: String, code: String) {
        queue.async { [self] in
            guard let peer = peers[id], !peer.revoking, peer.session.code == code, !peer.info.confirmedHere else { return }
            peer.info.confirmedHere = true
            peer.send(Control(.paired))
            if peer.info.ready { paired(peer) }
            publish()
        }
    }
    private func paired(_ peer: Peer) {
        let id = peer.session.peerID
        if trusted.insert(id).inserted { emit(.trusted(id: id, name: peer.info.name)) }
        peer.send(Control(.hosting, value: offersInternet(to:id) ? 1 : 0))
        if peer.info.advanced {
            workConnected(peer)
            for flow in Array(flows.values) where flow.info.peerID == id && flow.canContinue {
                if flow.expired { cancelInternal(flow,reason:"已超过重连时限",notify:true) }
                else if !flow.info.incoming { peer.send(Control(.relink,flow.info.id,text:flow.info.name,value:flow.info.size)) }
            }
        }
    }
    public func forget(_ id: String) {
        queue.async { [self] in
            trusted.remove(id); cooldown[id] = Date().addingTimeInterval(30)
            forgetWork(id)
            for flow in Array(flows.values) where flow.info.peerID == id { cancelInternal(flow,reason:"已取消配对",notify:false) }
            if let peer = peers[id] {
                clearFolderState(id)
                peer.revoking = true
                peer.info.confirmedHere = false
                peer.send(Control(.unpair))
                for flow in Array(flows.values) where flow.info.peerID == id {
                    cancelInternal(flow, reason: "已取消配对", notify: false)
                }
                publish()
                queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.remove(peer) }
            }
            emit(.forgotten(id))
        }
    }

    public func advertiseInternet(_ available: Bool, to allowed:Set<String>? = nil) {
        queue.async { [self] in
            advertising = available; internetPeers = allowed
            for peer in peers.values where peer.info.ready { peer.send(Control(.hosting, value: offersInternet(to:peer.info.id) ? 1 : 0)) }
        }
    }
    private func send(_ message: Control, to id: String) {
        queue.async { [self] in
            guard let peer = peers[id], peer.info.ready else { emit(.notice("请先连接并完成配对")); return }
            peer.send(message)
        }
    }
    public func requestInternet(_ id: String) { send(Control(.requestLease), to: id) }
    public func grantInternet(_ lease: InternetLease, to id: String) { send(Control(.lease, lease: lease), to: id) }
    public func joinComplete(_ id: String) { send(Control(.joined), to: id) }
    public func denyInternet(_ id: String, reason: String) { send(Control(.denied, text: reason), to: id) }
    public func leaveInternet(_ id: String) { send(Control(.release), to: id) }
    public func sendText(_ text: String, to id: String) {
        guard !text.isEmpty, text.utf8.count <= 32768 else {
            queue.async { self.emit(.notice("请输入 1 至 32 KB 的文本")) }; return
        }
        send(Control(.text, text: text), to: id)
    }

    private func receive(_ message: Control, peer: Peer) throws {
        let id = peer.info.id
        if Date().timeIntervalSince(peer.rateWindow) > 1 { peer.controlCount = 0; peer.rateWindow = Date() }
        peer.controlCount += 1
        guard peer.controlCount <= 180 else { throw BridgeError("消息过于频繁") }
        switch message.kind {
        case .intro: throw BridgeError("重复握手")
        case .ping: if let token = message.token { peer.send(Control(.pong, token)) }
        case .pong:
            if let (token, sent) = peer.lastPing, token == message.token {
                peer.lastPing = nil
                peer.info.latency = (ProcessInfo.processInfo.systemUptime - sent) * 1000
                publish()
            }
        case .paired:
            guard !peer.info.confirmedThere else { return }
            peer.info.confirmedThere = true
            if peer.info.ready { paired(peer) }
            publish()
        case .unpair:
            trusted.remove(id); cooldown[id] = Date().addingTimeInterval(30)
            forgetWork(id)
            emit(.forgotten(id)); remove(peer)
        default:
            guard peer.info.ready else { throw BridgeError("设备尚未配对") }
            switch message.kind {
            case .workspace: try receiveWork(message,peer:peer)
            case .folder, .list, .page, .fetch, .unshare, .folderError: try receiveFolder(message,peer:peer)
            case .hosting:
                peer.info.sharingInternet = message.value == 1
                publish()
            case .requestLease:
                if offersInternet(to:id) { emit(.networkRequest(id)) }
                else { peer.send(Control(.denied, text: "对方没有开启网络共享")) }
            case .lease:
                guard let lease = message.lease, lease.valid else { throw BridgeError("对方分配的地址无效") }
                emit(.lease(from: id, lease))
            case .release: emit(.left(id))
            case .joined: emit(.joined(id))
            case .denied: emit(.denied(from: id, reason: TextSafety.label(message.text ?? "对方拒绝了请求")))
            case .text:
                if let text = message.text, !text.isEmpty, text.utf8.count <= 32768 { emit(.text(from: id, text)) }
            default: try receiveTransfer(message, peer: peer)
            }
        }
    }
}
