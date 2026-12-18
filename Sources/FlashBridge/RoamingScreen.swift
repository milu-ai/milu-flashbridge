import SwiftUI
import AppKit
import BridgeCore

struct RoamingScreen:View {
    @EnvironmentObject var app:AppState
    @ObservedObject var controller:RoamController
    var compatible:[NearbyMac] { app.studioPeers.filter(\.inputCapable) }
    var allowed:[NearbyMac] { compatible.filter { controller.offers[$0.id] != nil } }
    var ready:Bool {
        controller.permitted && (controller.receiver ? compatible.contains { $0.id == controller.chosenController } : !controller.ready.isEmpty)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {
                Picker("本机角色",selection:$controller.receiver) {
                    Text("使用本机键鼠").tag(false)
                    Text("接收控制").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width:238)
                    .disabled(controller.running)
                    .onChange(of:controller.receiver) { _,_ in controller.refreshPermission() }
                Spacer()
                if controller.running {
                    Tag(title:controller.receiver ? "接收已开启" : "\(controller.linked.count) 台就绪")
                } else {
                    Tag(title:"仅限已配对设备",color:.bridgeBlue)
                }
                if controller.running {
                    Action("停止漫游","stop.fill",.destructive) { controller.stop("键鼠漫游已停止") }
                } else {
                    Action(controller.receiver ? "允许接收控制" : "开启漫游","cursorarrow.motionlines",.primary) {
                        controller.start()
                    }.disabled(!ready)
                }
            }
            if let issue = controller.error {
                Hint(text:issue,icon:"exclamationmark.triangle",color:.ochre)
            }
            if controller.receiver { receive } else {
                arrange
                ForEach(compatible) { peer in
                    if let issue = app.remoteAccess[peer.id]?.inputIssue { Hint(text:peer.name+" · "+issue,color:.ochre) }
                }
            }
            if !controller.permitted {
                Card {
                    DescriptionRow(icon:"hand.raised",color:.ochre,title:"首次使用需要系统授权",
                        caption:controller.receiver ? "允许「辅助功能」后，本机才能执行另一台 Mac 发来的鼠标和键盘操作。" :
                            "请允许「辅助功能」。若系统另行要求输入监控，请在「隐私与安全性」中允许并重新打开应用。") {
                        Action("检查并授权","lock.open",.soft) { controller.requestPermission() }
                    }
                    HStack(spacing:8) {
                        LinkButton("辅助功能","arrow.up.right") { openPrivacy("Accessibility") }
                        if !controller.receiver { LinkButton("输入监控","arrow.up.right") { openPrivacy("ListenEvent") } }
                        Spacer()
                        LinkButton("重新检查","arrow.clockwise") { controller.refreshPermission() }
                    }
                }
            }
            HStack(alignment:.top,spacing:10) {
                Text("⌃⌥Esc").font(.system(size:13,weight:.semibold,design:.rounded))
                    .padding(.horizontal,9).padding(.vertical,5).background(Color.surface,in:RoundedRectangle(cornerRadius:6))
                    .overlay(RoundedRectangle(cornerRadius:6).strokeBorder(Color.hairline))
                Text("任一端按 Control + Option + Esc 可停止。接收端也可点击本机鼠标收回控制。锁屏、睡眠或连接中断会停止相应控制。")
                    .font(.system(size:12.5)).foregroundStyle(Color.muted).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
            }
        }.onAppear {
            #if DEBUG
            if CommandLine.arguments.contains("--ui-check") { return }
            #endif
            controller.refreshScreens();controller.refreshPermission()
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in controller.refreshPermission() }
    }

    private var arrange:some View {
        Card(gap:13) {
            SectionHeading(title:"屏幕排列") {
                Picker("本机屏幕",selection:$controller.source) {
                    ForEach(controller.screens) { screen in Text(screen.caption).tag(screen.id) }
                }.frame(maxWidth:308).disabled(controller.running)
                    .onChange(of:controller.source) { _,_ in controller.save() }
            }
            HStack(alignment:.center,spacing:17) {
                ScreenMap(controller:controller).frame(minWidth:310,minHeight:232,maxHeight:254)
                VStack(alignment:.leading,spacing:12) {
                    if allowed.isEmpty {
                        SmallIcon(symbol:"display.2",color:.iris,size:38)
                        Text("连接另一块屏幕").font(.system(size:15,weight:.semibold))
                        Text("在另一台 Mac 的「授权中心」允许这台 Mac 接收键鼠漫游，或发出临时邀请。然后在这里选择屏幕位置。")
                            .font(.system(size:12.5)).lineSpacing(4).foregroundStyle(Color.muted).fixedSize(horizontal:false,vertical:true)
                        if compatible.isEmpty { LinkButton("查看配对设备","arrow.right") { app.section = .overview } }
                        else { Tag(title:"等待对方允许控制",color:.ochre) }
                    } else {
                        ForEach(allowed) { peer in
                            PlacementEditor(controller:controller,peer:peer)
                            if peer.id != allowed.last?.id { Hairline() }
                        }
                    }
                }.frame(width:225,alignment:.leading)
            }
            HStack {
                Hint(text:"把光标移出对应边缘即可切换，沿原边返回。已有外接屏优先，拖拽时留在当前屏幕。",icon:"cursorarrow.motionlines")
                Spacer()
            }
            Hairline()
            HStack(spacing:12) {
                Text("指针速度")
                Slider(value:$controller.speed,in:0.5...2.5,step:0.1) { Text("指针速度") } onEditingChanged:{ editing in if !editing { controller.save() } }
                    .labelsHidden().frame(maxWidth:174)
                Text(String(format:"%.1f ×",controller.speed)).monospacedDigit().foregroundStyle(Color.muted).frame(width:43)
                LinkButton("重置") { controller.speed = 1;controller.save() }
                Spacer()
                Toggle("避开四角",isOn:$controller.excludeCorners)
                    .onChange(of:controller.excludeCorners) { _,_ in controller.save() }
                    .help("在本机每个角保留 32 点给 macOS 热角")
            }
        }
    }

    private var receive:some View {
        Card(gap:16) {
            DescriptionRow(icon:"keyboard",color:.iris,title:"让一台可信的 Mac 控制本机",caption:"选中的 Mac 进入本机屏幕后，可以操作当前登录账户。请只允许自己信任并在场使用的设备。") { EmptyView() }
            HStack {
                Picker("主控 Mac",selection:$controller.chosenController) {
                    Text(compatible.isEmpty ? "等待配对设备" : "请选择主控设备").tag("")
                    ForEach(compatible) { peer in Text(peer.name+" · "+peer.fingerprint).tag(peer.id) }
                }.frame(maxWidth:351).disabled(controller.running)
                Spacer()
                if compatible.isEmpty { LinkButton("去配对","arrow.right") { app.section = .overview } }
                else if let active = controller.controlledBy { Tag(title:app.displayName(active)+" 正在控制",color:.ochre) }
            }
            Hairline()
            SectionHeading(title:"可进入的本机屏幕",count:controller.screens.count) { Tag(title:controller.onDemand ? "按长期授权接入":"本次连接有效",color:.iris) }
            ForEach(controller.screens) { screen in
                HStack {
                    Image(systemName:"display").foregroundStyle(Color.accentInk)
                    Text(screen.caption).lineLimit(1)
                    Spacer()
                    if screen.id == CGMainDisplayID() { Tag(title:"主显示器",color:.bridgeBlue) }
                }
            }
            Hint(text:"主控会看到屏幕尺寸，可选择一块屏幕作为入口。系统显示安全输入时会中止会话。",icon:"lock.shield")
            LinkButton("设置长期授权，允许主控按需接入","lock.shield") { app.section = .access }
        }
    }
    private func openPrivacy(_ pane:String) {
        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_"+pane) {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct PlacementEditor:View {
    @ObservedObject var controller:RoamController
    let peer:NearbyMac
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Dot(color:controller.linked[peer.id]?.live == true ? .sea:.bridgeBlue)
                Text(peer.name).fontWeight(.semibold).lineLimit(1)
                Spacer(minLength:1)
                if let delay = controller.linked[peer.id]?.milliseconds {
                    Text(String(format:"%.1f ms",delay)).font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
                }
            }
            Picker("位置",selection:Binding(get:{ controller.layout[peer.id]?.side },set:{ value in
                controller.position(peer.id,side:value)
            })) {
                Text("不参与").tag(ScreenSide?.none)
                ForEach(ScreenSide.allCases) { side in Text(side.title).tag(Optional(side)) }
            }
            if let config = controller.layout[peer.id],let screens = controller.offers[peer.id] {
                Picker("入口",selection:Binding(get:{ config.display },set:{ value in
                    controller.position(peer.id,side:config.side,slot:value)
                })) {
                    if !screens.contains(where:{ $0.id == config.display }) { Text("请重选屏幕").tag(config.display) }
                    ForEach(screens) { screen in
                        Text("\(screen.main ? "主屏" : "屏幕 \((screens.firstIndex(of:screen) ?? 0)+1)") · \(String(screen.width)) × \(String(screen.height))").tag(screen.id)
                    }
                }
            }
        }.disabled(controller.running)
    }
}

