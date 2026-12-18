import Foundation
import Darwin

/// String values are serialized. Adding a new right must never grant it to an
/// existing device. Pairing alone gives no recurring permissions.
public enum DeviceRight: String, Codable, CaseIterable, Identifiable {
    case monitor, manage, receive, compute, backup, ai, view, control, roaming, internet, mediaDelivery, textDelivery
    public var id: Self { self }
    public var label: String {
        switch self {
        case .monitor: return "查看运行状态"
        case .manage: return "响铃与保持唤醒"
        case .receive: return "自动接收文件"
        case .compute: return "分担媒体任务"
        case .backup: return "接收项目备份"
        case .ai: return "使用本机 AI"
        case .view: return "按需查看屏幕"
        case .control: return "大屏键鼠控制"
        case .roaming: return "接收键鼠漫游"
        case .internet: return "使用本机网络"
        case .mediaDelivery: return "发送媒体任务免确认"
        case .textDelivery: return "分发长文免确认"
        }
    }
    public static let workstation: Set<Self> = [.monitor,.manage,.receive,.compute,.backup,.ai,.view,.control,.roaming]
}

/// Persistent folder grants are anchored to the selected directory. A new
/// disk at the same path, a symlink or a replaced directory must not inherit it.
public struct DirectoryGrant: Codable, Equatable {
    public let url: URL
    let inode: UInt64
    let created: Int64
    let nanoseconds:Int
    let volume: String
    public init(_ location: URL) throws {
        let url = location.standardizedFileURL.resolvingSymlinksInPath()
        guard url.isFileURL,url.path != "/",!url.lastPathComponent.hasPrefix("."),
              url.path != FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.resolvingSymlinksInPath().path else {
            throw BridgeError("请选择专门的共享子目录")
        }
        var info = stat()
        guard lstat(url.path,&info) == 0,info.st_mode & S_IFMT == S_IFDIR,
              let uuid = try url.resourceValues(forKeys:[.volumeUUIDStringKey]).volumeUUIDString, !uuid.isEmpty else {
            throw BridgeError("无法确认这块磁盘的标识，可改用临时共享")
        }
        self.url = url; volume = uuid;inode = UInt64(info.st_ino);created = Int64(info.st_birthtimespec.tv_sec);nanoseconds = info.st_birthtimespec.tv_nsec
    }
    func matches(_ info: stat) -> Bool {
        guard let id = try? url.resourceValues(forKeys:[.volumeUUIDStringKey]).volumeUUIDString else { return false }
        return id == volume && inode == UInt64(info.st_ino) && created == Int64(info.st_birthtimespec.tv_sec) && nanoseconds == info.st_birthtimespec.tv_nsec
    }
}

public struct RememberedPreview: Codable, Equatable {
    public let name: String
    public let port: Int
    public init(name:String, port:Int) { self.name = TextSafety.label(name);self.port = port }
}

public struct DeviceAccess: Codable, Equatable {
    public var rights: Set<DeviceRight> = []
    /// nil means the main display, explicitly chosen as a role. Otherwise the
    /// same display UUID must be present. CGDirectDisplayID alone is transient.
    public var fixedDisplay: String?
    public var folder: DirectoryGrant?
    public var website: RememberedPreview?
    public init() {}
    public var enabled: Bool { !rights.isEmpty || folder != nil || website != nil }
    public var count: Int { rights.count + (folder == nil ? 0 : 1) + (website == nil ? 0 : 1) }
    public func allows(_ right:DeviceRight) -> Bool {
        rights.contains(right) && (right != .control || rights.contains(.view))
    }
    public mutating func set(_ right: DeviceRight, _ enabled:Bool) {
        if enabled {
            rights.insert(right)
            if right == .control { rights.insert(.view) }
        } else {
            rights.remove(right)
            if right == .view { rights.remove(.control);fixedDisplay = nil }
        }
    }
    public var collaboration: PeerAccess {
        var value = PeerAccess()
        value.monitor = allows(.monitor); value.manage = allows(.manage)
        value.compute = allows(.compute);value.backup = allows(.backup);value.ai = allows(.ai)
        return value
    }
}

public struct SavedAccess: Codable, Equatable {
    public let revision: UUID
    public let policy: DeviceAccess
    public init(_ policy:DeviceAccess) { revision = UUID();self.policy = policy }
}

