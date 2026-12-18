#if DEBUG
@testable import BridgeCore
import Foundation
import CoreGraphics

struct WallTestState {
    var offers = [String:WallShare]()
    var links = [String:WallLink]()
    var images = [String:CGSize]()
    var received = [String:Int]()
    var commands = [WallCommand]()
    var failures = Set<String>()
    mutating func handle(_ event:WallEvent) {
        switch event {
        case .offer(let peer,let share,_): offers[peer] = share
        case .connected(let link): links[link.peer] = link
        case .error(let id,_): failures.insert(id)
        case .closed(let peer,let key):
            if links[peer]?.id == key { links[peer] = nil; images[peer] = nil }
        case .command(_,_,let command): commands.append(command)
        case .picture(let peer,let id):
            guard links[peer]?.id == id,let image = links[peer]?.takeImage() else { return }
            received[peer,default:0] += 1
            images[peer] = CGSize(width:image.width,height:image.height)
        }
    }
}

private func sampleWall(_ width:Int,_ height:Int) throws -> Data {
    guard let bitmap = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                                 space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else {
        throw BridgeError("无法创建大屏合成图")
    }
    bitmap.setFillColor(red:0.1,green:0.42,blue:0.9,alpha:1)
    bitmap.fill(CGRect(x:0,y:0,width:width,height:height))
    bitmap.setFillColor(red:0.8,green:0.8,blue:0.2,alpha:1)
    bitmap.fill(CGRect(x:0,y:0,width:32,height:height))
    guard let image = bitmap.makeImage(),let bytes = WallCodec.encode(image,focused:true) else { throw BridgeError("编码失败") }
    return bytes
}
func testWall() throws {
    let screen = RoamDisplay(id:4,width:1920,height:1080,main:true)
    let jpeg = try sampleWall(640,360)
    try check(WallCodec.decode(jpeg,display:screen)?.width == 640,"监看大屏可解码合成桌面")
    try check(WallCodec.decode(Data([0,1,2,3]),display:screen) == nil,"只接收 JPEG 画面")
    try check(WallCodec.decode(Data(repeating:0,count:WallCodec.limit+1),display:screen) == nil,"限制画面字节数")
    try check(WallCodec.decode(jpeg,display:.init(id:5,width:800,height:800,main:false)) == nil,"拒绝比例不符的画面")
    try check(WallCodec.size(CGSize(width:3840,height:2160),maxEdge:1920) == CGSize(width:1920,height:1080),"大屏缩放保留比例")
    try check(WallCodec.size(CGSize(width:1080,height:1920),maxEdge:960) == CGSize(width:540,height:960),"兼容竖屏")
    let frame = CGRect(x:40,y:80,width:801,height:501)
    let display = CGRect(x:-1600,y:-120,width:1601,height:1001)
    try check(WallPoint(point:.init(x:440,y:330),image:frame)?.position(in:display) == CGPoint(x:-800,y:380),"点击位置映射到负坐标显示器")
    try check(WallPoint(point:.zero,image:frame) == nil,"忽略画面外点击")
    try check(WallPoint(point:.zero,image:frame,dragging:true) == WallPoint(x:0,y:0),"拖到画面外时钳制坐标并可松开")
    let token = UUID()
    let point = WallCommand.pointer(token,.init(x:0.3,y:0.7))
    let input = WallCommand.input(token,.key(7,true,false,0))
    try check(!WallCommand.pointer(token,.init(x:-1,y:0)).valid(fromViewer:true,control:true),"拒绝越界坐标")
    try check(!WallCommand.input(token,.move(2,3,0)).valid(fromViewer:true,control:true),"禁止借大屏发送漫游相对位移")
    try check(!point.valid(fromViewer:false,control:true) && !input.valid(fromViewer:false,control:true),"共享端不能控制查看端")
    try check(!point.valid(fromViewer:true,control:false) && !input.valid(fromViewer:true,control:false),"只读监看不得发送键鼠")
    var lease = WallLease()
    try check(!lease.begin(token,focused:false,authorized:true) && !lease.begin(token,focused:true,authorized:false),"未聚焦或未授权不能控制")
    try check(lease.begin(token,focused:true,authorized:true) && lease.accepts(input) && lease.accepts(point),"聚焦且授权才允许操作")
    try check(!lease.begin(UUID(),focused:true,authorized:true) && !lease.finish(UUID()),"拒绝冲突和过期的屏幕会话")
    try check(lease.finish(token) && !lease.accepts(point) && !lease.accepts(input),"退出控制后丢弃排队的旧键鼠事件")
}

