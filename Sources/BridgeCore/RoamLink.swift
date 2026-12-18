import Foundation
import Darwin

public enum RoamEvent {
    case offered(String,[RoamDisplay]?, UUID? = nil)
    case connected(RoamLink)
    case frame(String,UUID,RoamFrame)
    case closed(String,UUID)
    case unavailable(String,String)
    case revoked(String)
}

private struct RoamOffer:Codable,Equatable {
    let ticket:UUID
    let port:UInt16
    let displays:[RoamDisplay]
    var request:UUID?
    var valid:Bool {
        port > 1023 && (1...12).contains(displays.count) && displays.allSatisfy(\.valid) &&
        Set(displays.map(\.id)).count == displays.count && displays.filter(\.main).count <= 1
    }
}
private enum RoamPolicy:Codable {
    case allow(RoamOffer)
    case revoke
}
final class RoamRoom {
    fileprivate var invited:(peer:String,offer:RoamOffer)?
    fileprivate var claimed = false
    fileprivate var remote = [String:RoamOffer]()
    fileprivate var connecting = [String:UUID]()
    fileprivate var pipes = [String:RoamLink]()
    deinit { for pipe in pipes.values { pipe.close() } }
}

/// Dedicated authenticated TCP connection, independent of file writes.
/// Mutating the bounded queue is protected by lock. A single writer drains
/// in order and only adjacent mouse deltas with the same modifiers coalesce.
public final class RoamLink: @unchecked Sendable {
    public let id = UUID()
    public let peer:String
    public let controller:Bool
    private let session:SecureSession
    private let handler:(RoamEvent)->Void
    private let end:(UUID)->Void
    private let lock = NSLock()
    private let writer = DispatchQueue(label:"ai.milu.flashbridge.pointer.output",qos:.userInteractive)
    private var pending = [RoamFrame]()
    private var writing = false
    private var stopped = false
    private var timer:DispatchSourceTimer?
    private var rtt:Double?
    private var lastReply = ProcessInfo.processInfo.systemUptime
    private var lastPing:UInt64?
    public var live:Bool { lock.lock();defer { lock.unlock() };return !stopped }
    public var milliseconds:Double? { lock.lock();defer { lock.unlock() };return rtt }

    init(_ connection:SecureSession,controller:Bool,receive:@escaping(RoamEvent)->Void,ended:@escaping(UUID)->Void) {
        peer = connection.peerID;session = connection;self.controller = controller;handler = receive;end = ended
    }

    func start() {
        let beat = DispatchSource.makeTimerSource(queue:writer)
        beat.setEventHandler { [weak self] in self?.ping() }
        beat.schedule(deadline:.now(),repeating:.milliseconds(400),leeway:.milliseconds(20))
        lock.lock()
        if !stopped { timer = beat } else { beat.cancel() }
        beat.resume();lock.unlock()
        DispatchQueue.global(qos:.userInteractive).async { [self] in readLoop() }
    }
    public func close() {
        lock.lock()
        guard !stopped else { lock.unlock();return }
        stopped = true;pending.removeAll()
        timer?.cancel();timer = nil
        lock.unlock()
        session.close()
        end(id)
    }

    static func merged(_ earlier:RoamFrame,_ later:RoamFrame) -> RoamFrame? {
        guard case .input(let a,.move(let x,let y,let flags)) = earlier,
              case .input(let b,.move(let dx,let dy,let other)) = later,a == b,flags == other,
              earlier.valid(fromController:true),later.valid(fromController:true) else { return nil }
        let both = RoamFrame.input(a,.move(x+dx,y+dy,flags))
        return both.valid(fromController:true) ? both:nil
    }
    @discardableResult public func send(_ frame:RoamFrame) -> Bool {
        guard frame.valid(fromController:controller) else { return false }
        lock.lock()
        if stopped { lock.unlock();return false }
        if let last = pending.last,let combined = Self.merged(last,frame) {
            pending[pending.count-1] = combined
        } else {
            guard pending.count < 128 else { lock.unlock();close();return false }
            pending.append(frame)
        }
        let flush = !writing
        writing = true
        lock.unlock()
        if flush { writer.async { [weak self] in self?.drain() } }
        return true
    }
    private func drain() {
        do {
            let encoder = JSONEncoder()
            for _ in 0..<32 {
                lock.lock()
                guard !pending.isEmpty,!stopped else { writing = false;lock.unlock();return }
                let frame = pending.removeFirst()
                lock.unlock()
                try session.write(Data([3])+encoder.encode(frame))
            }
            writer.async { [weak self] in self?.drain() }
        } catch { close() }
    }

