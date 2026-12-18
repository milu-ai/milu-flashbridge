import Foundation
import CoreGraphics
import UniformTypeIdentifiers
import ImageIO

/// A screen is offered to one explicitly selected peer. Nothing here is
/// persisted in the trust database or in macOS user defaults.
public struct WallShare: Codable, Equatable, Sendable {
    public let display: RoamDisplay
    public let canControl: Bool
    public init(display: RoamDisplay, canControl: Bool) {
        self.display = display
        self.canControl = canControl
    }
}

/// Absolute points use the image, excluding any letterbox bars, as their
/// coordinate space. This also works with negative macOS display origins.
public struct WallPoint: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public var valid: Bool { (0...1).contains(x) && (0...1).contains(y) }
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public init?(point: CGPoint, image: CGRect, dragging: Bool = false) {
        guard image.width > 1, image.height > 1, point.x.isFinite, point.y.isFinite,
              dragging || image.contains(point) else { return nil }
        x = min(1,max(0,(point.x-image.minX)/(image.width-1)))
        y = min(1,max(0,(point.y-image.minY)/(image.height-1)))
    }
    public func position(in bounds: CGRect) -> CGPoint {
        CGPoint(x: bounds.minX+x*(bounds.width-1), y: bounds.minY+y*(bounds.height-1))
    }
}

public enum WallCommand: Codable, Equatable, Sendable {
    /// Focus changes the quality. Only the explicit control handshake opens input.
    case focus(Bool)
    case request(UUID)
    case accepted(UUID)
    case finish(UUID)
    case pointer(UUID,WallPoint)
    case input(UUID,RoamInput)

    func valid(fromViewer: Bool, control: Bool) -> Bool {
        switch self {
        case .focus: return fromViewer
        case .request: return fromViewer && control
        case .accepted: return !fromViewer && control
        case .finish: return control
        case .pointer(_,let point): return fromViewer && control && point.valid
        case .input(_,let input):
            guard fromViewer,control,input.valid else { return false }
            if case .move = input { return false }
            return true
        }
    }
}

/// One active token per focused screen. An earlier focus can never resume
/// after returning to the grid, switching screens or closing a connection.
public struct WallLease: Sendable {
    public private(set) var active: UUID?
    public init() {}
    public mutating func begin(_ id: UUID, focused: Bool, authorized: Bool) -> Bool {
        guard active == nil, focused, authorized else { return false }
        active = id
        return true
    }
    @discardableResult public mutating func finish(_ id: UUID? = nil) -> Bool {
        guard let active, id == nil || id == active else { return false }
        self.active = nil
        return true
    }
    public func accepts(_ command: WallCommand) -> Bool {
        switch command {
        case .pointer(let key,_), .input(let key,_):
            return key == active && command.valid(fromViewer:true, control:true)
        default:return false
        }
    }
}

public enum WallCodec {
    public static let limit = 500_000
    public static let longest = 1920
    public static func size(_ size: CGSize, maxEdge: Int) -> CGSize {
        let scale = min(1,CGFloat(min(longest,max(2,maxEdge)))/max(1,max(size.width,size.height)))
        return CGSize(width:max(2,floor(size.width*scale/2)*2),height:max(2,floor(size.height*scale/2)*2))
    }
    public static func encode(_ image: CGImage, focused: Bool) -> Data? {
        guard image.width <= longest, image.height <= longest else { return nil }
        for quality in focused ? [0.80,0.56,0.34,0.18] : [0.62,0.38,0.2] {
            let bytes = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(bytes,UTType.jpeg.identifier as CFString,1,nil) else { return nil }
            CGImageDestinationAddImage(dest,image,[kCGImageDestinationLossyCompressionQuality:quality] as CFDictionary)
            if CGImageDestinationFinalize(dest), bytes.length <= limit { return bytes as Data }
        }
        return nil
    }
    public static func decode(_ data: Data, display: RoamDisplay) -> CGImage? {
        guard display.valid,(4...limit).contains(data.count),data.starts(with:[0xff,0xd8]),
              let src = CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              CGImageSourceGetType(src) as String? == UTType.jpeg.identifier, CGImageSourceGetCount(src) == 1,
              let fields = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString:Any],
              let w = fields[kCGImagePropertyPixelWidth] as? Int, let h = fields[kCGImagePropertyPixelHeight] as? Int,
              (2...longest).contains(w), (2...longest).contains(h), w*h <= 2_700_000,
              abs(Double(w*display.height)/Double(h*display.width)-1) < 0.04 else { return nil }
        return CGImageSourceCreateImageAtIndex(src,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary)
    }
}