/// A grant belongs to a pair of long-lived signing identities. No name or IP
/// address participates in an authorization decision.
public struct AccessBook: Codable, Equatable {
    public let owner: String
    public private(set) var grants = [String:SavedAccess]()
    public private(set) var received = [String:UUID]()
    public private(set) var relinquishing = [String:UUID]()
    public var gateway: String?
    public var autoHost = false
    public var restricted = false
    public var reuseHelper = true
    public var suspendedDesktop = Set<String>()

    public init(owner:String) { self.owner = owner }
    public static func load(data:Data?, owner:String, trusted:Set<String>, legacy:[String:PeerAccess], acceptFiles:Bool) -> Self {
        var result = Self(owner:owner)
        if let data {
            // A corrupt file or changed local key must fail closed. Never
            // resurrect permissions by falling back to stale preferences.
            guard let saved = try? JSONDecoder().decode(Self.self,from:data), saved.owner == owner else { return result }
            result = saved
            result.suspendedDesktop.formIntersection(trusted)
            result.grants = saved.grants.filter { trusted.contains($0.key) && $0.key != owner }
            result.received = saved.received.filter { trusted.contains($0.key) }
            result.relinquishing = saved.relinquishing.filter { trusted.contains($0.key) }
            if let gateway = result.gateway,!trusted.contains(gateway) || gateway == owner { result.gateway = nil }
            if !result.grants.values.contains(where: { $0.policy.allows(.internet) }) || result.gateway != nil { result.autoHost = false }
        } else {
            for id in trusted where id != owner {
                let old = legacy[id] ?? .init()
                var policy = DeviceAccess()
                policy.set(.monitor,old.monitor);policy.set(.manage,old.manage)
                policy.set(.compute,old.compute);policy.set(.ai,old.ai);policy.set(.backup,old.backup)
                policy.set(.receive,acceptFiles)
                result.save(policy,for:id)
            }
        }
        return result
    }
    public func policy(_ id:String) -> DeviceAccess { grants[id]?.policy ?? .init() }
    public func permits(_ right:DeviceRight,from id:String,revision:UUID? = nil) -> Bool {
        guard !restricted,let grant = grants[id],revision == nil || grant.revision == revision else { return false }
        if suspendedDesktop.contains(id) && [.view,.control,.roaming].contains(right) { return false }
        return grant.policy.allows(right)
    }
    public var collaboration: [String:PeerAccess] {
        guard !restricted else { return [:] }
        return grants.compactMapValues { $0.policy.collaboration.enabled ? $0.policy.collaboration:nil }
    }
    public mutating func save(_ policy:DeviceAccess,for id:String) {
        guard id != owner,!id.isEmpty else { return }
        var normalized = policy
        if !policy.allows(.view) { normalized.set(.view,false) }
        if let site = normalized.website, !(1024...65535).contains(site.port) || site.name.isEmpty { normalized.website = nil }
        if !normalized.allows(.view) && !normalized.allows(.roaming) { suspendedDesktop.remove(id) }
        if grants[id]?.policy == normalized { return }
        grants[id] = normalized.enabled ? SavedAccess(normalized) : nil
        if !grants.values.contains(where:{ $0.policy.allows(.internet) }) { autoHost = false }
    }
    @discardableResult public mutating func revoke(_ id:String,revision:UUID? = nil) -> Bool {
        if let revision,grants[id]?.revision != revision { return false }
        save(.init(),for:id);suspendedDesktop.remove(id)
        if gateway == id { gateway = nil }
        return true
    }
    public mutating func revokeAll() {
        grants.removeAll();suspendedDesktop.removeAll();gateway = nil;autoHost = false;reuseHelper = false
    }
    public mutating func forget(_ id:String) {
        revoke(id);received[id] = nil;relinquishing[id] = nil
    }
    public mutating func observe(_ revision:UUID?,from id:String) {
        received[id] = revision
        if relinquishing[id] != revision { relinquishing[id] = nil }
    }
    public mutating func giveUp(_ id:String) {
        relinquishing[id] = received[id]
    }
}

public enum AccessUse: String, Codable { case screen, roaming }

