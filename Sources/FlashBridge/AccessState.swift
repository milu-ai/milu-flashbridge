import AppKit
import BridgeCore
import ColorSync
import ServiceManagement

extension LocalSurface {
    var stableID:String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil,uuid) as String
    }
}

extension AppState {
    private var accessKey:String { "deviceAccess.v1" }
    var mayGrant:Bool { !localID.isEmpty && !wall.controlled && roamer.controlledBy == nil }
    var internetPeers:Set<String> {
        Set(access.grants.keys.filter { access.permits(.internet,from:$0) })
    }

    func restoreAccess() {
        guard !localID.isEmpty else { return }
        let stored = defaults.object(forKey:accessKey)
        let raw = stored == nil ? nil : (stored as? Data ?? Data())
        access = AccessBook.load(data:raw,owner:localID,trusted:Set(trusted.keys),
                                 legacy:desk.granted,acceptFiles:defaults.bool(forKey:"autoAcceptFiles"))
        saveAccess()
        defaults.removeObject(forKey:"access.v2")
        defaults.removeObject(forKey:"autoAcceptFiles")
        applyAccess()
    }
    func saveAccess() {
        guard !localID.isEmpty, access.owner == localID else { return }
        saveSetting(accessKey,access)
    }
    func applyAccess() {
        desk.granted = access.collaboration
        mesh?.configureAccess(desk.granted.filter { accessReady.contains($0.key) },backupRoot:desk.storage)
        nextReport = .distantPast
        updatePower()
    }
    func enableWorkstation(_ id:String) {
        guard mayGrant,trusted[id] != nil else { return }
        var policy = access.policy(id)
        policy.rights.formUnion(DeviceRight.workstation)
        editPolicy(policy,for:id)
        tell("已将 \(displayName(id)) 设为主控 · 可在授权中心逐项调整")
    }
    func setRight(_ right:DeviceRight,enabled:Bool,for id:String) {
        var policy = access.policy(id)
        policy.set(right,enabled)
        editPolicy(policy,for:id)
    }
    func editPolicy(_ policy:DeviceAccess,for id:String) {
        guard trusted[id] != nil,access.owner == localID,mayGrant else { return }
        let old = access.policy(id)
        guard policy != old else { return }
        access.save(policy,for:id)
        commitAccess([id:old])
    }
    func revokeDevice(_ id:String) {
        let old = access.policy(id)
        access.revoke(id)
        commitAccess([id:old],stopAll:true)
        tell("已收回 \(displayName(id)) 在本机的授权")
    }
    func revokeEveryDevice() {
        let old = Dictionary(uniqueKeysWithValues:trusted.keys.map { ($0,access.policy($0)) })
        access.revokeAll()
        pendingWorkstation.removeAll()
        endNetwork(terminate:true)
        commitAccess(old,stopAll:true)
        tell("已收回本机全部授权，保留配对和已保存的文件")
    }
    func restrictAccess(_ restrict:Bool) {
        guard restrict != access.restricted,restrict || mayGrant else { return }
        let old = Dictionary(uniqueKeysWithValues:trusted.keys.map { ($0,restrict ? access.policy($0):DeviceAccess()) })
        access.restricted = restrict
        if restrict { endNetwork(terminate:true) }
        commitAccess(old,stopAll:restrict)
        tell(restrict ? "已暂停本机授权，保留配置" : "已恢复本机授权")
    }
    func forgetAccess(_ id:String) {
        let old = access.policy(id)
        access.forget(id);pendingWorkstation[id] = nil
        commitAccess([id:old],stopAll:true)
        accessOffline(id); clearDeskSession(id)
        desk.plans.removeAll { $0.device == id };saveSetting("plans.v2",desk.plans)
        desk.answers.removeAll { $0.peerID == id }
        if case .grant(let device) = panel,device == id { panel = nil }
    }

