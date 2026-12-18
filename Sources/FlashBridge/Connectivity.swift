import SwiftUI
import AppKit
import BridgeCore
import Darwin

extension AppState {
    func startHost(automatic:Bool = false) {
        guard !access.restricted,!helperStarting,!paused else { return }
        guard !internetPeers.isDisjoint(with:paired.map(\.id)) else {
            if !automatic { section = .internet;panel = .networkAccess }
            return
        }
        if !automatic { autoNetworkPaused = false }
        guard state == .off, let bridge = machine.bridge, bridge.ready, !paired.isEmpty else {
            tell("请先接线并与另一台 Mac 配对",warning:true); return
        }
        guard let output = machine.upstream, machine.canHost else {
            tell("请检查上网出口。使用 VPN 时，麋鹿闪桥会保留当前网络。",warning:true); return
        }
        let options = (1...254).filter { n in !machine.ipv4Addresses.contains { $0.hasPrefix("10.239.\(n).") } }
        guard let number = options.randomElement() else { tell("无法分配临时地址", warning:true); return }
        let dns = machine.dns.filter { InternetLease(network:number,slot:2,dns:[$0]).valid }
        guard !dns.isEmpty else {
            tell("没有找到可用的 IPv4 DNS，请检查本机 DNS 设置或改用系统互联网共享",warning:true)
            return
        }
        let plan = RoutePlan(bridge:bridge.name, upstream:output,
                             lease:.init(network:number,slot:2,dns:Array(dns.prefix(3))))
        beginSession(plan,phase:.starting,automatic:automatic)
    }

    func connectInternet(_ id:String? = nil,automatic:Bool = false) {
        guard state == .off,!paused,!access.restricted,!helperStarting else { return }
        if !automatic { autoNetworkPaused = false }
        guard let host = availableHosts.first(where: { $0.id == (id ?? availableHosts.first?.id) }) else {
            section = .internet
            tell("请先在已联网的 Mac 上点「共享本机网络」"); return
        }
        if availableHosts.count > 1, id == nil {
            section = .internet; tell("有多个可用出口，请选择其中一台"); return
        }
        guard !machine.hasVPN else { tell("检测到 VPN 正在接管默认路由，已保留原网络",warning:true); return }
        let request = UUID();sessionID = request;networkAutomatic = automatic
        state = .asking(host.id)
        mesh?.requestInternet(host.id)
        record("正在申请 \(host.name) 的网络")
        DispatchQueue.main.asyncAfter(deadline:.now() + 12) { [weak self] in
            guard let self,self.sessionID == request,self.state == .asking(host.id) else { return }
            self.autoNetworkPaused = true;self.endNetwork(); self.tell("对方未分配地址，请检查主机上的共享状态",warning:true)
        }
    }

    func useLease(_ lease: InternetLease, host id: String) {
        guard state == .asking(id), let bridge = machine.bridge, lease.valid else { return }
        if networkAutomatic && (access.gateway != id || !helperReady || autoNetworkPaused) { endNetwork();return }
        beginSession(.init(bridge:bridge.name,upstream:nil,lease:lease),phase:.applying(id),automatic:networkAutomatic)
    }

