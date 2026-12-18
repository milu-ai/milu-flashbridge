// Compiled with the production controllers, without the app entry point.
// The simulated console stays locked; no real input, display, login-item or
// network helper authorization is requested.
import AppKit
import BridgeCore

@main @MainActor struct AccessAppChecks {
    static var count = 0
    static func check(_ condition:Bool,_ label:String) throws {
        if !condition { throw BridgeError("失败 · "+label) }
        count += 1;print("✓ "+label)
    }
    static func wait(_ label:String, _ condition:()->Bool) async throws {
        let deadline = Date().addingTimeInterval(15)
        while !condition() && deadline > Date() { try await Task.sleep(nanoseconds:20_000_000) }
        try check(condition(),label)
    }
    static func main() async {
        _ = NSApplication.shared
        do { try await exercise();print("\(count) 项应用授权检查通过") }
        catch { print(error.localizedDescription);exit(1) }
    }
    static func exercise() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:directory) }
        let names = (0...2).map { _ in "ai.milu.access-check."+UUID().uuidString }
        let defaults = names.map { UserDefaults(suiteName:$0)! }
        defer { for i in names.indices { defaults[i].removePersistentDomain(forName:names[i]) } }
        let keys = try (0...2).map { _ in try Identity() }
        let ids = keys.map(\.deviceID)
        let apps = defaults.map { AppState(defaults:$0) }
        let master = apps[0],host = apps[1],third = apps[2]
        let a = ids[0],b = ids[1],c = ids[2]
        for i in apps.indices {
            let app = apps[i]
            app.localID = ids[i];app.locked = true;app.awake = false
            app.trusted = [:];app.restoreDesk();app.restoreAccess()
            app.receiveDirectory = directory.appendingPathComponent("inbox-\(i)")
            app.mesh = MeshNode(identity:keys[i],name:"同名 Mac",model:"测试",trusted:[]) { [weak app] value in
                DispatchQueue.main.async { app?.handle(value) }
            }
            app.wall.attach(to:app);app.roamer.attach(to:app)
            app.applyAccess()
        }
        defer { apps.forEach { $0.shutdown() } }
        for index in [0,2] {
            let other = apps[index],id = ids[index]
            try host.mesh!.previewConnection(to:other.mesh!)
            try await wait("双向核对设备 \(index)") {
                host.pending.contains { $0.id == id } && other.pending.contains { $0.id == b }
            }
            let code = host.pending.first { $0.id == id }!.verificationCode
            if index == 0 { host.pendingWorkstation[id] = code }
            host.mesh?.confirm(id:id,code:code)
            other.mesh?.confirm(id:b,code:code)
            try await wait("双向完成配对 \(index)") {
                host.paired.contains { $0.id == id } && other.paired.contains { $0.id == b }
            }
        }
        try await wait("在配对时一次设为长期主控") {
            host.access.policy(a).rights == DeviceRight.workstation && master.remoteAccess[b]?.rights == DeviceRight.workstation
        }
        try check(host.access.policy(c).count == 0 && third.access.received[b] == nil,"同名的第三台 Mac 只有配对关系")
        try check(master.remoteAccess[b]?.unavailable != nil && master.wall.available.isEmpty && master.roamer.ready.isEmpty,"锁屏时主控获知不可用原因")
        try check(master.desk.permitted[b]?.backup == true && master.desk.permitted[b]?.compute == true,"锁屏不影响备份和算力权限")
        try check(master.parallelWorkers(.pdf).contains(b) && !third.parallelWorkers(.trial).contains(b),
                  "工作机没有接入屏幕时也能分担任务，同名未授权设备被排除")
        host.setRight(.compute,enabled:true,for:c)
        try await wait("仅开算力立即生效，无需重连") { third.parallelWorkers(.trial).contains(b) }
        try check(host.access.policy(c).rights == [.compute] && third.wall.available.isEmpty && third.desk.permitted[b]?.monitor != true,
                  "仅开算力不开放屏幕、键鼠、监测或语言模型")
        host.revokeDevice(c)
        try await wait("撤销单台算力并保留其他设备的接入") { !third.parallelWorkers(.trial).contains(b) && master.parallelWorkers(.trial).contains(b) }
        master.desk.draft.excluded.insert(b)
        try check(master.parallelWorkers(.trial) == [a],"手动排除的机器不参与任务")
        master.desk.draft.excluded.removeAll()
        master.setRight(.textDelivery,enabled:true,for:b)
        try check(!master.access.permits(.mediaDelivery,from:b) && master.access.permits(.textDelivery,from:b),"远端长文和媒体分发偏好互不代替")
        master.setRight(.mediaDelivery,enabled:true,for:b)
        let savedMaster = AppState(defaults:defaults[0])
        savedMaster.localID = a;savedMaster.trusted = master.trusted;savedMaster.restoreAccess()
        try check(savedMaster.access.permits(.textDelivery,from:b) && savedMaster.access.permits(.mediaDelivery,from:b),"重开后免确认选择只属于原设备")
        master.revokeDevice(b)
        try check(!master.access.permits(.mediaDelivery,from:b) && !master.access.permits(.textDelivery,from:b),"撤销发送许可同步清除免确认选择")
        master.submitParallel(trial:true)
        try await wait("一键试跑自动进入任务大屏，无需抓屏和键鼠权限") {
            master.section == .wall && master.wall.progressTab && !master.wall.active && master.desk.parallel?.completed ?? 0 > 0
        }
        try await wait("主控试跑实际处理样图并汇总记录") { master.desk.parallel?.phase == .finished }
        guard let trial = master.desk.parallel else { throw BridgeError("试跑没有结果") }
        try check(trial.participating == 2 && trial.output == nil && master.desk.jobs.isEmpty && !master.sending,
                  "试跑实际使用两台节点且没有挤占工坊历史")
        master.submitParallel(trial:true,compare:trial)
        try await wait("同组样图可直接与本机对比") {
            master.desk.parallel?.id != trial.id && master.desk.parallel?.phase == .finished
        }
        try check(master.desk.parallel?.workers.map(\.id) == [a] && master.desk.draft.comparison?.id == trial.id &&
                  master.desk.parallel?.total == trial.total,"对照试跑只用本机、工作量相同")
        master.section = .overview
        master.wall.progressTab = false
        let revision = host.access.grants[a]!.revision
        host.handleAccess(.request(.screen,revision,UUID()),from:c)
        host.handleAccess(.request(.roaming,revision,UUID()),from:c)
        try check(!host.wall.active && !host.roamer.running,"其他设备即便持有授权版本也无法申请控制")
        let file = directory.appendingPathComponent("可信文件.txt")
        try Data("内容".utf8).write(to:file)
        master.mesh?.sendFile(file,to:b)
        try await wait("无人值守端自动接收已授权设备的文件") {
            host.transfers.contains { $0.peerID == a && $0.status == .complete }
        }
        third.mesh?.sendFile(file,to:b)
        try await wait("未授权设备的同名文件仍然需要确认") { host.fileOffers.contains { $0.peerID == c } }
        host.setRight(.receive,enabled:true,for:c)
        try await wait("点击始终接收会处理已排队的文件") { host.transfers.contains { $0.peerID == c && $0.status == .complete } }
        let share = directory.appendingPathComponent("工程",isDirectory:true)
        try FileManager.default.createDirectory(at:share,withIntermediateDirectories:false)
        host.rememberFolder(share,for:a)
        host.rememberSite(.init(name:"测试项目",port:5173),for:a)
        try await wait("只向指定主控提供所选目录和开发端口") {
            master.sharedWithMe[b] != nil && master.desk.web.first?.sourcePort == 5173 && third.sharedWithMe.isEmpty && third.desk.web.isEmpty
        }
        host.restrictAccess(true)
        try await wait("暂停立即撤回目录、服务和协作能力") {
            master.sharedWithMe.isEmpty && master.desk.web.isEmpty && master.desk.permitted[b]?.enabled == false && master.remoteAccess[b]?.paused == true
        }
        host.restrictAccess(false)
        try await wait("恢复原有授权时不需要重配对") {
            master.sharedWithMe[b] != nil && master.desk.web.count == 1 && master.desk.permitted[b]?.ai == true
        }
        let saved = AppState(defaults:defaults[1])
        saved.localID = b;saved.locked = true;saved.restoreDesk();saved.restoreAccess()
        try check(saved.access == host.access && saved.trusted.count == 2,"从本机设置重建应用仍按指纹保留授权")
        let plan = BackupPlan(folder:share,device:a)
        host.desk.plans = [plan]
        host.revokeDevice(a)
        try await wait("撤销单台立即清理在用权限，不影响其他设备") {
            master.sharedWithMe.isEmpty && master.desk.web.isEmpty && master.access.received[b] == nil &&
            master.desk.permitted[b]?.enabled == false && host.access.permits(.receive,from:c)
        }
        try check(host.desk.plans.first?.id == plan.id && host.trusted[a] != nil,"撤销保留配对和备份方案")
        host.enableWorkstation(a)
        host.rememberFolder(share,for:a)
        host.rememberSite(.init(name:"恢复验证",port:5173),for:a)
        try await wait("新授权覆盖旧版本") { master.access.received[b] == host.access.grants[a]!.revision }
        let newest = host.access.grants[a]!.revision
        master.mesh?.sendAccess(.relinquish(revision),to:b)
        master.mesh?.sendText("顺序屏障",to:b)
        try await wait("丢弃旧放弃请求，不会撤销新授权") {
            host.messages.last?.text == "顺序屏障" && host.access.grants[a]?.revision == newest
        }
        master.mesh?.stop()
        try await wait("拔线只清除临时会话") { master.paired.isEmpty && host.paired.count == 1 && master.sharedWithMe.isEmpty && master.desk.web.isEmpty }
        try host.mesh!.previewConnection(to:master.mesh!)
        try await wait("重连后自动恢复指定只读目录、端口与备份，免确认") {
            master.sharedWithMe[b] != nil && master.desk.web.count == 1 && master.desk.permitted[b]?.backup == true
        }
        master.mesh?.stop()
        try await wait("主控离线后允许提出放弃请求") { master.paired.isEmpty && host.paired.count == 1 }
        master.giveUpAccess([b])
        try check(master.access.relinquishing[b] == newest,"离线放弃记录带上次授权版本")
        master.events.removeAll()
        try host.mesh!.previewConnection(to:master.mesh!)
        try await wait("重新连接后对方撤销并同步，离线请求完成") {
            master.paired.count == 1 && host.access.grants[a] == nil && master.access.relinquishing[b] == nil &&
            master.access.received[b] == nil && master.desk.web.isEmpty && master.sharedWithMe.isEmpty
        }
        try check(!master.events.contains { $0.message.contains("共享了一个文件夹") },"离线撤销优先于重新发布目录")
        host.enableWorkstation(a);host.setRight(.internet,enabled:true,for:c)
        try await wait("多台设备各自获得授权") { master.access.received[b] != nil && third.remoteAccess[b]?.rights.contains(.internet) == true }
        host.revokeEveryDevice()
        try await wait("撤销全部保留配对，所有主控收到撤销通知") {
            host.access.grants.isEmpty && master.access.received[b] == nil && third.access.received[b] == nil && host.paired.count == 2
        }
        saved.restoreAccess()
        try check(saved.access.grants.isEmpty && !saved.access.reuseHelper,"撤销全部后重启不会恢复之前的配置")
    }
}