    /// Apply reductions before announcing any replacement on the serial mesh
    /// queue. A revocation never unpairs a peer or removes backup history.
    private func commitAccess(_ previous:[String:DeviceAccess],stopAll:Bool = false) {
        accessGeneration = UUID()
        saveAccess();applyAccess()
        for (id,old) in previous {
            let next = access.restricted ? DeviceAccess():access.policy(id)
            func lost(_ right:DeviceRight)->Bool { stopAll || old.allows(right) && !next.allows(right) }
            if lost(.manage) { desk.awakeUntil[id] = nil }
            if lost(.view) || lost(.control) || old.fixedDisplay != next.fixedDisplay {
                if wall.publishing == id { wall.stopSharing() }
            }
            if lost(.roaming),roamer.receiver,roamer.chosenController == id { roamer.stop() }
            let folderChanged = old.folder != next.folder
            let webChanged = old.website != next.website
            mesh?.stopAccess(to:id,files:lost(.receive),folder:stopAll || folderChanged,
                             website:stopAll || webChanged && old.website != nil,
                             matchingPort:stopAll ? nil:old.website?.port,media:lost(.mediaDelivery),text:lost(.textDelivery))
            if lost(.internet),grants[id] != nil {
                mesh?.denyInternet(id,reason:"共享主机已收回网络授权")
                release(id)
            }
            if stopAll && state.hostID == id { endNetwork() }
            if paired.contains(where:{ $0.id == id }) {
                sendSummary(id)
                restoreResources(id,folder:folderChanged,web:webChanged)
                if accessReady.contains(id),!old.allows(.receive),next.allows(.receive) {
                    for item in fileOffers where item.peerID == id && !item.test {
                        mesh?.accept(item.id,directory:receiveDirectory)
                    }
                }
            }
        }
        if state == .sharing || state == .starting {
            if internetPeers.isEmpty { endNetwork() }
            else if state == .sharing { mesh?.advertiseInternet(true,to:internetPeers.intersection(accessReady)) }
        }
        updatePower()
    }
    private func restoreResources(_ id:String,folder:Bool = true,web:Bool = true) {
        guard accessReady.contains(id),!access.restricted,trusted[id] != nil,let grant = access.grants[id] else { return }
        if folder,let directory = grant.policy.folder {
            mesh?.shareFolder(directory.url,with:id,grant:directory)
        }
        if web,let site = grant.policy.website,studioPeers.contains(where:{ $0.id == id }) {
            mesh?.publishWeb(name:site.name,port:site.port,to:id)
        }
    }
    func rememberFolder(_ url:URL?,for id:String) {
        do {
            var policy = access.policy(id)
            policy.folder = try url.map { try DirectoryGrant($0) }
            editPolicy(policy,for:id)
        } catch { tell(error.localizedDescription,warning:true) }
    }
    func rememberSite(_ site:RememberedPreview?,for id:String) {
        var policy = access.policy(id)
        policy.website = site
        editPolicy(policy,for:id)
    }