/// Only the summary is sent to the chosen device. Directory paths, bookmarks,
/// machine-local identifiers, and other grantees stay on the granting Mac.
public struct AccessSummary: Codable,Equatable {
    public let revision: UUID?
    public let rights: Set<DeviceRight>
    public let screen: WallShare?
    public let displays: [RoamDisplay]
    public let paused: Bool
    public let unavailable: String?
    public let inputIssue: String?
    public let folder: Bool
    public let website: Bool
    public init(grant: SavedAccess?,paused:Bool,screen:WallShare? = nil,displays:[RoamDisplay] = [],unavailable:String? = nil,inputIssue:String? = nil) {
        // The text delivery preference is local only. Do not put new enum
        // values in a v1 access summary received by older peers.
        revision = grant?.revision;rights = (grant?.policy.rights ?? []).subtracting([.textDelivery])
        self.screen = screen; self.displays = displays;self.paused = paused
        self.unavailable = unavailable; self.inputIssue = inputIssue
        folder = grant?.policy.folder != nil;website = grant?.policy.website != nil
    }
    var valid:Bool {
        guard (unavailable?.utf8.count ?? 0) <= 512,(inputIssue?.utf8.count ?? 0) <= 512,displays.count <= 12,displays.filter(\.main).count <= 1,displays.allSatisfy(\.valid),
              Set(displays.map(\.id)).count == displays.count, !rights.contains(.control) || rights.contains(.view),
              revision != nil || (rights.isEmpty && !folder && !website) else { return false }
        if paused && (!displays.isEmpty || screen != nil) { return false }
        if let screen, !screen.display.valid || !rights.contains(.view) || (screen.canControl && !rights.contains(.control)) { return false }
        return displays.isEmpty || rights.contains(.roaming)
    }
}

public enum GrantMessage: Codable {
    case summary(AccessSummary)
    case request(AccessUse,UUID,UUID)
    case refused(AccessUse,UUID,String)
    case cancel(AccessUse,UUID)
    case relinquish(UUID)
}

extension MeshNode {
    static let accessProtocol = "MiluAccess/1"
    public func sendAccess(_ message:GrantMessage,to id:String) {
        queue.async { [self] in
            guard let peer = peers[id],peer.info.accessCapable,peer.info.ready,!peer.revoking else { return }
            peer.transmit("access",message)
        }
    }
    func receiveAccess(_ data:Data,peer:Peer) throws {
        guard peer.info.accessCapable,peer.info.ready,!peer.revoking,data.count <= 8192 else { return }
        let message = try JSONDecoder().decode(GrantMessage.self,from:data)
        if case .summary(let summary) = message, !summary.valid { return }
        if case .refused(_,_,let text) = message, text.utf8.count > 512 { return }
        workEvent(.access(peer.info.id,message))
    }
    /// Stop consuming resources on this Mac without cancelling work we are
    /// independently doing for that peer in the opposite direction.
    public func stopUsingAccess(from id:String) {
        queue.async { [self] in
            excludeParallel(id,reason:"已放弃对方授权")
            for copy in Array(work.copies.values) where copy.info.destination == id {
                endCopy(copy,error:"已放弃备份权限")
            }
            for task in Array(work.inference.values) where task.peer == id && task.item != nil {
                stopInference(task.key,reason:"已放弃远端 AI 权限")
            }
            for site in Array(work.web.offers.values) where !site.publishing && site.peer == id {
                removeWeb(site.id)
            }
            stopMediaDelivery(to:id)
        }
    }

    /// Cancels inbound work even when a GUI request is still queued. A peer
    /// may relinquish only privileges tied to its authenticated identity.
    public func stopAccess(to id:String,files:Bool,folder:Bool,website:Bool,matchingPort:Int? = nil,media:Bool = false,text:Bool = false) {
        queue.async { [self] in
            if folder { closeFolder(id) }
            if website {
                for item in Array(work.web.offers.values) where item.publishing && item.peer == id && (matchingPort == nil || Int(item.sourcePort) == matchingPort) {
                    peers[id]?.transmit("web",WebSignal.withdraw(item.id));removeWeb(item.id)
                }
            }
            if media { stopMediaDelivery(to:id) }
            if text,work.parallel?.info.kind.usesAI == true { excludeParallel(id,reason:"已停止向此设备分发长文") }
            if files {
                for flow in Array(flows.values) where flow.info.peerID == id && flow.info.incoming && !flow.info.test && flow.callback == nil && !flow.info.status.finished {
                    cancelInternal(flow,reason:"本机已收回文件接收权限",notify:true)
                }
            }
        }
    }
}
