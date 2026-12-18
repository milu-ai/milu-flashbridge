import Foundation
import Darwin
import SystemConfiguration

public struct PortInfo: Identifiable, Hashable {
    public let number: Int
    public let capacity: String
    public let devices: [String]
    public let connected: Bool
    public var id: Int { number }
    public init(number: Int, capacity: String, devices: [String], connected: Bool) {
        self.number = number
        self.capacity = capacity
        self.devices = devices
        self.connected = connected
    }
}

public struct BridgeInterface: Equatable {
    public var name: String
    public var index: UInt32
    public var linkLocal: String
    public var ipv4: [String]
    public var members: [String]
    public var active: Bool
    public var ready: Bool { index > 0 && !linkLocal.isEmpty && active }
    public init(name: String, index: UInt32, linkLocal: String, ipv4: [String], members: [String], active: Bool) {
        self.name = name; self.index = index; self.linkLocal = linkLocal
        self.ipv4 = ipv4; self.members = members; self.active = active
    }
}

public struct MachineSnapshot {
    public var bridge: BridgeInterface?
    public var upstream: String?
    public var upstreamLabel: String?
    public var dns: [String] = []
    public var ipv4Addresses: [String] = []
    public var rx: UInt64 = 0
    public var tx: UInt64 = 0
    public var wideCounters = false
    public var hasVPN: Bool { upstream?.hasPrefix("utun") == true || upstream?.hasPrefix("ppp") == true }
    public var canHost: Bool {
        guard let upstream else { return false }
        return Hardware.isEthernetName(upstream) && upstream != bridge?.name
            && !(bridge?.members.contains(upstream) ?? false)
    }
    public init() {}
}

public enum Hardware {
    public static func isBridgeName(_ name: String) -> Bool { matches(name, prefix: "bridge") }
    public static func isEthernetName(_ name: String) -> Bool { matches(name, prefix: "en") }
    private static func matches(_ name: String, prefix: String) -> Bool {
        let rest = name.dropFirst(prefix.count)
        return name.hasPrefix(prefix) && (1...4).contains(rest.count) && rest.utf8.allSatisfy { (48...57).contains($0) }
    }

    public static func ports() throws -> [PortInfo] {
        let result = try ShellTool.run("/usr/sbin/system_profiler", ["SPThunderboltDataType", "-json"], timeout: 20)
        guard result.status == 0 else { throw BridgeError("未能读取系统报告，请稍后刷新") }
        return try parsePorts(Data(result.output.utf8))
    }

    public static func parsePorts(_ json: Data) throws -> [PortInfo] {
        typealias Row = [String: Any]
        guard let root = try JSONSerialization.jsonObject(with: json) as? Row,
              let entries = root["SPThunderboltDataType"] as? [Row] else { throw BridgeError("无法识别雷雳报告") }
        var ports = [PortInfo]()
        func names(_ items: [Row]) -> [String] {
            items.prefix(30).flatMap { row -> [String] in
                let name = (row["device_name_key"] ?? row["_name"]) as? String ?? "雷雳设备"
                return [TextSafety.label(name)] + names(row["_items"] as? [Row] ?? [])
            }
        }
        for bus in entries {
            let devices = names(bus["_items"] as? [Row] ?? [])
            let portsOnBus = bus.keys.sorted().filter { $0.hasPrefix("receptacle_") && $0.hasSuffix("_tag") }
            for (index, key) in portsOnBus.enumerated() {
                guard let info = bus[key] as? Row else { continue }
                let number = Int("\(info["receptacle_id_key"] ?? "")") ?? ports.count + 1
                let state = info["receptacle_status_key"] as? String ?? ""
                let online = state.contains("no_devices") ? false : !state.isEmpty || !devices.isEmpty
                let names = online && (portsOnBus.count == 1 || index == 0) ? devices : []
                let speed = (info["current_speed_key"] as? String ?? "未知").replacingOccurrences(of: "Up to ", with: "")
                ports.append(.init(number: number, capacity: speed, devices: names, connected: online))
            }
        }
        return ports.sorted { $0.number < $1.number }
    }

    private static func preferences(_ name: String) -> [String: Any] {
        let path = "/Library/Preferences/SystemConfiguration/\(name).plist"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
              else { return [:] }
        return plist
    }