public enum WallEvent {
    case offer(String, WallShare?, UUID? = nil)
    case connected(WallLink)
    case picture(String, UUID)
    case command(String, UUID, WallCommand)
    case closed(String, UUID)
    case error(String, String)
}

private struct WallInvitation: Codable, Equatable {
    let ticket: UUID
    let port: UInt16
    let share: WallShare
    var request: UUID?
    var valid: Bool { port > 1023 && share.display.valid }
}
private enum WallPolicy: Codable {
    case invite(WallInvitation)
    case withdraw
}

final class WallRoom {
    fileprivate var local: (peer:String, invitation:WallInvitation)?
    fileprivate var remote = [String:WallInvitation]()
    fileprivate var connecting = [String:UUID]()
    fileprivate var links = [String:WallLink]()
    deinit { for link in links.values { link.close() } }
}

/// A separate, encrypted TCP stream per viewed Mac. Only the newest unsent
/// frame and newest decoded image are retained. Key/button order is preserved.
public final class WallLink: @unchecked Sendable {
    public let id = UUID()
    public let peer: String
    public let viewer: Bool
    public let share: WallShare
    private let session: SecureSession
    private let receive: (WallEvent) -> Void
    private let closed: (UUID) -> Void
    private let lock = NSLock()
    private let writer = DispatchQueue(label:"ai.milu.flashbridge.wall-output",qos:.userInitiated)
    private var outgoing: Data?
    private var commands = [WallCommand]()
    private var writing = false
    private var stopped = false
    private var latest: CGImage?
    private var timer: DispatchSourceTimer?
    private var lastBeat = ProcessInfo.processInfo.systemUptime

    public var live: Bool { lock.lock(); defer { lock.unlock() }; return !stopped }

    init(_ session: SecureSession, viewer: Bool, share: WallShare,
         receive: @escaping (WallEvent) -> Void, closed: @escaping (UUID) -> Void) {
        self.session = session; self.peer = session.peerID
        self.viewer = viewer; self.share = share
        self.receive = receive; self.closed = closed
    }

