import AppKit
import BridgeCore
import SwiftUI

struct WallStatus: View {
    @ObservedObject var wall: WallController
    @EnvironmentObject var app: AppState
    var body: some View {
        if wall.publishing != nil {
            Action("停止共享屏幕","stop.circle",.destructive) { wall.stopSharing() }
        } else if app.section != .wall && (!wall.feeds.isEmpty || !wall.available.isEmpty) {
            Action(wall.feeds.isEmpty ? "可接入 \(wall.available.count) 台" : "正在监看 \(wall.feeds.count) 台","rectangle.split.2x2",.soft) {
                wall.progressTab = false;wall.sharingTab = false;app.section = .wall
            }
        }
    }
}

struct WallScreen: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var wall: WallController
    let stageHeight: CGFloat
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            HStack(spacing:10) {
                Picker("大屏内容",selection:Binding(get:{
                    wall.progressTab ? 2 : wall.sharingTab ? 1:0
                },set:{ value in
                    wall.progressTab = value == 2
                    if value != 2 { wall.sharingTab = value == 1 }
                    if value == 1 { wall.reloadScreens() }
                })) {
                    if !wall.active || !wall.sharingTab { Text("查看多台设备").tag(0) }
                    if !wall.active || wall.sharingTab { Text("共享本机屏幕").tag(1) }
                    Text("并行进度").tag(2)
                }.labelsHidden().pickerStyle(.segmented).frame(width:wall.active ? 214:330)
                Spacer()
                if wall.progressTab {
                    if app.desk.parallel != nil {
                        Action("全屏","arrow.up.left.and.arrow.down.right",.primary) { wall.toggleFullScreen() }
                    }
                } else if wall.sharingTab {
                    Tag(title:wall.onDemand ? "按长期授权接入" : wall.sending ? "已连接" : "仅限本次会话",color:wall.sending ? .sea:.accentInk)
                } else {
                    if !wall.available.isEmpty {
                        Action("全部接入","plus",.primary) { wall.joinAll() }.disabled(!wall.joining.isEmpty)
                    }
                    if !wall.feeds.isEmpty {
                        Action("结束监看","stop.fill",.normal) { wall.endViewing() }
                        Action("全屏","arrow.up.left.and.arrow.down.right",.primary) { wall.toggleFullScreen() }
                    }
                }
            }
            if let message = wall.error,!wall.progressTab { Hint(text:message,icon:"exclamationmark.triangle",color:.ochre) }
            if wall.progressTab { ParallelBoard() }
            else if wall.sharingTab { shareControls }
            else {
                if !wall.feeds.isEmpty {
                    WallStage(wall:wall,immersive:false)
                        .frame(height:stageHeight)
                        .clipShape(RoundedRectangle(cornerRadius:16,style:.continuous))
                    Hint(text:wall.selected == nil ? "点选画面放大。若共享端已允许操作，点入即可控制。按 Esc 返回多屏。" : "只有选中画面接收键鼠。按 Esc 返回多屏，切到其他应用时会释放控制。",icon:"cursorarrow.click.2")
                }
                if !wall.available.isEmpty {
                    Card(gap:12) {
                        SectionHeading(title:"可接入的屏幕",count:wall.available.count) { EmptyView() }
                        ForEach(wall.available) { peer in
                            if let share = wall.offers[peer.id] {
                                HStack(spacing:12) {
                                    SmallIcon(symbol:"display",color:.bridgeBlue)
                                    VStack(alignment:.leading,spacing:3) {
                                        Text(peer.name).fontWeight(.semibold)
                                        Text("\(peer.fingerprint)  ·  \(String(share.display.width)) × \(String(share.display.height))").font(.caption).foregroundStyle(Color.muted)
                                    }
                                    Spacer()
                                    if wall.remembered(peer.id) { Tag(title:"已授权",color:.iris) }
                                    Tag(title:share.canControl ? "可控制" : "仅查看",color:share.canControl ? .sea:.accentInk)
                                    if wall.joining.contains(peer.id) {
                                        Action("取消连接",nil,.normal) { wall.leave(peer.id) }
                                    } else {
                                        Action("接入","plus",.soft) { wall.join(peer.id) }
                                    }
                                }
                            }
                        }
                    }
                } else if wall.feeds.isEmpty { emptyWall }
                ForEach(wall.targets) { peer in
                    if let issue = app.remoteAccess[peer.id]?.unavailable {
                        Hint(text:peer.name+" · "+issue,color:.ochre)
                    } else if app.remoteAccess[peer.id]?.paused == true {
                        Hint(text:peer.name+" · 对方已暂停授权",color:.ochre)
                    }
                }
            }
        }
        .onAppear { if !wall.progressTab { wall.reloadScreens() } }
        .onChange(of:wall.sharingTab) { _,_ in wall.error = nil }
    }
    private var emptyWall: some View {
        Card(gap:17) {
            VStack(spacing:14) {
                HStack(alignment:.bottom,spacing:8) {
                    ForEach(0..<3,id:\.self) { index in
                        Image(systemName:"display").font(.system(size:index == 1 ? 55 : 36,weight:.light))
                            .foregroundStyle(index == 1 ? Color.blue : Color.accentInk.opacity(0.50))
                    }
                }.padding(.bottom,5)
                Text("在这里同时查看多台 Mac").font(.system(size:19,weight:.semibold))
                Text("在工作机的「授权中心」将这台 Mac 设为主控。\n授权一次后即可按需接入，也可让对方发起临时共享。")
                    .multilineTextAlignment(.center).lineSpacing(4).foregroundStyle(Color.muted)
                if wall.targets.isEmpty {
                    Action("查看配对设备","arrow.right",.soft) { app.section = .overview }
                } else {
                    Tag(title:"已连接 \(wall.targets.count) 台支持监看的设备 · 等待共享",color:.accentInk)
                }
            }.frame(maxWidth:.infinity).padding(.vertical,39)
            Hairline()
            Hint(text:"每台共享设备自行选择显示器，默认仅查看。允许操作后，点击对应画面即可控制。请在各台 Mac 上使用相同版本。",icon:"lock.shield")
        }
    }
    private var shareControls:some View {
        Card(gap:17) {
            DescriptionRow(icon:"rectangle.on.rectangle",color:.iris,title:"把一块屏幕共享给指定 Mac",
                           caption:"对方会看到整块屏幕、窗口和通知。共享前请关闭敏感内容。") { EmptyView() }
            Hairline()
            VStack(spacing:14) {
                HStack(alignment:.top,spacing:18) {
                    VStack(alignment:.leading,spacing:6) {
                        Text("允许查看的 Mac").fontWeight(.semibold).padding(.bottom,4)
                        if wall.targets.isEmpty {
                            Text("请先配对支持监看的 Mac").foregroundStyle(Color.muted)
                        }
                        ForEach(wall.targets) { peer in
                            selectionRow(peer.name,detail:peer.fingerprint,selected:wall.recipient == peer.id) {
                                wall.recipient = peer.id
                            }
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    VStack(alignment:.leading,spacing:6) {
                        Text("共享的显示器").fontWeight(.semibold).padding(.bottom,4)
                        ForEach(wall.displays) { screen in
                            selectionRow(screen.name,detail:"\(Int(screen.bounds.width)) × \(Int(screen.bounds.height))",selected:wall.display == screen.id) {
                                wall.display = screen.id
                            }
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
                Hairline()
                HStack {
                    Toggle("本次允许对方操作键盘和鼠标",isOn:$wall.allowControl)
                    Spacer()
                    Tag(title:wall.allowControl ? "允许操作" : "仅查看",color:wall.allowControl ? .ochre:.sea)
                }
            }.disabled(wall.publishing != nil)
            if wall.allowControl {
                Hint(text:"对方可操作当前登录账户。按 Control + Option + Esc 或在受控时点击本机鼠标，可立即停止本次共享。",icon:"exclamationmark.triangle",color:.ochre)
            }
            Hairline()
            HStack(spacing:12) {
                if let peer = wall.publishing {
                    Dot(color:.sea)
                    Text(wall.controlled ? "\(app.displayName(peer)) 正在控制" : wall.sending ? "\(app.displayName(peer)) 正在查看" : "等待 \(app.displayName(peer)) 接入")
                        .lineLimit(1)
                    Spacer()
                    Action("停止共享","stop.fill",.destructive) { wall.stopSharing() }
                } else {
                    LinkButton("屏幕录制权限","arrow.up.right") { open("ScreenCapture") }
                    if wall.allowControl { LinkButton("辅助功能","arrow.up.right") { open("Accessibility") } }
                    Spacer()
                    Action("开始共享","rectangle.inset.filled.and.person.filled",.primary) { wall.share() }
                        .disabled(!wall.targets.contains { $0.id == wall.recipient } || wall.displays.isEmpty || app.access.restricted)
                }
            }
            if wall.publishing == nil { LinkButton("设置长期授权，允许对方按需接入","lock.shield") { app.section = .access } }
            Hint(text:"接入后才开始传输。应用不采集声音或保存录像。对方停止查看、断线、锁屏或睡眠都会结束共享。",icon:"lock.shield")
        }
    }
    private func selectionRow(_ name:String,detail:String,selected:Bool,choose:@escaping ()->Void) -> some View {
        Button(action:choose) {
            HStack(spacing:8) {
                Image(systemName:selected ? "checkmark.circle.fill":"circle").foregroundStyle(selected ? Color.bridgeBlue:.muted)
                Text(name).fontWeight(.medium).lineLimit(1)
                Spacer(minLength:2)
                Text(detail).font(.system(size:11,design:.monospaced)).foregroundStyle(Color.muted).lineLimit(1)
            }.padding(.horizontal,11).frame(height:36)
                .background(selected ? Color.bridgeBlue.opacity(0.09):Color.inset,in:RoundedRectangle(cornerRadius:9))
        }.buttonStyle(Tap()).accessibilityValue(selected ? "已选择":"未选择")
    }
    private func open(_ pane:String) {
        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_"+pane) { NSWorkspace.shared.open(url) }
    }
}

struct WallStage: View {
    @ObservedObject var wall: WallController
    let immersive: Bool
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                if let feed = wall.focused {
                    Action("多屏","square.grid.2x2",.clearDark) { wall.focus(nil) }
                    Text(feed.name).fontWeight(.semibold).lineLimit(1)
                    Text(wall.controlling ? "正在控制" : wall.waiting != nil ? "等待确认" : "仅查看")
                        .font(.caption).foregroundStyle(wall.controlling ? Color.mint:Color.white.opacity(0.66))
                    Spacer()
                    if feed.share.canControl && wall.waiting == nil {
                        if wall.controlling {
                            Action("释放控制","cursorarrow",.clearDark) { wall.releaseViewer() }
                        } else {
                            Action("控制","cursorarrow.click",.clearDark) { wall.beginViewer() }
                        }
                    }
                    Action("断开此屏","xmark",.clearDark) { wall.leave(feed.id) }
                } else {
                    Image(systemName:"rectangle.split.2x2").foregroundStyle(.mint)
                    Text("实时画面").fontWeight(.semibold)
                    Text("\(wall.feeds.count) 台").font(.caption).foregroundStyle(.white.opacity(0.7))
                    Spacer()
                    Image(systemName:"lock.fill").font(.caption).foregroundStyle(.mint)
                    Text("加密直连").font(.caption).foregroundStyle(.white.opacity(0.7))
                }
                if immersive {
                    Action("退出全屏","arrow.down.right.and.arrow.up.left",.clearDark) { wall.toggleFullScreen() }
                }
            }.frame(height:44).padding(.horizontal,14).padding(.top,immersive ? 28:2)
            if immersive,let error = wall.error { Text(error).font(.callout).foregroundStyle(.orange) }
            if let feed = wall.focused {
                FocusedScreen(feed:feed,wall:wall).id(feed.id)
            } else {
                GeometryReader { geo in
                    let n = wall.feeds.count
                    let columns = columnCount(geo.size)
                    let rows = max(1,(n+columns-1)/columns)
                    let w = max(8,(geo.size.width-CGFloat(columns-1)*10)/CGFloat(columns))
                    let h = max(8,(geo.size.height-CGFloat(rows-1)*10)/CGFloat(rows))
                    LazyVGrid(columns:Array(repeating:GridItem(.fixed(w),spacing:10),count:columns),spacing:10) {
                        ForEach(wall.feeds) { feed in
                            MonitorTile(feed:feed,wall:wall).frame(width:w,height:h)
                        }
                    }
                }.padding(.horizontal,12).padding(.bottom,12)
            }
        }.font(.system(size:13)).foregroundStyle(.white).background(Color(rgb:0x101826))
            .onExitCommand { wall.escape() }
    }

    private func columnCount(_ size:CGSize) -> Int {
        let count = wall.feeds.count
        guard count > 1 else { return 1 }
        var best = 1,largest = 0.0
        for c in 1...count {
            let rows = (count+c-1)/c
            let width = max(1,(size.width-Double(c-1)*10)/Double(c))
            let height = max(1,(size.height-Double(rows-1)*10)/Double(rows)-37)
            var area = 0.0
            for item in wall.feeds {
                let ratio = Double(item.share.display.width)/Double(item.share.display.height)
                area += min(width,height*ratio)*min(height,width/ratio)
            }
            if area > largest { largest = area;best = c }
        }
        return best
    }
}

private struct FocusedScreen: View {
    @ObservedObject var feed: WallFeed
    @ObservedObject var wall: WallController
    var body: some View {
        ZStack {
            Color.black
            if let image = feed.image {
                WallCanvas(image:image,feedID:feed.id,controller:wall,interactive:wall.controlling)
            } else { ProgressView().controlSize(.small) }
        }.overlay { if wall.controlling { Rectangle().strokeBorder(Color.mint,lineWidth:2).allowsHitTesting(false) } }
    }
}

private struct MonitorTile: View {
    @ObservedObject var feed: WallFeed
    let wall: WallController
    var body: some View {
        VStack(spacing:0) {
            Button { wall.focus(feed.id) } label:{
                ZStack {
                    Color.black
                    if let image = feed.image {
                        Image(decorative:image,scale:1).resizable().interpolation(.high).scaledToFit()
                    } else { ProgressView().controlSize(.small) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(feed.image == nil)
                .accessibilityLabel(feed.name + (feed.share.canControl ? "，进入控制" : "，放大查看"))
            HStack(spacing:7) {
                Dot(color:feed.image == nil ? .orange:.mint)
                Text(feed.name).fontWeight(.medium).lineLimit(1)
                Spacer(minLength:0)
                Image(systemName:feed.share.canControl ? "cursorarrow.click.2":"eye")
                Text(feed.share.canControl ? "可控制" : "仅查看").font(.caption).foregroundStyle(.white.opacity(0.78))
                Button { wall.leave(feed.id) } label: {
                    Image(systemName:"xmark").font(.caption).padding(6).foregroundStyle(.white.opacity(0.70))
                }.buttonStyle(.plain).help("断开此屏")
            }.padding(.horizontal,10).frame(height:33)
        }.background(Color(rgb:0x202D43)).clipShape(RoundedRectangle(cornerRadius:9,style:.continuous))
        .overlay { RoundedRectangle(cornerRadius:9,style:.continuous).strokeBorder(.white.opacity(0.1),lineWidth:1) }
    }
}
