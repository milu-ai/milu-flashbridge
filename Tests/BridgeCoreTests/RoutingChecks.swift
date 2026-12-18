import BridgeCore
import Foundation

final class MockNetwork: RoutingSystem {
    var machine = MachineSnapshot()
    var operations = [String]()
    var failAt: Int?
    var addresses = Set<String>(), routes = Set<String>(), anchors = Set<String>()
    var dnsInstalled = false, ownsPFToken = false, forwarding = false
    var ignoreAnchor = false
    var empty: Bool {
        addresses.isEmpty && routes.isEmpty && anchors.isEmpty && !dnsInstalled && !ownsPFToken && !forwarding
    }
    init() {
        machine.bridge = BridgeInterface(name:"bridge9", index:8, linkLocal:"fe80::1", ipv4:["169.254.128.43"], members:["en3"], active:true)
        machine.upstream = "en5"
    }
    func snapshot() -> MachineSnapshot { machine }
    func record(_ description: String) throws {
        operations.append(description)
        if operations.count == failAt { throw BridgeError("injected error at \(description)") }
    }
    func execute(_ binary: String, _ args: [String], _ input: String?) throws -> String {
        try record(binary + " " + args.joined(separator:" "))
        if binary == "/sbin/pfctl" {
            if args == ["-s","nat"] { return ignoreAnchor ? "" : #"nat-anchor "com.apple/*" all"# }
            if args == ["-s","rules"] { return #"anchor "com.apple/*" all"# }
            if args == ["-E"] { ownsPFToken = true; return "pf enabled\nToken : 7182355522222\n" }
            if args == ["-X","7182355522222"] { ownsPFToken = false; return "" }
            if args.first == "-a" {
                guard args[1].hasPrefix("com.apple/891.FlashBridge-") else { throw BridgeError("Unscoped PF") }
                if args[2] == "-f" { anchors.insert(args[1]) }
                if args[2] == "-F" { anchors.remove(args[1]) }
            }
        }
        if binary == "/sbin/ifconfig" {
            if args.last == "alias" { addresses.insert(args[2]); machine.bridge?.ipv4.append(args[2]) }
            else { addresses.remove(args[2]); machine.bridge?.ipv4.removeAll { $0 == args[2] } }
        }
        if binary == "/usr/sbin/sysctl" {
            if args[0] == "-n" { return forwarding ? "1\n" : "0\n" }
            forwarding = args[1].hasSuffix("=1")
        }
        if binary == "/sbin/route" {
            if args[1] == "add" { routes.insert(args[3]) }
            if args[1] == "delete" { routes.remove(args[3]) }
            if args[1] == "get" { return "route to: host\n    gateway: 10.239.44.1\n  interface: bridge9\n" }
        }
        return ""
    }
    func installDNS(_ plan: RoutePlan) throws { try record("dns"); dnsInstalled = true }
    func clearDNS() { dnsInstalled = false }
}

func routeTests() throws {
    let lease = InternetLease(network:44, slot:2, dns:["1.1.1.1"])
    let host = RoutePlan(bridge:"bridge9", upstream:"en5", lease:lease)
    let client = RoutePlan(bridge:"bridge9", upstream:nil, lease:lease)
    let mock = MockNetwork()
    let sharing = RouteTransaction(plan:host, system:mock)
    try sharing.start()
    try check(!mock.forwarding, "无人使用时不启用 IP 转发")
    try sharing.setLeases([2,3])
    try sharing.verify()
    try check(mock.forwarding && mock.ownsPFToken && mock.anchors.count == 1, "同一主机共用独立 PF 锚点")
    try sharing.setLeases([3])
    try check(mock.forwarding && mock.operations.contains("/sbin/pfctl -k 10.239.44.2"), "移除一台只收回对应租约")
    try sharing.setLeases([])
    try check(!mock.forwarding, "最后一台退出后恢复转发")
    try check(sharing.stop().isEmpty && mock.empty, "主机回滚全部临时设置")
    let old = MockNetwork(); old.forwarding = true
    let owner = RouteTransaction(plan:host, system:old)
    try owner.start(); try owner.setLeases([2]); owner.stop()
    try check(old.forwarding && !old.operations.contains(where: { $0.contains("forwarding=0") }), "保留原本已开启的系统转发")
    let other = MockNetwork(); other.ignoreAnchor = true
    try expectFailure("非标准 PF 配置安全拒绝") { try RouteTransaction(plan:host,system:other).start() }
    try check(other.empty, "未动已有防火墙")
    let wrong = MockNetwork(); wrong.machine.ipv4Addresses = ["10.239.44.3"]
    try expectFailure("检测现有地址冲突") { try client.validate(wrong.snapshot()) }
    wrong.machine.ipv4Addresses = []
    wrong.machine.upstream = "utun7"
    try expectFailure("避免 VPN 冲突") { try client.validate(wrong.snapshot()) }
    try expectFailure("拒绝伪造接口名") {
        _ = try RoutePlan(bridge:"bridge9", upstream:"en5;echo", lease:lease).pfRules(allowed:[2])
    }
    try expectFailure("拒绝越界租约") { _ = try host.pfRules(allowed:[0,1,7]) }
    let clientMock = MockNetwork()
    let routing = RouteTransaction(plan:client, system:clientMock)
    try routing.start()
    try check(clientMock.routes == ["0.0.0.0/1","128.0.0.0/1"] && clientMock.dnsInstalled, "客户机应用临时路由和 DNS")
    try routing.verify()
    clientMock.machine.bridge?.active = false
    try expectFailure("检测拔线") { try routing.verify() }
    try check(routing.stop().isEmpty && routing.stop().isEmpty && clientMock.empty, "退出恢复且重复停止无副作用")
    for plan in [host, client] {
        let dryRun = MockNetwork()
        let successful = RouteTransaction(plan:plan, system:dryRun)
        try successful.start()
        if plan.isHost { try successful.setLeases([2,3]) }
        let steps = dryRun.operations.count
        successful.stop()
        for n in 1...steps {
            let failing = MockNetwork()
            failing.failAt = n
            let t = RouteTransaction(plan:plan, system:failing)
            var threw = false
            do {
                try t.start()
                if plan.isHost { try t.setLeases([2,3]) }
            } catch { threw = true }
            t.stop()
            guard failing.empty && threw else { throw BridgeError("未恢复状态 \(n) \(failing.operations)") }
        }
        try check(true, "\(plan.isHost ? "主机" : "客户机") \(steps) 个步骤逐项注入故障，均完成回滚")
    }
    let actual = RoutePlan(bridge:"bridge0", upstream:"en1", lease:lease)
    let rules = try actual.pfRules(allowed:[2,4])
    let syntax = try ShellTool.run("/sbin/pfctl",["-n","-a","com.apple/891.FlashBridge-DryRun","-f","-"],input:Data(rules.utf8),includeErrors:true)
    try check(syntax.status == 0, "macOS PF 仅解析验证（-n）")
    let script = RouteSession.bootstrap(path:"/Some 路径/User's dir/BridgeRoute", digest:String(repeating:"a",count:64), id:UUID(), user:501)
    let verify = try ShellTool.run("/bin/sh",["-n"],input:Data(script.utf8))
    try check(verify.status == 0, "含空格和引号的助手启动脚本仅语法检查")
}