    func start() {
        let beat = DispatchSource.makeTimerSource(queue:writer)
        beat.setEventHandler { [weak self] in self?.heartbeat() }
        beat.schedule(deadline:.now(),repeating:.milliseconds(600),leeway:.milliseconds(30))
        lock.lock()
        if !stopped { timer = beat } else { beat.cancel() }
        beat.resume(); lock.unlock()
        DispatchQueue.global(qos:.userInitiated).async { [self] in readLoop() }
    }
    public func close() {
        lock.lock()
        guard !stopped else { lock.unlock(); return }
        timer?.cancel(); timer = nil; stopped = true
        latest = nil; outgoing = nil; commands.removeAll()
        lock.unlock()
        session.close()
        closed(id)
    }
    public func takeImage() -> CGImage? {
        lock.lock(); defer { lock.unlock() }
        let picture = latest
        latest = nil
        return picture
    }
    @discardableResult public func picture(_ data: Data) -> Bool {
        guard !viewer, (4...WallCodec.limit).contains(data.count),data.starts(with:[0xff,0xd8]) else { return false }
        lock.lock()
        guard !stopped else { lock.unlock(); return false }
        outgoing = data
        wakeWriter()
        return true
    }
    @discardableResult public func send(_ command: WallCommand) -> Bool {
        guard command.valid(fromViewer:viewer, control:share.canControl) else { return false }
        lock.lock()
        guard !stopped else { lock.unlock(); return false }
        if case .pointer(let a,_) = commands.last, case .pointer(let b,_) = command, a == b {
            commands[commands.count-1] = command
        } else {
            guard commands.count < 128 else { lock.unlock();close();return false }
            commands.append(command)
        }
        wakeWriter()
        return true
    }
    private func wakeWriter() {
        let start = !writing
        writing = true
        lock.unlock()
        if start { writer.async { [weak self] in self?.drain() } }
    }
    private func drain() {
        do {
            for _ in 0..<32 {
                lock.lock()
                guard !stopped else { lock.unlock(); return }
                if !commands.isEmpty {
                    let next = commands.removeFirst()
                    lock.unlock()
                    try session.write(Data([2])+JSONEncoder().encode(next))
                } else if let data = outgoing {
                    outgoing = nil;lock.unlock()
                    try session.write(Data([1])+data)
                } else { writing = false; lock.unlock(); return }
            }
            writer.async { [weak self] in self?.drain() }
        } catch { close() }
    }
    private func heartbeat() {
        lock.lock()
        let stale = ProcessInfo.processInfo.systemUptime-lastBeat > 3
        lock.unlock()
        if stale { close(); return }
        do { try session.write(Data([0])) } catch { close() }
    }
    private func readLoop() {
        defer { close() }
        var window = ProcessInfo.processInfo.systemUptime
        var count = 0, pictures = 0
        do {
            while live {
                let data = try session.read()
                let now = ProcessInfo.processInfo.systemUptime
                if now-window >= 1 { window = now; count = 0; pictures = 0 }
                count += 1
                guard count <= 4000 else { return }
                switch data.first {
                case 0:
                    guard data.count == 1 else { return }
                    lock.lock();lastBeat = now;lock.unlock()
                case 1:
                    pictures += 1
                    guard viewer, pictures <= 45,
                          let image = autoreleasepool(invoking: { WallCodec.decode(Data(data.dropFirst()),display:share.display) }) else { return }
                    lock.lock()
                    let notify = !stopped && latest == nil
                    if !stopped { latest = image }
                    lock.unlock()
                    if notify { receive(.picture(peer,id)) }
                case 2:
                    guard data.count < 1024 else { return }
                    let command = try JSONDecoder().decode(WallCommand.self,from:data.dropFirst())
                    guard command.valid(fromViewer:!viewer,control:share.canControl),live else { return }
                    receive(.command(peer,id,command))
                default:return
                }
            }
        } catch { return }
    }
}

extension MeshNode {
    static let wallProtocol = "MiluWall/1"

    public func shareDisplay(_ share: WallShare, with id: String, request: UUID? = nil) {
        queue.async { [self] in
            guard let peer = peers[id],peer.info.ready,peer.info.wallCapable,!peer.revoking,
                  let local = discovery?.local, share.display.valid, wall.links[id]?.viewer != true,
                  wall.connecting[id] == nil else {
                workEvent(.wall(.error(id,"无法共享，请检查配对、设备方向和应用版本")));return
            }
            stopPublishingDisplay()
            let invitation = WallInvitation(ticket:UUID(),port:local.port,share:share,request:request)
            wall.local = (id,invitation)
            peer.transmit("wall",WallPolicy.invite(invitation))
        }
    }

    public func stopSharingDisplay() { queue.async { self.stopPublishingDisplay() } }

    func stopPublishingDisplay() {
        guard let grant = wall.local else { return }
        wall.local = nil
        peers[grant.peer]?.transmit("wall",WallPolicy.withdraw)
        if wall.links[grant.peer]?.viewer == false { wall.links[grant.peer]?.close() }
    }

    func endWallWith(_ id:String) {
        if wall.local?.peer == id { wall.local = nil }
        wall.connecting[id] = nil
        if wall.remote.removeValue(forKey:id) != nil { workEvent(.wall(.offer(id,nil))) }
        wall.links[id]?.close()
    }

    func receiveWallPolicy(_ data: Data, peer: Peer) throws {
        guard peer.info.wallCapable,peer.info.ready,!peer.revoking else { return }
        let id = peer.info.id
        let offer: WallInvitation?
        switch try JSONDecoder().decode(WallPolicy.self,from:data) {
        case .invite(let invitation):
            guard invitation.valid else { return }
            offer = invitation
        case .withdraw: offer = nil
        }
        guard wall.remote[id] != offer else { return }
        wall.connecting[id] = nil
        if wall.links[id]?.viewer == true { wall.links[id]?.close() }
        wall.remote[id] = offer
        workEvent(.wall(.offer(id,offer?.share,offer?.request)))
    }