    private func ping() {
        lock.lock()
        let expired = ProcessInfo.processInfo.systemUptime - lastReply > 1.8
        let stamp = DispatchTime.now().uptimeNanoseconds
        lastPing = stamp
        lock.unlock()
        guard !expired else { close();return }
        do { try session.write(Data([1])+Data.number(stamp)) } catch { close() }
    }
    private func readLoop() {
        defer { close() }
        var window = ProcessInfo.processInfo.systemUptime, received = 0
        let decoder = JSONDecoder()
        do {
            while live {
                let data = try session.read()
                let now = ProcessInfo.processInfo.systemUptime
                if now-window > 1 { received = 0;window = now }
                received += 1
                guard received <= 4000,data.count <= 1024,let type = data.first else { return }
                switch type {
                case 1:
                    guard data.count == 9 else { return }
                    writer.async { [weak self] in
                        do { try self?.session.write(Data([2])+data.dropFirst()) }
                        catch { self?.close() }
                    }
                case 2:
                    guard data.count == 9 else { return }
                    let stamp = UInt64(bigEndian:data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset:1,as:UInt64.self) })
                    lock.lock()
                    if stamp == lastPing {
                        rtt = Double(DispatchTime.now().uptimeNanoseconds &- stamp)/1e6
                        lastReply = now;lastPing = nil
                    }
                    lock.unlock()
                case 3:
                    let frame = try decoder.decode(RoamFrame.self,from:data.dropFirst())
                    guard frame.valid(fromController:!controller), live else { return }
                    handler(.frame(peer,id,frame))
                default:return
                }
            }
        } catch { return }
    }
}

extension MeshNode {
    static let roamProtocol = "MiluInput/1"
    /// Permission is scoped to one currently connected peer. A fresh, random
    /// one-use invitation goes only through that peer's encrypted main session.
    public func allowInput(from id:String, displays:[RoamDisplay], request:UUID? = nil) {
        queue.async { [self] in
            guard let peer = peers[id],peer.info.ready,peer.info.inputCapable,
                  let local = discovery?.local,!peer.revoking else {
                emitRoam(.unavailable(id,"请连接支持键鼠漫游的 Mac"));return
            }
            let offer = RoamOffer(ticket:UUID(),port:local.port,displays:displays,request:request)
            guard offer.valid else { emitRoam(.unavailable(id,"无法获取当前显示器信息"));return }
            clearLocalInput()
            room.invited = (id,offer)
            peer.transmit("roam",RoamPolicy.allow(offer))
        }
    }
    public func stopInput() { queue.async { self.clearLocalInput() } }

    func clearLocalInput() {
        if let grant = room.invited { peers[grant.peer]?.transmit("roam",RoamPolicy.revoke) }
        room.invited = nil;room.claimed = false;room.connecting.removeAll()
        let links = Array(room.pipes.values)
        for link in links { link.close() }
    }

    func endRoamingWith(_ id:String) {
        if room.invited?.peer == id { room.invited = nil;emitRoam(.revoked(id)) }
        if room.remote.removeValue(forKey:id) != nil { emitRoam(.offered(id,nil)) }
        room.connecting[id] = nil;room.pipes[id]?.close()
    }