    func accessOnline(_ id:String) {
        guard trusted[id] != nil else { return }
        if paired.first(where:{ $0.id == id })?.accessCapable == true {
            // The first summary is a barrier on this ordered, authenticated
            // connection. Flush any offline surrender *before* sending it.
            if let revision = access.relinquishing[id] { mesh?.sendAccess(.relinquish(revision),to:id) }
            sendSummary(id,force:true)
        } else { finishAccessHandshake(id) }
    }
    private func finishAccessHandshake(_ id:String) {
        guard accessReady.insert(id).inserted else { return }
        applyAccess();restoreResources(id)
        if access.permits(.receive,from:id) {
            for file in fileOffers where file.peerID == id && !file.test { mesh?.accept(file.id,directory:receiveDirectory) }
        }
        if state == .sharing { mesh?.advertiseInternet(true,to:internetPeers.intersection(accessReady)) }
    }
    func accessOffline(_ id:String) {
        remoteAccess[id] = nil;lastSentAccess[id] = nil;lastRemoteRequest[id] = nil
        if accessReady.remove(id) != nil { applyAccess() }
        if state == .sharing { mesh?.advertiseInternet(true,to:internetPeers.intersection(accessReady)) }
    }
    /// These requests travel only over an authenticated, paired connection.
    /// The remote Mac rechecks the exact revision before revoking.
    func giveUpAccess(_ ids:[String]) {
        for id in ids where access.received[id] != nil {
            access.giveUp(id)
            wall.cancelGranted(id);roamer.cancelGranted(id)
            remoteAccess[id] = nil
            clearDeskSession(id)
            mesh?.stopUsingAccess(from:id)
            if access.gateway == id { access.gateway = nil }
            if state.hostID == id { endNetwork() }
            if let rev = access.relinquishing[id] { mesh?.sendAccess(.relinquish(rev),to:id) }
        }
        saveAccess()
        tell("已提交放弃请求，离线设备会在重连后处理")
    }
    func refreshAccess() {
        guard nextAccessRefresh <= Date() else { return }
        nextAccessRefresh = Date().addingTimeInterval(4)
        for id in access.grants.keys where access.policy(id).allows(.view) || access.policy(id).allows(.roaming) {
            sendSummary(id)
        }
    }
    private func sendSummary(_ id:String,force:Bool = false) {
        guard paired.contains(where:{ $0.id == id && $0.accessCapable }) else { return }
        let summary = accessSummary(for:id)
        guard force || lastSentAccess[id] != summary else { return }
        lastSentAccess[id] = summary
        mesh?.sendAccess(.summary(summary),to:id)
    }
    func suspendDesktop(_ id:String) {
        let policy = access.policy(id)
        guard policy.allows(.view) || policy.allows(.roaming) else { return }
        access.suspendedDesktop.insert(id);saveAccess();sendSummary(id)
    }
    func resumeDesktop(_ id:String) {
        guard mayGrant else { return }
        access.suspendedDesktop.remove(id);saveAccess();sendSummary(id)
    }
    func accessSummary(for id:String) -> AccessSummary {
        let grant = access.grants[id]
        guard !access.restricted,let policy = grant?.policy,policy.allows(.view) || policy.allows(.roaming) else {
            return AccessSummary(grant:grant,paused:access.restricted)
        }
        let surfaces = LocalSurface.detect().filter { $0.descriptor.valid }
        let issue = access.suspendedDesktop.contains(id) ? "紧急停止后已暂停桌面权限，请在该 Mac 的授权中心恢复":desktopIssue
        let display = surfaces.first { screen in
            if let fixed = policy.fixedDisplay { return screen.stableID == fixed }
            return screen.id == CGMainDisplayID()
        }
        var screen:WallShare?,input:[RoamDisplay] = []
        var message:String?,inputIssue:String?
        if policy.allows(.view) {
            if let issue { message = issue }
            else if let display {
                if CGPreflightScreenCaptureAccess() {
                    let control = policy.allows(.control) && QuartzInput.allowed(false)
                    screen = WallShare(display:display.descriptor,canControl:control)
                    if policy.allows(.control) && !control { message = "缺少辅助功能权限，目前仅可查看" }
                } else { message = "请在该 Mac 的系统设置中允许屏幕录制" }
            } else { message = policy.fixedDisplay == nil ? "没有可捕获的主显示器" : "指定的显示器已断开，请重新连接或修改授权" }
        }
        if policy.allows(.roaming) {
            if let issue { inputIssue = issue }
            else if surfaces.isEmpty || surfaces.count > 12 { inputIssue = "没有可用的桌面或显示器数量超限" }
            else if !QuartzInput.allowed(false) { inputIssue = "请在该 Mac 上允许辅助功能" }
            else { input = surfaces.map(\.descriptor) }
        }
        return AccessSummary(grant:grant,paused:false,screen:screen,displays:input,unavailable:message,inputIssue:inputIssue)
    }

