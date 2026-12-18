#if DEBUG
@testable import BridgeCore
import Foundation
import CoreGraphics

struct InputTestState {
    var screens = [String:[RoamDisplay]]()
    var links = [String:RoamLink]()
    var received = [RoamFrame]()
    var denied = Set<String>()
    mutating func handle(_ event:RoamEvent) {
        switch event {
        case .offered(let id,let displays,_):screens[id] = displays
        case .connected(let link):links[link.peer] = link
        case .closed(let peer,let key):if links[peer]?.id == key { links[peer] = nil }
        case .unavailable(let peer,_):denied.insert(peer)
        case .frame(_,_,let frame):received.append(frame)
        case .revoked:break
        }
    }
}

func testRoamGeometry() throws {
    let rect = CGRect(x:-1920,y:-500,width:1920,height:1080)
    let target = CGRect(x:600,y:-800,width:1512,height:982)
    for side in ScreenSide.allCases {
        let point = side.landing(0.37,in:rect,inset:0)
        let dir = side == .left || side == .top ? -1 : 1
        let dx = side.horizontal ? dir : 0,dy = side.horizontal ? 0:dir
        let delta = CGPoint(x:dx,y:dy)
        try check(side.isOuterEdge(point:point,delta:delta,bounds:rect,others:[],corner:30),"允许从\(side.title)穿屏")
        try check(!side.isOuterEdge(point:point,delta:delta,bounds:rect,others:[rect.offsetBy(dx:Double(dx)*rect.width,dy:Double(dy)*rect.height)],corner:30),"避开\(side.title)本机外接屏")
        try check(!side.isOuterEdge(point:side.landing(0,in:rect,inset:0),delta:delta,bounds:rect,others:[],corner:30),"保留触发角")
        var cursor = RemotePointer(side:side,fraction:side.fraction(point,in:rect),bounds:target)
        try check(abs(side.opposite.fraction(cursor.point,in:target)-0.37) < 0.00001,"不同尺寸按比例落点")
        cursor.press(0,down:true)
        try check(cursor.move(dx:-dx*60,dy:-dy*60) == nil,"拖拽中不跳屏")
        cursor.press(0,down:false)
        try check(abs((cursor.move(dx:-dx,dy:-dy) ?? 0)-0.37) < 0.00001,"反向越界回到来源边")
    }
    guard let mouse = CGEvent(mouseEventSource:nil,mouseType:.mouseMoved,mouseCursorPosition:.zero,mouseButton:.left),
          let key = CGEvent(keyboardEventSource:nil,virtualKey:7,keyDown:true),
          let wheel = CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:2,wheel1:3,wheel2:-2,wheel3:0)
    else { throw BridgeError("无法创建本地测试事件") }
    mouse.flags = [];key.flags = .maskCommand;wheel.flags = []
    mouse.setIntegerValueField(.mouseEventDeltaX,value:10)
    mouse.setIntegerValueField(.mouseEventDeltaY,value:-6)
    try check(RoamInput.convert(.mouseMoved,mouse,speed:1.5) == .move(15,-9,0),"Quartz 合成事件按速度缩放")
    try check(RoamInput.convert(.keyDown,key,speed:1) == .key(7,true,false,CGEventFlags.maskCommand.rawValue),"仅保留键码、重复标志和修饰键")
    try check(RoamInput.convert(.scrollWheel,wheel,speed:1) == .wheel(-2,3,false,0),"保留双轴滚动方向")
    try check(RoamInput.convert(.tabletPointer,mouse,speed:1) == nil,"忽略非鼠标与键盘事件")
    mouse.setIntegerValueField(.mouseEventDeltaX,value:1)
    mouse.setIntegerValueField(.mouseEventDeltaY,value:-1)
    for factor in [0.5,0.8,1.0,1.4,2.5] {
        var motion = PointerScale()
        var x = 0,y = 0
        for _ in 0..<100 {
            if case .move(let dx,let dy,_) = RoamInput.convert(.mouseMoved,mouse,speed:factor,motion:&motion) {
                x += dx;y += dy
            }
        }
        try check(x == Int((100*factor).rounded()) && y == -x,"微小双轴移动累计符合 \(factor) 倍速度")
    }
    var motion = PointerScale()
    try check(RoamInput.convert(.mouseMoved,mouse,speed:0.5,motion:&motion) == nil,"暂存不足一个点的位移")
    try check(RoamInput.convert(.scrollWheel,wheel,speed:0.5,motion:&motion) == .wheel(-2,3,false,0),"位移余量不影响滚动")
    try check(RoamInput.convert(.mouseMoved,mouse,speed:0.5,motion:&motion) == .move(1,-1,0),"滚动后继续累计指针位移")
    let lease = UUID()
    let x = RoamFrame.input(lease,.move(5,-3,0))
    try check(RoamLink.merged(x,x) == .input(lease,.move(10,-6,0)),"合并连续移动保留位移")
    try check(RoamLink.merged(x,.input(lease,.button(0,true,1,0))) == nil,"不合并点击与位移")
    try check(RoamLink.merged(x,.input(UUID(),.move(5,4,0))) == nil,"不同漫游会话不合并")
    try check(!RoamFrame.input(lease,.key(3,true,false,0)).valid(fromController:false),"接收端不能反向注入输入")
    try check(!RoamFrame.enter(lease,1,.left,-1).valid(fromController:true),"拒绝非法屏幕坐标")
    try check(!RoamInput.key(127,false,true,0).valid && !RoamInput.modifier(7,0).valid && !RoamInput.move(Int.min,0,0).valid,"拒绝非法输入字段")
}