    func receiveRoamPolicy(_ data:Data,peer:Peer) throws {
        let id = peer.info.id
        guard peer.info.inputCapable,peer.info.ready,!peer.revoking else { return }
        switch try JSONDecoder().decode(RoamPolicy.self,from:data) {
        case .allow(let offer):
            guard offer.valid else { return }
            if room.remote[id] != offer { room.connecting[id] = nil; if room.pipes[id]?.controller == true { room.pipes[id]?.close() } }
            room.remote[id] = offer; emitRoam(.offered(id,offer.displays,offer.request))
        case .revoke:
            room.remote[id] = nil;room.connecting[id] = nil
            if room.pipes[id]?.controller == true { room.pipes[id]?.close() }
            emitRoam(.offered(id,nil))
        }
    }
    func emitRoam(_ event:RoamEvent) { emit(.workspace(.roaming(event))) }

    public func connectInput(to id:String, request:UUID? = nil) {
        queue.async { [self] in
            guard let local = discovery?.local,let peer = peers[id],peer.info.ready,peer.info.inputCapable,!peer.revoking,
                  let grant = room.remote[id],grant.request == request,room.invited == nil,room.pipes[id]?.live != true,
                  room.connecting[id] == nil else {
                emitRoam(.unavailable(id,"需要对方先选择本机并允许接收控制"));return
            }
            let tag = peer.session.sessionTag
            let target = Endpoint(peer.info.address,local.index,grant.port)
            let request = UUID()
            room.connecting[id] = request
            DispatchQueue.global(qos:.userInteractive).async { [weak self,identity] in
                do {
                    let socket = try target.dial(from:Endpoint(local.host,local.index,0))
                    let session = try SecureSession(socket,identity:identity,expected:id)
                    try session.write(Control(.intro,text:"",details:[Self.roamProtocol,grant.ticket.uuidString,tag]).packet())
                    let hello = try Control.decode(session.read())
                    guard hello.kind == .intro,hello.details?.contains(Self.roamProtocol) == true,
                          try session.read() == Data(grant.ticket.uuidString.utf8) else {
                        session.close();throw BridgeError("键鼠专用连接验证失败")
                    }
                    try socket.prepare(timeout:2)
                    self?.queue.async { [weak self] in
                        guard let self,self.room.connecting[id] == request else { session.close();return }
                        self.room.connecting[id] = nil
                        guard self.peers[id] === peer,peer.info.ready,!peer.revoking,self.room.remote[id] == grant else { session.close();return }
                        self.installRoam(session,controller:true)
                    }
                } catch {
                    self?.queue.async { [weak self] in
                        guard let self,self.room.connecting[id] == request else { return }
                        self.room.connecting[id] = nil
                        self.emitRoam(.unavailable(id,"键鼠专用连接失败，请检查两端连接后重试"))
                    }
                }
            }
        }
    }

    /// Called in MeshNode.queue after the second connection has proved the
    /// paired identity. Never replace the primary peer with this session.
    func acceptRoaming(_ session:SecureSession,from remote:Endpoint,details:[String]) -> Bool {
        let id = session.peerID
        guard details.count == 3,!room.claimed,let grant = room.invited,grant.peer == id,
              let peer = peers[id],peer.info.ready,!peer.revoking,peer.info.inputCapable,
              peer.info.address == remote.host,peer.session.sessionTag == details[2],
              grant.offer.ticket.uuidString == details[1],room.pipes[id]?.live != true else { return false }
        do {
            try session.channel.prepare(timeout:2)
            try session.write(Data(grant.offer.ticket.uuidString.utf8))
            room.claimed = true
            installRoam(session,controller:false);return true
        } catch { return false }
    }
    private func installRoam(_ session:SecureSession,controller:Bool) {
        let id = session.peerID
        let pipe = RoamLink(session,controller:controller,receive:{ [weak self] event in self?.emitRoam(event) }) { [weak self] key in
            self?.queue.async { [weak self] in
                guard let self,self.room.pipes[id]?.id == key else { return }
                self.room.pipes[id] = nil
                self.emitRoam(.closed(id,key))
            }
        }
        room.pipes[id] = pipe
        emitRoam(.connected(pipe))
        pipe.start()
    }
}