    func handleAccess(_ message:GrantMessage,from id:String) {
        guard !paused,trusted[id] != nil,paired.contains(where:{ $0.id == id && $0.accessCapable }) else { return }
        switch message {
        case .summary(let summary):
            finishAccessHandshake(id)
            if access.received[id] != summary.revision {
                access.observe(summary.revision,from:id);saveAccess()
            }
            guard access.relinquishing[id] == nil else { return }
            remoteAccess[id] = summary
            wall.updateGrant(id,summary:summary)
            roamer.updateGrant(id,summary:summary)
        case .request(let use,let revision,let token):
            let right:DeviceRight = use == .screen ? .view:.roaming
            guard accessReady.contains(id),access.permits(right,from:id,revision:revision) else {
                mesh?.sendAccess(.refused(use,token,"授权已变更或已暂停"),to:id);sendSummary(id,force:true);return
            }
            if let prior = lastRemoteRequest[id],prior.timeIntervalSinceNow > -0.4 {
                mesh?.sendAccess(.refused(use,token,"上次请求刚刚发出，请稍后重试"),to:id);return
            }
            lastRemoteRequest[id] = Date()
            let info = accessSummary(for:id)
            let problem:String?
            switch use {
            case .screen:
                if let share = info.screen { problem = wall.serve(id,share:share,token:token) }
                else { problem = info.unavailable ?? "没有可用的显示器" }
            case .roaming:
                if info.displays.isEmpty { problem = info.inputIssue ?? "无法接收键鼠" }
                else { problem = roamer.serve(id,token:token) }
            }
            if let problem {
                mesh?.sendAccess(.refused(use,token,TextSafety.label(problem,limit:128)),to:id)
                sendSummary(id)
            } else { record("按已保存的授权接入 \(displayName(id)) · " + (use == .screen ? "任务大屏":"键鼠漫游")) }
        case .refused(let use,let token,let reason):
            let text = displayName(id)+" · "+TextSafety.label(reason,limit:128)
            if use == .screen { wall.refused(id,token:token,message:text) }
            else { roamer.refused(id,token:token,message:text) }
        case .cancel(let use,let token):
            if use == .screen { wall.cancelServing(id,token:token) }
            else { roamer.cancelServing(id,token:token) }
        case .relinquish(let revision):
            guard access.grants[id]?.revision == revision else { sendSummary(id,force:true);return }
            revokeDevice(id)
        }
    }

    var desktopIssue:String? {
        guard !locked,!consoleInactive,!displayAsleep,
              let values = CGSessionCopyCurrentDictionary() as? [String:Any],
              values[kCGSessionOnConsoleKey as String] as? Bool == true,
              (values[kCGSessionLoginDoneKey as String] ?? values["kCGSSessionLoginDoneKey"]) as? Bool == true,
              values["CGSSessionScreenIsLocked"] as? Bool != true else {
            return "桌面已锁定、休眠或用户未登录"
        }
        return nil
    }
    func watchConsole() {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let events:[(NotificationCenter,Notification.Name,Bool)] = [
            (distributed,.init("com.apple.screenIsLocked"),true),
            (distributed,.init("com.apple.screenIsUnlocked"),false),
            (workspace,NSWorkspace.sessionDidResignActiveNotification,true),
            (workspace,NSWorkspace.sessionDidBecomeActiveNotification,false),
            (workspace,NSWorkspace.screensDidSleepNotification,true),
            (workspace,NSWorkspace.screensDidWakeNotification,false)
        ]
        for (center,name,value) in events {
            let token = center.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch name {
                    case NSWorkspace.sessionDidResignActiveNotification,NSWorkspace.sessionDidBecomeActiveNotification:self.consoleInactive = value
                    case NSWorkspace.screensDidSleepNotification,NSWorkspace.screensDidWakeNotification:self.displayAsleep = value
                    default:self.locked = value
                    }
                    self.nextAccessRefresh = .distantPast
                    if value { self.wall.stopAll(); self.roamer.stop() }
                }
            }
            accessObservers.append((center,token))
        }
    }
}
