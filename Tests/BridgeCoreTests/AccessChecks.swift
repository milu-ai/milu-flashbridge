#if DEBUG
@testable import BridgeCore
import Foundation

func accessChecks(_ temp:URL) throws {
    let local = try Identity().deviceID, master = try Identity().deviceID, third = try Identity().deviceID
    let paired:Set<String> = [master,third]
    let legacy:[String:PeerAccess] = {
        var old = PeerAccess();old.monitor = true;old.backup = true
        return [master:old,"removed":old]
    }()
    func read(_ data:Data?,owner:String? = nil,trust:Set<String>? = nil) -> AccessBook {
        AccessBook.load(data:data,owner:owner ?? local,trusted:trust ?? paired,legacy:legacy,acceptFiles:true)
    }
    let encoder = JSONEncoder()
    var book = read(nil)
    try check(book.policy(master).rights == [.monitor,.backup,.receive],"仅迁移曾授予的旧权限和已配对设备的自动收件")
    try check(book.grants["removed"] == nil && book.policy(third).rights == [.receive],"不恢复旧设备、不向其他设备复制授权")
    try check(read(Data("broken".utf8)).grants.isEmpty,"授权记录损坏时拒绝按旧偏好重建")
    try check(read(try encoder.encode(book),owner:"new").grants.isEmpty,"更换本机签名身份后不继承权限")
    let newcomer = try Identity().deviceID
    try check(read(try encoder.encode(book),trust:[newcomer,third]).grants.keys.sorted() == [third],"新设备不继承全局自动收件，过滤已取消配对的设备")
    var policy = DeviceAccess()
    policy.set(.control,true);policy.fixedDisplay = "monitor-id"
    try check(policy.allows(.view) && policy.allows(.control),"大屏控制依赖查看权")
    policy.set(.view,false)
    try check(!policy.allows(.control) && !policy.enabled && policy.fixedDisplay == nil,"关闭监看同时收回控制并解除屏幕绑定")
    policy.rights = DeviceRight.workstation
    try check(policy.count == 9 && !policy.allows(.internet) && !policy.allows(.mediaDelivery) && policy.folder == nil && policy.website == nil,
              "主控预设不开放网络、目录、端口或素材免确认")
    let folder = temp.appendingPathComponent("授权范围",isDirectory:true)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    try expectFailure("不能长期共享整个根目录") { _ = try DirectoryGrant(URL(fileURLWithPath:"/")) }
    try expectFailure("不能长期共享整个用户目录") { _ = try DirectoryGrant(FileManager.default.homeDirectoryForCurrentUser) }
    let grant = try DirectoryGrant(folder)
    policy.folder = grant
    policy.website = .init(name:"本地页面",port:22)
    book.save(policy,for:master)
    try check(book.policy(master).website == nil,"不保存系统保留端口")
    policy.website = .init(name:"本地页面",port:5173)
    policy.set(.internet,true);policy.fixedDisplay = "固定的屏幕"
    book.save(policy,for:master)
    book.autoHost = true
    let rev = book.grants[master]!.revision
    book.save(policy,for:master)
    try check(book.grants[master]?.revision == rev,"无变化的设置不会刷新授权版本")
    try check(read(try encoder.encode(book)) == book,"重启后保留按指纹绑定的能力、固定屏幕、目录和端口")
    try check(!book.permits(.control,from:third,revision:rev) && !book.permits(.view,from:master,revision:UUID()),"拒绝跨设备和过期授权版本")
    let display = RoamDisplay(id:1,width:1440,height:900,main:true)
    let share = WallShare(display:display,canControl:true)
    let summary = AccessSummary(grant:book.grants[master],paused:false,screen:share,displays:[display])
    let wire = String(decoding:try encoder.encode(GrantMessage.summary(summary)),as:UTF8.self)
    try check(summary.valid && !wire.contains("授权范围") && !wire.contains("固定的屏幕") && !wire.contains(third),"授权摘要不发送目录、固定屏幕标识或其他设备指纹")
    try check(!AccessSummary(grant:book.grants[third],paused:false,screen:share).valid,"无监看权的摘要不可附带屏幕")
    try check(!AccessSummary(grant:book.grants[master],paused:true,screen:share).valid,"暂停期间不发布桌面元数据")
    try check(!AccessSummary(grant:book.grants[master],paused:false,displays:[display,display]).valid,"拒绝重复显示器")
    book.suspendedDesktop.insert(master)
    try check(!book.permits(.control,from:master) && !book.permits(.roaming,from:master) && book.permits(.backup,from:master),"紧急停止暂停桌面能力且保留备份")
    book.suspendedDesktop.remove(master)
    book.restricted = true
    try check(book.collaboration.isEmpty && !book.permits(.internet,from:master) && !book.permits(.receive,from:third),"暂停所有授权同时阻止联网、协作和自动收件")
    book = read(try encoder.encode(book))
    try check(book.restricted,"暂停状态跨启动保持")
    book.restricted = false
    try check(book.permits(.control,from:master,revision:rev) && book.collaboration[master]?.ai == true,"恢复后原有授权继续有效")
    let original = try ReadOnlyFolder(url:grant.url,grant:grant)
    try check(original.name == "授权范围","重连时校验已批准目录")
    try FileManager.default.moveItem(at:folder,to:temp.appendingPathComponent("移走的原文件夹"))
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    try expectFailure("同路径替换目录不可继承只读权") { _ = try ReadOnlyFolder(url:grant.url,grant:grant) }
    policy.set(.ai,false)
    book.save(policy,for:master)
    try check(!book.revoke(master,revision:rev) && book.permits(.view,from:master),"延迟到达的撤销请求不能收回新版授权")
    book.observe(rev,from:third);book.giveUp(third)
    book = read(try encoder.encode(book))
    try check(book.relinquishing[third] == rev,"离线放弃请求在重启后保留")
    book.observe(UUID(),from:third)
    try check(book.relinquishing[third] == nil,"对方授权版本更新后丢弃旧放弃请求")
    try check(book.revoke(master,revision:book.grants[master]?.revision) && !book.autoHost && book.grants[third] != nil,"撤销最后一个网络用户不影响其他设备")
    book.gateway = third;book.reuseHelper = true
    book.revokeAll()
    let next = read(try encoder.encode(book))
    try check(next.grants.isEmpty && next.gateway == nil && !next.reuseHelper && next.received[third] != nil,"一键清空本机授权和重连配置，保留反向授权")
    book.forget(third)
    try check(book.received.isEmpty && book.relinquishing.isEmpty,"取消配对清除两个方向的授权记录")
}