func exerciseRoaming(_ nodes:[MeshNode],_ monitors:[Monitor]) throws {
    let ids = nodes.map(\.identity.deviceID)
    let a = nodes[0],b = nodes[1],c = nodes[2],ma = monitors[0],mb = monitors[1],mc = monitors[2]
    let display = RoamDisplay(id:2,width:1920,height:1080,main:true)
    let extra = RoamDisplay(id:3,width:1512,height:982,main:false)
    c.connectInput(to:ids[1])
    try mc.wait("未授权设备不能开键鼠连接") { $0.work.input.denied.contains(ids[1]) }
    b.allowInput(from:ids[0],displays:[display,extra])
    c.allowInput(from:ids[0],displays:[display])
    try ma.wait("仅指定主机发现接收屏幕") { $0.work.input.screens[ids[1]] == [display,extra] && $0.work.input.screens.count == 2 }
    try check(mc.state.work.input.screens.isEmpty,"第三台设备看不到另一侧的显示器列表")
    a.connectInput(to:ids[1]);a.connectInput(to:ids[2])
    try ma.wait("主机建立两条独立的认证键鼠连接") { $0.work.input.links.count == 2 }
    try mb.wait("接收端可以验证主控设备") { $0.work.input.links[ids[0]]?.controller == false }
    let toB = ma.state.work.input.links[ids[1]]!, toA = mb.state.work.input.links[ids[0]]!
    let token = UUID()
    try check(toB.send(.enter(token,3,.right,0.33)),"请求进入第二块显示器")
    try mb.wait("接收穿屏请求") { $0.work.input.received.contains(.enter(token,3,.right,0.33)) }
    try check(!toA.send(.input(token,.key(4,true,false,0))),"通道禁止反方向发送按键")
    _ = toA.send(.accept(token))
    try ma.wait("穿屏前得到接收端确认") { $0.work.input.received.contains(.accept(token)) }
    a.benchmark(ids[1],megabytes:48)
    try ma.wait("并发启动文件通道压力测试") { $0.files.values.contains { $0.test && $0.status == .active } }
    let start = ProcessInfo.processInfo.systemUptime
    let kinds:[RoamInput] = [.button(0,true,1,0),.button(0,false,1,0),.wheel(0,12,true,0),.modifier(56,131072),.key(7,true,false,131072),.key(7,false,false,131072),.modifier(56,0)]
    for _ in 0..<640 { _ = toB.send(.input(token,.move(1,0,0))) }
    for item in kinds { _ = toB.send(.input(token,item)) }
    try mb.wait("大文件同时传输，按键与鼠标消息顺序保持") { $0.work.input.received.suffix(kinds.count).elementsEqual(kinds.map { .input(token,$0) }) }
    let elapsed = (ProcessInfo.processInfo.systemUptime-start)*1000
    print(String(format:"回环并发输入批次耗时 %.1f ms",elapsed))
    let total = mb.state.work.input.received.reduce(0) { sum,frame in
        if case .input(_, .move(let n,_,_)) = frame { return sum+n }
        return sum
    }
    try check(total == 640 && mc.state.work.input.received.isEmpty,"高频移动累计无丢失且未串屏")
    _ = toA.send(.back(token,0.8))
    try ma.wait("回到本地指定高度") { $0.work.input.received.contains(.back(token,0.8)) }
    b.stopInput()
    try ma.wait("取消授权后专用链接释放") { $0.work.input.screens[ids[1]] == nil && $0.work.input.links[ids[1]] == nil }
    try check(!toB.send(.input(token,.move(1,0,0))) && ma.state.work.input.links[ids[2]]?.live == true,"断开一台不影响其他目标")
    try ma.wait("专用通道独立于测速") { $0.files.values.contains { $0.test && $0.status == .complete } }
    c.stopInput();a.stopInput()
}
#endif
