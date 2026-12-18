import Foundation
import SystemConfiguration
import Darwin

public struct RoutePlan: Codable, Equatable {
    public let bridge: String
    public let upstream: String?
    public let lease: InternetLease
    public var isHost: Bool { upstream != nil }
    public var address: String { isHost ? lease.gateway : lease.local }
    public var subnet: String { "10.239.\(lease.network)." }
    public init(bridge: String, upstream: String?, lease: InternetLease) {
        self.bridge = bridge; self.upstream = upstream; self.lease = lease
    }

    public func validate(_ machine: MachineSnapshot) throws {
        guard Hardware.isBridgeName(bridge), lease.valid,
              machine.bridge?.name == bridge, machine.bridge?.ready == true else {
            throw BridgeError("雷雳网桥不可用，或地址参数无效")
        }
        if let upstream {
            guard machine.canHost, upstream == machine.upstream, Hardware.isEthernetName(upstream) else {
                throw BridgeError("需要可用的 Wi-Fi 或以太网出口，请检查 VPN 和网络设置")
            }
        } else if machine.hasVPN {
            throw BridgeError("VPN 正在管理默认路由，已保留原网络")
        }
        guard !machine.ipv4Addresses.contains(where: { $0.hasPrefix(subnet) }) else {
            throw BridgeError("共享网段与已有接口冲突，请在主机重新开启共享")
        }
    }

    public func pfRules(allowed: Set<Int>) throws -> String {
        guard let upstream, Hardware.isEthernetName(upstream), Hardware.isBridgeName(bridge), lease.valid,
              allowed.allSatisfy({ (2...6).contains($0) }) else { throw BridgeError("网络共享参数无效") }
        let addresses = allowed.sorted().map { subnet + String($0) }
        var rules = [String]()
        // Each active lease gets a /32 NAT rule. Never NAT the entire bridge.
        for address in addresses {
            rules.append("nat on \(upstream) inet from \(address)/32 to any -> (\(upstream))")
        }
        rules.append("block drop in quick on ! \(bridge) inet from \(subnet)0/29 to any")
        for slot in 2...6 where !allowed.contains(slot) {
            rules.append("block drop in quick on \(bridge) inet from \(subnet)\(slot)/32 to any")
        }
        return rules.joined(separator: "\n") + "\n"
    }
}

/// Narrow seam for deterministic failure injection. Production only runs
/// absolute system executables with individual, validated arguments.
public protocol RoutingSystem: AnyObject {
    func execute(_ binary: String, _ args: [String], _ input: String?) throws -> String
    func installDNS(_ plan: RoutePlan) throws
    func clearDNS()
    func snapshot() -> MachineSnapshot
}

public final class NativeRoutingSystem: RoutingSystem {
    private var dnsSession: SCDynamicStore?
    public init() {}
    public func snapshot() -> MachineSnapshot { Hardware.snapshot() }

    public func execute(_ binary: String, _ args: [String], _ input: String?) throws -> String {
        guard ["/sbin/ifconfig", "/sbin/pfctl", "/usr/sbin/sysctl", "/sbin/route"].contains(binary) else {
            throw BridgeError("命令不可用")
        }
        let result = try ShellTool.run(binary, args, input: input.map { Data($0.utf8) }, timeout: 6, includeErrors: true)
        guard result.status == 0 else {
            let line = result.output.split(separator: "\n").last.map(String.init) ?? ""
            throw BridgeError("\(URL(fileURLWithPath: binary).lastPathComponent) · \(TextSafety.label(line, limit: 170))")
        }
        return result.output
    }