func standbyChecks() throws {
    let (app,helper) = try makePair(),system = MockNetwork()
    let done = DispatchSemaphore(value:0)
    DispatchQueue.global().async {
        defer { done.signal() }
        try? RouteWorker.serve(socket:helper,system:system)
    }
    let lease = InternetLease(network:44,slot:2,dns:["1.1.1.1"])
    let host = RoutePlan(bridge:"bridge9",upstream:"en5",lease:lease)
    let client = RoutePlan(bridge:"bridge9",upstream:nil,lease:lease)
    @discardableResult func request(_ message:RouteMessage) throws -> RouteMessage {
        try LocalControl.send(message,app)
        let response = try LocalControl.read(app)
        if let error = response.error,response.restored != true { throw BridgeError(error) }
        return response
    }
    try request(.init(action:.heartbeat))
    try check(system.operations.isEmpty,"助手预授权待命时不改网络配置")
    for plan in [host,client,host,client] {
        try request(.init(action:.configure,plan:plan))
        if plan.isHost { try request(.init(action:.authorize,slots:[2,3])) }
        try request(.init(action:.verify))
        try check(!system.empty,"复用本机网络助手配置"+(plan.isHost ? "主机":"接收端"))
        try request(.init(action:.standby));try request(.init(action:.heartbeat))
        try check(system.empty,"断开并待命后地址、路由、DNS、PF 和转发均恢复")
    }
    try request(.init(action:.configure,plan:host))
    try request(.init(action:.authorize,slots:[4]))
    system.machine.bridge?.active = false
    let lost = try request(.init(action:.verify))
    try check(lost.restored == true && lost.error != nil && system.empty,"模拟拔线触发回滚并返回待命")
    system.machine.bridge?.active = true
    try request(.init(action:.configure,plan:client))
    try request(.init(action:.verify));try request(.init(action:.stop))
    try check(done.wait(timeout:.now()+3) == .success && system.empty,"重新接入后彻底退出助手")
}
#endif