    func setAutoNetwork(host:Bool,gateway:String?) {
        guard mayGrant,!access.restricted,(!host || !internetPeers.isEmpty),
              gateway == nil || trusted[gateway!] != nil else { return }
        access.autoHost = host
        access.gateway = host ? nil:gateway
        if host || gateway != nil { access.reuseHelper = true }
        saveAccess();autoNetworkPaused = false
        if networkAutomatic && ((state.hostID != nil && state.hostID != gateway) || (state == .starting && !host)) { endNetwork() }
        resumeNetworkIfNeeded()
    }
    func resumeNetworkIfNeeded() {
        guard state == .off,!paused,!access.restricted,!autoNetworkPaused,
              access.reuseHelper,helperReady,router != nil,!helperStarting,
              !machine.hasVPN,machine.bridge?.ready == true,Date() > networkRetryAfter else { return }
        if let id = access.gateway {
            guard trusted[id] != nil,availableHosts.contains(where:{ $0.id == id }),
                  access.relinquishing[id] == nil else { return }
            networkRetryAfter = Date().addingTimeInterval(5)
            connectInternet(id,automatic:true)
        } else if access.autoHost,canStart,!internetPeers.isDisjoint(with:paired.map(\.id)),
                  !machine.dns.isEmpty {
            networkRetryAfter = Date().addingTimeInterval(10)
            startHost(automatic:true)
        }
    }
    func prepareHelper() {
        guard mayGrant,!access.restricted,router == nil,state == .off else { return }
        access.reuseHelper = true;saveAccess()
        helperStarting = true;lastNetworkError = nil
        makeRouter().prepare()
    }
    func disableHelper() {
        access.autoHost = false;access.gateway = nil;access.reuseHelper = false
        saveAccess()
        endNetwork(terminate:true)
    }
    private func makeRouter() -> RouteSession {
        let generation = UUID()
        routeGeneration = generation
        #if SEALED_ROUTE
        let seal = NetworkHelperSeal.sha256
        #else
        let seal = ""
        #endif
        let session = RouteSession(expectedDigest:seal,reusable:access.reuseHelper) { [weak self] event in
            DispatchQueue.main.async {
                guard let self,self.routeGeneration == generation else { return }
                self.routeEvent(event)
            }
        }
        router = session
        return session
    }
    private func beginSession(_ next:RoutePlan,phase:NetworkState,automatic:Bool) {
        guard !automatic || (router != nil && helperReady) else { endNetwork();return }
        sessionID = UUID();networkAutomatic = automatic
        plan = next;state = phase;probe = nil;lastNetworkError = nil
        let session = router ?? makeRouter()
        updatePower();session.start(next,allowPrompt:!automatic)
    }

    private func routeEvent(_ event: RouteSession.Event) {
        switch event {
        case .ready:
            guard state != .stopping else { return }
            helperReady = access.reuseHelper
            if state == .starting {
                guard !internetPeers.isEmpty else { endNetwork();return }
                state = .sharing; mesh?.advertiseInternet(true,to:internetPeers.intersection(accessReady)); tell("已开启共享，获授权的 Mac 可以一键上网")
            } else if case .applying(let id) = state {
                state = .using(id); mesh?.joinComplete(id)
                tell("已接入 \(displayName(id))，可检查外网连通性")
            }
        case .allowed(let slots):
            guard state == .sharing, let plan else { return }
            for (id, slot) in grants where slots.contains(slot) && !leaseSent.contains(id) {
                leaseSent.insert(id)
                let lease = InternetLease(network:plan.lease.network,slot:slot,dns:plan.lease.dns)
                mesh?.grantInternet(lease, to:id)
            }
        case .standby(let issue):
            let wasPreparing = helperStarting
            helperStarting = false;helperReady = true
            releaseConnections()
            state = .off;plan = nil;updatePower()
            if let issue {
                lastNetworkError = issue;networkRetryAfter = Date().addingTimeInterval(10)
                tell(issue+" · 已恢复网络，助手待命",warning:true)
            } else if wasPreparing { tell("助手已就绪，本次运行可重复使用") }
            else { record("已恢复网络，助手待命") }
        case .stopped(let error):
            helperReady = false;helperStarting = false
            releaseConnections()
            state = .off; router = nil; plan = nil; updatePower()
            if let error {
                lastNetworkError = error; tell(error,warning:true)
            } else { tell("网络共享已结束") }
        }
    }