    public func installDNS(_ plan: RoutePlan) throws {
        let options = [kSCDynamicStoreUseSessionKeys as String: true] as CFDictionary
        guard let store = SCDynamicStoreCreateWithOptions(nil, "FlashBridge.Session" as CFString, options, nil, nil)
            else { throw BridgeError("无法建立临时 DNS 会话") }
        let prefix = "State:/Network/Service/\(UUID().uuidString)"
        let dns: [String: Any] = [
            kSCPropNetDNSServerAddresses as String: plan.lease.dns,
            kSCPropNetDNSSupplementalMatchDomains as String: [""],
            kSCPropNetDNSSupplementalMatchOrders as String: [1],
            kSCPropNetDNSSearchOrder as String: 1
        ]
        // The dynamic store removes these keys when this helper exits, even on a crash.
        var settings: [String: Any] = [prefix + "/DNS": dns]
        if snapshot().upstream == nil {
            settings[prefix + "/IPv4"] = [
                kSCPropInterfaceName as String: plan.bridge,
                kSCPropNetIPv4Addresses as String: [plan.address],
                kSCPropNetIPv4SubnetMasks as String: ["255.255.255.248"],
                kSCPropNetIPv4Router as String: plan.lease.gateway
            ] as [String: Any]
        }
        guard SCDynamicStoreSetMultiple(store, settings as CFDictionary, nil, nil) else {
            throw BridgeError("系统拒绝添加临时 DNS")
        }
        dnsSession = store
    }
    public func clearDNS() { dnsSession = nil }
}

public final class RouteTransaction {
    private let system: RoutingSystem
    public let plan: RoutePlan
    public let anchor: String
    private var addedAddress = false
    private var addedRoutes = [String]()
    private var dns = false
    private var pfToken: String?
    private var pfLoaded = false
    private var changedForwarding = false
    private var allowed = Set<Int>()
    private var started = false
    private static let pf = "/sbin/pfctl", sysctl = "/usr/sbin/sysctl", route = "/sbin/route", ifconfig = "/sbin/ifconfig"

    public init(plan: RoutePlan, system: RoutingSystem) {
        self.plan = plan; self.system = system
        anchor = "com.apple/891.FlashBridge-" + UUID().uuidString.prefix(12)
    }

    public func start() throws {
        guard !started, !addedAddress else { throw BridgeError("已处于共享会话") }
        try plan.validate(system.snapshot())
        do {
            if plan.isHost { try preparePF() }
            _ = try system.execute(Self.ifconfig, [plan.bridge, "inet", plan.address, "netmask", "255.255.255.248", "alias"], nil)
            addedAddress = true
            if !plan.isHost {
                // More specific routes leave the user's default route and DHCP configuration intact.
                for network in ["0.0.0.0/1", "128.0.0.0/1"] {
                    _ = try system.execute(Self.route, ["-n", "add", "-net", network, plan.lease.gateway,
                                                       "-ifp", plan.bridge, "-ifa", plan.address], nil)
                    addedRoutes.append(network)
                }
                try system.installDNS(plan); dns = true
                try checkPaths()
            }
            started = true
        } catch {
            let problems = stop()
            if !problems.isEmpty { throw BridgeError(error.localizedDescription + " · 清理失败 " + problems.joined(separator: " / ")) }
            throw error
        }
    }

    private func preparePF() throws {
        let nat = try system.execute(Self.pf, ["-s", "nat"], nil)
        let filter = try system.execute(Self.pf, ["-s", "rules"], nil)
        guard nat.contains("nat-anchor \"com.apple/*\""), filter.contains("anchor \"com.apple/*\"") else {
            throw BridgeError("当前 PF 配置缺少 macOS 的共享锚点，已保留现有防火墙。可改用系统互联网共享。")
        }
        let rules = try plan.pfRules(allowed: [])
        _ = try system.execute(Self.pf, ["-n", "-a", anchor, "-f", "-"], rules)
        let response = try system.execute(Self.pf, ["-E"], nil)
        let tokens = response.split(separator: "\n").filter { $0.lowercased().contains("token") }
        guard let raw = tokens.last?.split(whereSeparator: { !$0.isNumber }).last,
              let token = UInt64(raw) else { throw BridgeError("未能取得 PF 会话标识，已停止共享") }
        pfToken = String(token)
        _ = try system.execute(Self.pf, ["-a", anchor, "-f", "-"], rules)
        pfLoaded = true
    }