    public func stopViewingDisplay(_ id:String) {
        queue.async { [self] in
            wall.connecting[id] = nil
            if wall.links[id]?.viewer == true { wall.links[id]?.close() }
        }
    }

    public func viewDisplay(_ id:String, request:UUID? = nil) {
        queue.async { [self] in
            guard let peer = peers[id],peer.info.ready,peer.info.wallCapable,!peer.revoking,
                  let local = discovery?.local,let grant = wall.remote[id],grant.request == request,wall.local?.peer != id,
                  wall.links[id]?.live != true,wall.connecting[id] == nil else {
                workEvent(.wall(.error(id,"请先让对方在「监看大屏」中共享屏幕"))); return
            }
            let tag = peer.session.sessionTag
            let target = Endpoint(peer.info.address,local.index,grant.port)
            let request = UUID()
            wall.connecting[id] = request
            DispatchQueue.global(qos:.userInitiated).async { [weak self,identity] in
                do {
                    let socket = try target.dial(from:Endpoint(local.host,local.index,0))
                    let session = try SecureSession(socket,identity:identity,expected:id)
                    let hello = Control(.intro,text:"",details:[Self.wallProtocol,grant.ticket.uuidString,tag])
                    try session.write(hello.packet())
                    let answer = try Control.decode(session.read())
                    guard answer.kind == .intro, answer.details?.contains(Self.wallProtocol) == true,
                          try session.read() == Data(grant.ticket.uuidString.utf8) else {
                        session.close(); throw BridgeError("屏幕连接认证失败")
                    }
                    try socket.prepare(timeout:4)
                    self?.queue.async { [weak self] in
                        guard let self,self.wall.connecting[id] == request else { session.close(); return }
                        self.wall.connecting[id] = nil
                        guard self.peers[id] === peer,peer.info.ready,!peer.revoking,
                              self.wall.remote[id] == grant else { session.close();return }
                        self.installWall(session,viewer:true,share:grant.share)
                    }
                } catch {
                    self?.queue.async { [weak self] in
                        guard let self,self.wall.connecting[id] == request else { return }
                        self.wall.connecting[id] = nil
                        self.workEvent(.wall(.error(id,"无法建立屏幕连接，请让对方重新共享")))
                    }
                }
            }
        }
    }

    func acceptWall(_ session:SecureSession,from remote:Endpoint,details:[String]) -> Bool {
        let id = session.peerID
        guard details.count == 3,let grant = wall.local, grant.peer == id,
              let peer = peers[id],peer.info.ready,!peer.revoking,peer.info.wallCapable,
              peer.info.address == remote.host,peer.session.sessionTag == details[2],
              grant.invitation.ticket.uuidString == details[1],wall.links[id] == nil else { return false }
        do {
            try session.channel.prepare(timeout:4)
            try session.write(Data(grant.invitation.ticket.uuidString.utf8))
            installWall(session,viewer:false,share:grant.invitation.share)
            return true
        } catch { return false }
    }
    private func installWall(_ session: SecureSession, viewer: Bool, share: WallShare) {
        let id = session.peerID
        let invitation = viewer ? wall.remote[id] : wall.local?.invitation
        let link = WallLink(session,viewer:viewer,share:share,receive:{ [weak self] event in
            self?.workEvent(.wall(event))
        },closed:{ [weak self] key in
            self?.queue.async { [weak self] in
                guard let self,self.wall.links[id]?.id == key else { return }
                self.wall.links[id] = nil
                if !viewer,self.wall.local?.peer == id,self.wall.local?.invitation == invitation { self.stopPublishingDisplay() }
                if viewer,self.wall.remote[id] == invitation,self.wall.remote.removeValue(forKey:id) != nil {
                    self.workEvent(.wall(.offer(id,nil)))
                }
                self.workEvent(.wall(.closed(id,key)))
            }
        })
        wall.links[id] = link
        workEvent(.wall(.connected(link)))
        link.start()
    }
}