    func allocate(_ id: String) {
        guard state == .sharing,accessReady.contains(id),paired.contains(where:{ $0.id == id }), access.permits(.internet,from:id) else {
            mesh?.denyInternet(id,reason:"主机暂未允许本机使用网络"); return
        }
        if let slot = grants[id], let plan, leaseSent.contains(id) {
            mesh?.grantInternet(.init(network:plan.lease.network,slot:slot,dns:plan.lease.dns),to:id)
            return
        }
        guard grants[id] == nil else { return }
        guard let slot = (2...6).first(where: { !grants.values.contains($0) }) else {
            mesh?.denyInternet(id,reason:"可用地址已分配完毕"); return
        }
        grants[id] = slot; router?.update(slots:Set(grants.values))
        let current = sessionID
        DispatchQueue.main.asyncAfter(deadline:.now() + 180) { [weak self] in
            guard let self, current == self.sessionID, self.grants[id] == slot, !self.guests.contains(id) else { return }
            self.mesh?.denyInternet(id,reason:"连接已超时，请重试"); self.release(id)
        }
    }
    func release(_ id: String) {
        guard grants.removeValue(forKey:id) != nil else { return }
        guests.remove(id); leaseSent.remove(id)
        router?.update(slots:Set(grants.values))
        record("已收回 \(displayName(id)) 的共享地址")
    }
    func peerGone(_ id: String) {
        if state.hostID == id { endNetwork() }
        else if state == .sharing { release(id) }
    }
    private func releaseConnections() {
        if let host = state.hostID { mesh?.leaveInternet(host) }
        mesh?.advertiseInternet(false)
        grants.removeAll(); guests.removeAll(); leaseSent.removeAll()
        probeID = UUID(); probe = nil; probing = false
    }

    func disconnectManually() {
        autoNetworkPaused = access.autoHost || access.gateway != nil
        endNetwork()
    }
    func endNetwork(terminate:Bool = false) {
        guard state != .off && state != .stopping || terminate && router != nil else { return }
        sessionID = UUID();networkRetryAfter = Date().addingTimeInterval(3)
        releaseConnections()
        if let router {
            state = .stopping
            if !terminate && access.reuseHelper { router.standby() }
            else { router.stop() }
        } else { state = .off;plan = nil;updatePower() }
    }

    func probeInternet() {
        guard !probing else { return }
        let token = UUID()
        probing = true; probe = nil; probeID = token
        let expected = state.hostID != nil ? plan?.address : nil
        DispatchQueue.global(qos:.utility).async { [weak self] in
            // DNS + IPv4 TLS. No peer identity, local IP, name or file is sent.
            var args = ["--disable", "--ipv4", "--noproxy", "*", "--fail", "--silent",
                        "--max-time", "8", "--connect-timeout", "5", "--output", "/dev/null",
                        "--write-out", "%{http_code} %{local_ip}", "https://www.apple.com/library/test/success.html"]
            if let expected { args.insert(contentsOf:["--interface",expected],at:1) }
            let result = try? ShellTool.run("/usr/bin/curl",args,timeout:12)
            let fields = result?.output.split(separator:" ") ?? []
            let ok = result?.status == 0 && fields.first == "200" && (expected == nil || fields.last.map(String.init) == expected)
            DispatchQueue.main.async {
                guard let self, token == self.probeID else { return }
                self.probing = false
                self.probe = ok ? (expected != nil ? "雷雳共享网络可上网" : "本机 IPv4 网络可用") : "未能连通 Apple 测试页，请检查 DNS、网络登录或代理"
                self.record(self.probe!, warning:!ok)
            }
        }
    }

    func systemSettings(_ action: String) {
        let suffix: String
        switch action {
        case "network": suffix = "com.apple.Network-Settings.extension"
        case "firewall": suffix = "com.apple.Network-Settings.extension?Firewall"
        case "privacy": suffix = "com.apple.preference.security?Privacy_LocalNetwork"
        case "sharing": suffix = "com.apple.Sharing-Settings.extension"
        default: suffix = "com.apple.Network-Settings.extension"
        }
        guard let url = URL(string:"x-apple.systempreferences:" + suffix) else { return }
        if !NSWorkspace.shared.open(url) { tell("请在「系统设置」中打开相关面板",warning:true) }
    }
    func openShare(_ peer: NearbyMac, screen: Bool) {
        guard let bridge = machine.bridge, peer.ready, TextSafety.address(peer.address,family:AF_INET6),
              Hardware.isBridgeName(bridge.name),
              let url = URL(string:"\(screen ? "vnc" : "smb")://[\(peer.address)%25\(bridge.name)]/") else {
            tell("无法生成连接地址",warning:true); return
        }
        if !NSWorkspace.shared.open(url) { tell("无法打开服务，请先在对方的系统设置中启用共享",warning:true) }
    }
}