    /// Only use a system-created Thunderbolt bridge or an all-Thunderbolt member list.
    /// A Docker, VM or user bridge may also be called bridge0.
    public static func bridgeConfig(preferences: [String: Any], interfaces: [String: Any]) -> (String, [String])? {
        typealias Row = [String: Any]
        let virtual = preferences["VirtualNetworkInterfaces"] as? Row
        let bridges = virtual?["Bridge"] as? [String: Row] ?? [:]
        let thunderbolt = Set((interfaces["Interfaces"] as? [Row] ?? []).compactMap { entry -> String? in
            let info = entry["SCNetworkInterfaceInfo"] as? Row
            let name = info?["UserDefinedName"] as? String ?? ""
            guard ["thunderbolt", "雷雳", "雷電", "雷霆"].contains(where: { name.lowercased().hasPrefix($0) }) else { return nil }
            return entry["BSD Name"] as? String
        })
        for name in bridges.keys.sorted() where isBridgeName(name) {
            let info = bridges[name] ?? [:]
            let automatic = (info["Options"] as? Row)?["__AUTO__"] as? String == "thunderbolt-bridge"
            let members = info["Interfaces"] as? [String] ?? []
            guard !members.isEmpty, members.allSatisfy(isEthernetName) else { continue }
            if Set(members).isSubset(of: thunderbolt) || (automatic && thunderbolt.isEmpty) {
                return (name, members)
            }
        }
        return nil
    }

    /// Traditional getifaddrs.if_data counters wrap every 4 GiB, which can be
    /// less than one sampling interval on a Thunderbolt 5 link.
    private static func wideTraffic(index: UInt32) -> (UInt64, UInt64)? {
        guard index > 0 else { return nil }
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, Int32(bitPattern:index)]
        var size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0, size < 16_777_216 else { return nil }
        var buffer = Data(count:size)
        let status = buffer.withUnsafeMutableBytes { sysctl(&mib, 6, $0.baseAddress, &size, nil, 0) }
        guard status == 0 else { return nil }
        return buffer.withUnsafeBytes { bytes -> (UInt64,UInt64)? in
            var position = 0
            while position + 4 <= size {
                let length = Int(bytes.loadUnaligned(fromByteOffset:position,as:UInt16.self))
                guard length >= 4 && length <= size-position else { return nil }
                if bytes[position+3] == RTM_IFINFO2, length >= MemoryLayout<if_msghdr2>.size {
                    let value = bytes.loadUnaligned(fromByteOffset:position,as:if_msghdr2.self)
                    if value.ifm_index == index { return (value.ifm_data.ifi_ibytes,value.ifm_data.ifi_obytes) }
                }
                position += length
            }
            return nil
        }
    }

    public static func snapshot() -> MachineSnapshot {
        var result = MachineSnapshot()
        let config = bridgeConfig(preferences: preferences("preferences"), interfaces: preferences("NetworkInterfaces"))
        let store = SCDynamicStoreCreate(nil, "FlashBridge.Read" as CFString, nil, nil)
        func state(_ path: String) -> [String: Any] {
            guard let store else { return [:] }
            return SCDynamicStoreCopyValue(store, path as CFString) as? [String: Any] ?? [:]
        }
        let global = state("State:/Network/Global/IPv4")
        result.upstream = global["PrimaryInterface"] as? String
        if let service = global["PrimaryService"] as? String {
            result.upstreamLabel = state("Setup:/Network/Service/\(service)")["UserDefinedName"] as? String
        }
        result.dns = (state("State:/Network/Global/DNS")["ServerAddresses"] as? [String] ?? [])
            .filter { TextSafety.address($0, family: AF_INET) && !$0.hasPrefix("127.") && $0 != "0.0.0.0" }
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return result }
        defer { freeifaddrs(first) }
        var local = "", v4 = [String](), running = false
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let row = cursor?.pointee {
            cursor = row.ifa_next
            let name = String(cString: row.ifa_name)
            guard let address = row.ifa_addr else { continue }
            let family = Int32(address.pointee.sa_family)
            let isBridge = config?.0 == name
            if family == AF_INET || (isBridge && family == AF_INET6) {
                var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
                let ip = String(String(cString: buffer).prefix { $0 != "%" })
                if family == AF_INET {
                    result.ipv4Addresses.append(ip)
                    if isBridge { v4.append(ip) }
                } else if ip.hasPrefix("fe80:") { local = ip }
            } else if isBridge && family == AF_LINK {
                if let data = row.ifa_data?.assumingMemoryBound(to: if_data.self).pointee {
                    result.rx = UInt64(data.ifi_ibytes)
                    result.tx = UInt64(data.ifi_obytes)
                }
                running = (row.ifa_flags & UInt32(IFF_RUNNING | IFF_UP)) == UInt32(IFF_RUNNING | IFF_UP)
            }
        }
        if let (name, members) = config {
            let link = state("State:/Network/Interface/\(name)/Link")["Active"] as? Bool
            if let counters = wideTraffic(index:if_nametoindex(name)) {
                result.rx = counters.0; result.tx = counters.1; result.wideCounters = true
            }
            result.bridge = .init(name: name, index: if_nametoindex(name), linkLocal: local, ipv4: v4,
                                  members: members, active: link ?? (running && !local.isEmpty))
        }
        return result
    }

    public static func modelName() -> String {
        var length = 0
        guard sysctlbyname("hw.model", nil, &length, nil, 0) == 0, length > 0, length <= 128 else { return "Mac" }
        var value = [CChar](repeating: 0, count: length)
        guard sysctlbyname("hw.model", &value, &length, nil, 0) == 0 else { return "Mac" }
        return String(cString: value)
    }
}