    public func setLeases(_ slots: Set<Int>) throws {
        guard started, plan.isHost else { throw BridgeError("没有运行中的共享会话") }
        guard allowed != slots else { return }
        let rules = try plan.pfRules(allowed: slots)
        let removed = allowed.subtracting(slots)
        _ = try system.execute(Self.pf, ["-a", anchor, "-f", "-"], rules)
        allowed = slots
        for slot in removed {
            _ = try system.execute(Self.pf, ["-k", plan.subnet + String(slot)], nil)
        }
        if !slots.isEmpty && !changedForwarding {
            let current = try system.execute(Self.sysctl, ["-n", "net.inet.ip.forwarding"], nil).trimmingCharacters(in: .whitespacesAndNewlines)
            guard current == "0" || current == "1" else { throw BridgeError("无法读取 IPv4 转发状态") }
            if current == "0" {
                _ = try system.execute(Self.sysctl, ["-w", "net.inet.ip.forwarding=1"], nil)
                changedForwarding = true
            }
        } else if slots.isEmpty && changedForwarding {
            _ = try system.execute(Self.sysctl, ["-w", "net.inet.ip.forwarding=0"], nil)
            changedForwarding = false
        }
    }

    private func checkPaths() throws {
        for address in ["1.1.1.1", "223.5.5.5"] {
            let route = try system.execute(Self.route, ["-n", "get", address], nil)
            let fields = route.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace) }
            guard fields.contains(where: { $0 == ["interface:", Substring(plan.bridge)] }),
                  fields.contains(where: { $0 == ["gateway:", Substring(plan.lease.gateway)] })
                else { throw BridgeError("其他路由优先于雷雳网桥，请检查 VPN 或静态路由") }
        }
    }

    public func verify() throws {
        let current = system.snapshot()
        guard started, current.bridge?.ready == true, current.bridge?.name == plan.bridge,
              current.bridge?.ipv4.contains(plan.address) == true else { throw BridgeError("雷雳已断开或临时地址已失效") }
        if plan.isHost {
            guard current.upstream == plan.upstream else { throw BridgeError("上网出口发生变化，请重新开启共享") }
        } else {
            guard !current.hasVPN else { throw BridgeError("检测到 VPN 已接管网络") }
            try checkPaths()
        }
    }

    /// Only undo successful operations, in reverse order. Never flush the PF
    /// ruleset, disable PF globally, or replace the machine's primary route.
    @discardableResult
    public func stop() -> [String] {
        var problems = [String]()
        func undo(_ binary: String, _ args: [String]) -> Bool {
            do { _ = try system.execute(binary, args, nil); return true }
            catch { problems.append(error.localizedDescription); return false }
        }
        started = false
        if dns { system.clearDNS(); dns = false }
        for network in addedRoutes.reversed() {
            if undo(Self.route, ["-n", "delete", "-net", network, plan.lease.gateway]) {
                addedRoutes.removeAll { $0 == network }
            }
        }
        if changedForwarding, undo(Self.sysctl, ["-w", "net.inet.ip.forwarding=0"]) { changedForwarding = false }
        if pfLoaded {
            for slot in allowed { _ = undo(Self.pf, ["-k", plan.subnet + String(slot)]) }
            allowed.removeAll()
            let nat = undo(Self.pf, ["-a", anchor, "-F", "nat"])
            let rules = undo(Self.pf, ["-a", anchor, "-F", "rules"])
            pfLoaded = !(nat && rules)
        }
        if let token = pfToken, undo(Self.pf, ["-X", token]) { pfToken = nil }
        if addedAddress, undo(Self.ifconfig, [plan.bridge, "inet", plan.address, "-alias"]) { addedAddress = false }
        return problems
    }
    deinit { _ = stop() }
}