#if DEBUG
func testGrantTransport() throws {
    let keys = try (0...2).map { _ in try Identity() },ids = keys.map(\.deviceID)
    let monitors = keys.map { _ in Monitor() }
    let nodes = keys.enumerated().map { i,key in
        MeshNode(identity:key,name:"同名 Mac",model:"Test",trusted:[],onEvent:monitors[i].on)
    }
    defer { nodes.forEach { $0.shutdown() } }
    let host = nodes[0],viewer = nodes[1],other = nodes[2]
    let mh = monitors[0],mv = monitors[1],mo = monitors[2]
    for i in nodes.indices {
        nodes[i].startLocalCheck()
        try monitors[i].wait("权限验证节点 \(i) 开始监听") { $0.address != nil }
    }
    let display = RoamDisplay(id:42,width:1600,height:900,main:true)
    let share = WallShare(display:display,canControl:false)
    var access = DeviceAccess();access.rights = DeviceRight.workstation
    let grant = SavedAccess(access)
    let summary = AccessSummary(grant:grant,paused:false,screen:share,displays:[display])
    for n in [1,2] {
        nodes[n].connect(address:mh.state.address!)
        try mh.wait("发现同名设备并协商长期授权协议") { $0.peers[ids[n]]?.accessCapable == true }
        let code = mh.state.peers[ids[n]]!.verificationCode
        host.sendAccess(.summary(summary),to:ids[n])
        host.confirm(id:ids[n],code:code)
        try monitors[n].wait("单侧确认后等待另一端") { $0.peers[ids[0]]?.confirmedThere == true }
        nodes[n].confirm(id:ids[0],code:code)
        try mh.wait("配对同名设备 \(n)") { $0.peers[ids[n]]?.ready == true }
        try check(monitors[n].state.work.access.isEmpty,"配对完成前不传输权限摘要")
    }
    host.advertiseInternet(true,to:[ids[1]])
    try mv.wait("网关仅对获准设备可见") { $0.peers[ids[0]]?.sharingInternet == true }
    other.requestInternet(ids[0])
    try mo.wait("未获授权设备主动请求联网被拒绝") { !$0.warnings.isEmpty }
    try check(mo.state.peers[ids[0]]?.sharingInternet == false && mh.state.requests.isEmpty,"未获授权请求不会进入地址分配")
    host.sendAccess(.summary(summary),to:ids[1])
    try mv.wait("主控收到授权和可用桌面信息") {
        if case .summary(let value) = $0.work.access[ids[0]] { return value == summary };return false
    }
    try check(mo.state.work.access.isEmpty,"同名第三方未收到任何屏幕信息")
    let token = UUID()
    viewer.sendAccess(.request(.screen,grant.revision,token),to:ids[0])
    try mh.wait("按需监看请求带有版本和随机请求号") {
        if case .request(.screen,let rev,let id) = $0.work.access[ids[1]] { return rev == grant.revision && id == token };return false
    }
    host.shareDisplay(share,with:ids[1],request:token)
    try mv.wait("按需接入获得一次性屏幕邀请") { $0.work.wall.offers[ids[0]] == share }
    viewer.viewDisplay(ids[0],request:UUID())
    try mv.wait("过期的屏幕请求号被拒") { $0.work.wall.failures.contains(ids[0]) }
    viewer.viewDisplay(ids[0],request:token)
    try mv.wait("正确请求号建立加密监看会话") { $0.work.wall.links[ids[0]]?.live == true }
    viewer.sendAccess(.cancel(.screen,token),to:ids[0])
    try mh.wait("取消只标识原屏幕请求") {
        if case .cancel(.screen,let id) = $0.work.access[ids[1]] { return id == token };return false
    }
    host.stopSharingDisplay()
    try mv.wait("中断后丢弃屏幕临时邀请") { $0.work.wall.offers.isEmpty && $0.work.wall.links.isEmpty }
    let key = UUID()
    host.allowInput(from:ids[1],displays:[display],request:key)
    try mv.wait("按需接入获得漫游邀请") { $0.work.input.screens[ids[0]] != nil }
    viewer.connectInput(to:ids[0],request:UUID())
    try mv.wait("旧漫游请求无法使用新邀请") { $0.work.input.denied.contains(ids[0]) }
    viewer.connectInput(to:ids[0],request:key)
    try mv.wait("新漫游请求建立独立加密连接") { $0.work.input.links[ids[0]]?.live == true }
    host.stopInput()
    try mv.wait("停止后销毁漫游临时邀请") { $0.work.input.links.isEmpty && $0.work.input.screens.isEmpty }
    viewer.sendAccess(.relinquish(grant.revision),to:ids[0])
    try mh.wait("主控可放弃与其指纹绑定的权限") {
        if case .relinquish(let rev) = $0.work.access[ids[1]] { return rev == grant.revision };return false
    }
    host.advertiseInternet(true,to:[ids[2]])
    try mv.wait("网络授权收回时撤回网关广播") { $0.peers[ids[0]]?.sharingInternet == false }
    try mo.wait("新授权设备可看到已运行的网关") { $0.peers[ids[0]]?.sharingInternet == true }
}
#endif