func exerciseWall(_ nodes:[MeshNode],_ monitors:[Monitor]) throws {
    let ids = nodes.map(\.identity.deviceID)
    let a = nodes[0], b = nodes[1], c = nodes[2], ma = monitors[0], mb = monitors[1], mc = monitors[2]
    let main = WallShare(display:.init(id:1,width:1920,height:1080,main:true),canControl:true)
    let portrait = WallShare(display:.init(id:2,width:1080,height:1920,main:false),canControl:false)
    a.viewDisplay(ids[1])
    try ma.wait("无共享邀请不得读取设备画面") { $0.work.wall.failures.contains(ids[1]) }
    b.shareDisplay(main,with:ids[0]); c.shareDisplay(portrait,with:ids[0])
    try ma.wait("收到多台设备的独立授权") { $0.work.wall.offers == [ids[1]:main,ids[2]:portrait] }
    try check(mc.state.work.wall.offers.isEmpty && mb.state.work.wall.offers.isEmpty,"邀请仅向指定查看端发送")
    a.viewDisplay(ids[1]); a.viewDisplay(ids[2])
    try ma.wait("并行建立两路加密监看连接") { $0.work.wall.links.count == 2 }
    try mb.wait("共享端识别查看者") { $0.work.wall.links[ids[0]]?.viewer == false }
    try mc.wait("竖屏端建立只读连接") { $0.work.wall.links[ids[0]]?.share == portrait }
    guard let bOut = mb.state.work.wall.links[ids[0]],let cOut = mc.state.work.wall.links[ids[0]],
          let toB = ma.state.work.wall.links[ids[1]],let toC = ma.state.work.wall.links[ids[2]] else { throw BridgeError("监看连接丢失") }
    let image = try sampleWall(640,360), rotated = try sampleWall(360,640)
    try check(!toB.picture(image) && !bOut.picture(Data([1,2,3,4])),"拒绝反向视频与非法图像")
    try check(bOut.picture(image) && cOut.picture(rotated),"同时发送横屏和竖屏")
    try ma.wait("并行解密两台 Mac 的画面，正确区分屏幕") {
        $0.work.wall.images == [ids[1]:CGSize(width:640,height:360),ids[2]:CGSize(width:360,height:640)]
    }
    let token = UUID()
    try check(!toC.send(.request(token)) && !toC.send(.pointer(token,.init(x:0,y:0))),"只读与可控设备独立")
    try check(toB.send(.focus(true)) && toB.send(.request(token)),"聚焦并请求本次控制")
    try mb.wait("控制请求仅出现在目标 Mac") { $0.work.wall.commands.last == .request(token) }
    try check(bOut.send(.accepted(token)),"接收端确认控制")
    try ma.wait("查看端确认后才传键鼠") { $0.work.wall.commands.last == .accepted(token) }
    let actions:[WallCommand] = [.pointer(token,.init(x:0.5,y:0.25)),.input(token,.button(0,true,1,0)),.input(token,.button(0,false,1,0)),
                                 .input(token,.wheel(0,3,true,0)),.input(token,.key(13,true,false,0)),.input(token,.key(13,false,false,0)),.finish(token)]
    for action in actions { _ = toB.send(action) }
    try mb.wait("点击、滚动、按键与退出按顺序送达") { $0.work.wall.commands.suffix(actions.count).elementsEqual(actions) }
    try check(mc.state.work.wall.commands.isEmpty,"只读屏幕未收到另一台的输入")
    b.stopSharingDisplay()
    try ma.wait("停止共享后清空目标画面") { $0.work.wall.links[ids[1]] == nil && $0.work.wall.images[ids[1]] == nil }
    try check(!toB.send(.request(UUID())) && toC.live,"收回一台不影响其余设备")
    a.stopViewingDisplay(ids[2])
    try mc.wait("查看端离开时共享端关闭本次连接") { $0.work.wall.links.isEmpty }
    try ma.wait("返回本机并清空所有监看画面与邀请") { $0.work.wall.images.isEmpty && $0.work.wall.offers.isEmpty }
}
/// Run with one viewer and one sender for each mesh slot. A loopback-only
/// cluster has no access to a user's desktop or event taps.
func testManyDisplays() throws {
    let keys = try (0...8).map { _ in try Identity() }
    let ids = keys.map(\.deviceID)
    let monitors = keys.map { _ in Monitor() }
    let nodes = keys.enumerated().map { i,key in
        MeshNode(identity:key,name:"Wall \(i)",model:"Demo",trusted:Set(ids),onEvent:monitors[i].on)
    }
    defer { for node in nodes { node.shutdown() } }
    let viewer = nodes[0],watch = monitors[0]
    let others = Array(1...8)
    for i in nodes.indices {
        nodes[i].startLocalCheck()
        try monitors[i].wait("本机多路监看节点 \(i) 开始监听") { $0.address != nil }
    }
    for i in others { viewer.connect(address:monitors[i].state.address!) }
    try watch.wait("单个查看端与八个独立共享端完成配对",timeout:12) {
        $0.peers.count == 8 && $0.peers.values.allSatisfy { $0.ready && $0.wallCapable }
    }
    for i in others {
        try monitors[i].wait("节点 \(i) 已确认查看端") { $0.peers[ids[0]]?.ready == true }
        let display = RoamDisplay(id:UInt32(i),width:1600,height:900,main:true)
        nodes[i].shareDisplay(.init(display:display,canControl:i==3),with:ids[0])
    }
    try watch.wait("同时收到八个屏幕授权") { $0.work.wall.offers.count == 8 }
    for i in others { viewer.viewDisplay(ids[i]) }
    try watch.wait("同时保持八路加密屏幕连接",timeout:12) { $0.work.wall.links.count == 8 }
    for i in others {
        try monitors[i].wait("节点 \(i) 建立独立画面连接") { $0.work.wall.links[ids[0]] != nil }
    }
    let screen = try sampleWall(800,450)
    let large = try sampleWall(1600,900)
    let key = UUID()
    for tick in 0..<22 {
        for i in others {
            guard monitors[i].state.work.wall.links[ids[0]]?.picture(i == 3 ? large:screen) == true else { throw BridgeError("多路画面连接中断") }
        }
        if tick == 4 {
            _ = watch.state.work.wall.links[ids[3]]?.send(.focus(true))
            _ = watch.state.work.wall.links[ids[3]]?.send(.request(key))
        }
        if tick == 8 {
            _ = monitors[3].state.work.wall.links[ids[0]]?.send(.accepted(key))
        }
        if tick == 16 {
            _ = watch.state.work.wall.links[ids[3]]?.send(.pointer(key,.init(x:0.25,y:0.75)))
        }
        Thread.sleep(forTimeInterval:0.17)
    }
    try watch.wait("八路合成画面持续更新并跨过心跳超时窗口",timeout:8) { state in
        state.work.wall.links.count == 8 && others.allSatisfy { state.work.wall.received[ids[$0],default:0] >= 5 }
    }
    try check(watch.state.work.wall.images[ids[3]] == CGSize(width:1600,height:900),"聚焦的画面独立使用高分辨率")
    try check(monitors[3].state.work.wall.commands.last == .pointer(key,.init(x:0.25,y:0.75)),"多路画面中控制只发送给选中目标")
    try check(others.filter { $0 != 3 }.allSatisfy { monitors[$0].state.work.wall.commands.isEmpty },"其他七个共享端没有收到输入")
    nodes[3].stop()
    try watch.wait("聚焦端中断，其他七路继续连接") {
        $0.work.wall.images[ids[3]] == nil && $0.work.wall.links.count == 7 && $0.work.wall.links.values.allSatisfy { $0.live }
    }
    viewer.stop()
    try watch.wait("主连接结束后所有监看授权与画面释放") {
        $0.work.wall.links.isEmpty && $0.work.wall.offers.isEmpty && $0.work.wall.images.isEmpty
    }
}
#endif