private struct ScreenMap:View {
    @ViewLocal private var edit:ScreenSide?
    @ObservedObject var controller:RoamController
    @EnvironmentObject var app:AppState
    var body:some View {
        GeometryReader { proxy in
            let width = min(148,(proxy.size.width-46)/3.0)
            let height = min(68,(proxy.size.height-35)/3.0)
            ZStack {
                LinearGradient(colors:[Color(rgb:0x13274D),Color(rgb:0x1D407F)],startPoint:.topLeading,endPoint:.bottomTrailing)
                Canvas { context,size in
                    for x in stride(from:CGFloat(8),through:size.width,by:15) {
                        for y in stride(from:CGFloat(8),through:size.height,by:15) {
                            context.fill(Path(ellipseIn:CGRect(x:x,y:y,width:1.4,height:1.4)),with:.color(.white.opacity(0.14)))
                        }
                    }
                }
                monitor(name:"本机",icon:"cursorarrow",local:true).frame(width:width,height:height)
                ForEach(ScreenSide.allCases) { side in
                    sideCell(side).frame(width:width,height:height)
                        .offset(x:side == .left ? -width-10 : side == .right ? width+10:0,
                                y:side == .top ? -height-9 : side == .bottom ? height+9:0)
                }
            }.clipShape(RoundedRectangle(cornerRadius:14))
        }
    }
    @ViewBuilder private func sideCell(_ side:ScreenSide) -> some View {
        let id = controller.layout.first { $0.value.side == side && controller.offers[$0.key] != nil }?.key
        let view = Group {
            if let id { monitor(name:app.displayName(id),icon:"display",local:false) }
            else {
                HStack(spacing:5) {
                    Image(systemName:"plus").font(.system(size:11,weight:.semibold))
                    Text(side.title).font(.system(size:12.5,weight:.medium))
                }.foregroundStyle(Color.white.opacity(0.75)).frame(maxWidth:.infinity,maxHeight:.infinity)
                    .background(Color.white.opacity(0.05),in:RoundedRectangle(cornerRadius:9))
                    .overlay { RoundedRectangle(cornerRadius:9).strokeBorder(Color.white.opacity(0.34),style:StrokeStyle(lineWidth:1,dash:[4,3])) }
            }
        }
        if controller.running || controller.offers.isEmpty { view }
        else {
            Button { edit = side } label:{ view.contentShape(Rectangle()) }.buttonStyle(.plain)
                .accessibilityLabel("选择"+side.title+"设备")
                .popover(isPresented:Binding(get:{edit == side},set:{ if !$0 {edit = nil} })) {
                    VStack(alignment:.leading,spacing:10) {
                        Text("放在本机"+side.title).fontWeight(.semibold)
                        ForEach(app.studioPeers.filter { controller.offers[$0.id] != nil }) { peer in
                            Button(peer.name) { controller.position(peer.id,side:side);edit = nil }
                        }
                        if let id { Divider();Button("移出排列") { controller.position(id,side:nil);edit = nil } }
                    }.padding(14).frame(minWidth:186)
                }
        }
    }
    private func monitor(name:String,icon:String,local:Bool) -> some View {
        VStack(spacing:5) {
            Image(systemName:icon).font(.system(size:17,weight:.medium))
            Text(name).font(.system(size:12,weight:.semibold)).lineLimit(1).truncationMode(.tail)
        }.padding(6).frame(maxWidth:.infinity,maxHeight:.infinity)
            .foregroundStyle(Color.white)
            .background((local ? Color.bridgeBlue:Color.sea).gradient,in:RoundedRectangle(cornerRadius:9))
            .overlay { RoundedRectangle(cornerRadius:9).strokeBorder(Color.white.opacity(0.55),lineWidth:1.25) }
            .help(name)
    }
}

struct RoamStatus:View {
    @ObservedObject var controller:RoamController
    @EnvironmentObject var app:AppState
    var body:some View {
        if controller.running && app.section != .roam {
            LinkButton("键鼠漫游中","computermouse") { app.section = .roam }
        }
    }
}
