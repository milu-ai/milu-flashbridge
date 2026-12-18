import SwiftUI
import BridgeCore

struct Overview: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        VStack(alignment:.leading,spacing:17) {
            Hero()
            HStack(spacing:13) {
                Shortcut(symbol:"globe", color:.bridgeBlue,title:"一键网络共享",
                         subtitle:app.state == .off ? "共享本机或接入上网" : app.state.label) {
                    if app.availableHosts.count == 1 && app.state == .off { app.connectInternet() }
                    else if app.availableHosts.isEmpty && app.state == .off && app.canStart { app.startHost() }
                    app.section = .internet
                }
                Shortcut(symbol:"folder.fill",color:.sea,title:"发送文件",subtitle:"文件、文件夹与文字") {
                    if !app.paired.isEmpty { app.pickFiles() } else { app.section = .transfer }
                }
                Shortcut(symbol:"rectangle.split.2x2.fill",color:.iris,title:"任务大屏",subtitle:"多屏控制与算力进度") {
                    app.section = .wall
                }
            }.fixedSize(horizontal:false,vertical:true)
            if !app.fileOffers.isEmpty {
                Card {
                    DescriptionRow(icon:"tray.and.arrow.down",color:.sea,title:"有 \(app.fileOffers.count) 个文件待接收",caption:"确认来源和文件名后再保存") {
                        Action("查看文件","arrow.right",.soft) { app.section = .transfer }
                    }
                }
            }
            NearbyCard()
            if app.paired.isEmpty {
                HStack(spacing:13) {
                    Shortcut(symbol:"cpu",color:.iris,title:"多机算力",subtitle:"自动分工与一键试跑") { app.section = .compute }
                    Shortcut(symbol:"clock.arrow.circlepath",color:.sea,title:"增量备份",subtitle:"项目快照与恢复") { app.section = .backup }
                    Shortcut(symbol:"sparkles",color:.bridgeBlue,title:"本地 AI",subtitle:"模型对话与离线摘要") { app.section = .ai }
                }.fixedSize(horizontal:false,vertical:true)
            } else {
                Card(gap:10,padding:14) {
                    DescriptionRow(icon:"cpu",color:.iris,title:"多机算力",caption:"让已授权的 Mac 分担视频转码、文档识别和长文处理。") {
                        Action("授权中心","lock.shield",.normal) { app.section = .access }
                        Action(app.desk.parallelBusy ? "查看进度" : "多机算力","arrow.right",.soft) {
                            if app.desk.parallelBusy { app.showParallelBoard() } else { app.section = .compute }
                        }
                    }
                }
            }
            PortsCompact()
        }
    }
}

private struct Hero: View {
    @EnvironmentObject var app: AppState
    private var detail: String {
        if app.paused { return "恢复后，将重新发现并连接已配对的 Mac。" }
        if !app.paired.isEmpty {
            if app.state == .sharing { return "正在通过 \(app.uplink) 共享网络，已有 \(app.guests.count) 台 Mac 接入。" }
            if let host = app.state.hostID { return "上网出口 · \(app.displayName(host))" }
            if let host = app.availableHosts.first { return "\(host.name) 提供了网络共享，可以直接接入。" }
            return "可一键共享网络、互传文件或同时查看多台 Mac 的屏幕。"
        }
        if !app.pending.isEmpty { return "在两台 Mac 上核对六位数字，再确认配对。" }
        if app.machine.bridge == nil && !app.loadingHardware { return "在系统设置的「网络」中添加或启用雷雳网桥。" }
        if app.machine.bridge?.ready == true { return "请在另一台 Mac 上打开麋鹿闪桥，并允许访问本地网络。" }
        return "用雷雳线连接多台 Mac，即可一键共享网络。"
    }
    var body: some View {
        ZStack(alignment:.leading) {
            LinearGradient(stops:[.init(color:Color(rgb:0x101F47),location:0),
                                  .init(color:Color(rgb:0x173B8E),location:0.58),
                                  .init(color:Color(rgb:0x1265D8),location:1)],startPoint:.topLeading,endPoint:.bottomTrailing)
            CableArt(linked:!app.paired.isEmpty)
                .frame(width:406,height:196).frame(maxWidth:.infinity,alignment:.trailing)
            VStack(alignment:.leading,spacing:0) {
                HStack(spacing:7) {
                    Image(systemName:"bolt.fill").font(.system(size:13))
                    Text("THUNDERBOLT BRIDGE").font(.system(size:11,weight:.bold,design:.rounded)).tracking(1.45)
                }.foregroundStyle(Color(rgb:0xA5D4FF)).padding(.bottom,13)
                Text(app.status).font(.system(size:27,weight:.bold)).foregroundStyle(.white)
                Text(detail).font(.system(size:13.5,weight:.regular)).foregroundStyle(.white.opacity(0.82))
                    .lineLimit(2).lineSpacing(2).padding(.top,6)
                HStack(spacing:10) {
                    if app.paused { Action("恢复连接","play.fill",.onDark) { app.togglePause() } }
                    else if let peer = app.pending.first(where:{ !$0.confirmedHere }) {
                        Action("核对配对码","lock.shield",.onDark) { app.panel = .code(peer) }
                    } else if !app.paired.isEmpty {
                        if app.state == .off && !app.availableHosts.isEmpty {
                            Action("一键上网","globe",.onDark) { app.connectInternet(); app.section = .internet }
                        } else if app.state == .off && app.canStart {
                            Action("共享本机网络","wifi",.onDark) { app.section = .internet; app.startHost() }
                        } else {
                            Action("网络共享","globe",.onDark) { app.section = .internet }
                        }
                        Action("发送文件","arrow.up.doc",.clearDark) { app.pickFiles() }
                    } else if app.machine.bridge == nil && !app.loadingHardware {
                        Action("网络设置","gearshape",.onDark) { app.systemSettings("network") }
                    } else {
                        Action("接线指南","cable.connector",.onDark) { app.panel = .guide }
                        Action("连接诊断","waveform.path.ecg",.clearDark) { app.section = .diagnostics }
                    }
                }.padding(.top,19)
            }.frame(maxWidth:395,alignment:.leading).padding(.leading,26)
        }.frame(height:196).clipShape(RoundedRectangle(cornerRadius:19,style:.continuous))
    }
}

private struct Shortcut: View {
    let symbol: String
    let color: Color
    let title: String
    let subtitle: String
    let perform: () -> Void
    @ViewLocal private var hover = false
    var body: some View {
        Button(action:perform) {
            HStack(spacing:11) {
                SmallIcon(symbol:symbol,color:color,size:40)
                VStack(alignment:.leading,spacing:5) {
                    Text(title).font(.system(size:14.5,weight:.semibold))
                    Text(subtitle).font(.system(size:12)).foregroundStyle(Color.muted).lineLimit(1).minimumScaleFactor(0.9)
                }
                Spacer(minLength:0)
                Image(systemName:"chevron.right").font(.system(size:11,weight:.semibold)).foregroundStyle(Color.muted.opacity(0.7))
            }.padding(.horizontal,16).frame(maxWidth:.infinity,minHeight:80)
            .background(Color.surface,in:RoundedRectangle(cornerRadius:15,style:.continuous))
            .overlay { RoundedRectangle(cornerRadius:15,style:.continuous).strokeBorder(hover ? color.opacity(0.6) : Color.hairline,lineWidth:0.85) }
            .shadow(color:.black.opacity(0.025),radius:3,y:1)
        }.buttonStyle(Tap(hover:.clear)).onHover { hover = $0 }
    }
}

struct NearbyCard: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        Card(gap:13) {
            SectionHeading(title:"附近的 Mac",count:app.peers.count) {
                LinkButton("手动连接","plus") { app.panel = .manual }
            }
            if app.peers.isEmpty {
                HStack(spacing:13) {
                    Image(systemName:"laptopcomputer.and.arrow.down").font(.system(size:27,weight:.light)).foregroundStyle(Color.muted)
                        .frame(width:44)
                    VStack(alignment:.leading,spacing:5) {
                        Text(app.paused ? "连接已暂停" : app.address != nil ? "尚未发现其他 Mac" : "还没有连接的设备")
                            .font(.system(size:13.5,weight:.medium))
                        Text(app.autoDiscover ? "接线后自动发现，首次连接需要在两端确认配对码。" : "自动发现已关闭，请使用手动连接。")
                            .foregroundStyle(Color.muted).font(.system(size:12.5))
                    }
                    Spacer()
                    Action(app.paused ? "恢复连接" : "重新扫描",app.paused ? "play" : "arrow.clockwise") {
                        if app.paused { app.togglePause() } else { app.rescan() }
                    }
                }.padding(.vertical,5)
            }
            ForEach(app.peers) { peer in
                if peer.id != app.peers.first?.id { Hairline() }
                DeviceRow(peer:peer)
            }
        }
    }
}

struct DeviceRow: View {
    let peer: NearbyMac
    @EnvironmentObject var app: AppState
    var body: some View {
        HStack(spacing:12) {
            SmallIcon(symbol:peer.model.lowercased().contains("book") ? "laptopcomputer" : "desktopcomputer",
                      color:peer.ready ? .bridgeBlue : .ochre,size:42)
            VStack(alignment:.leading,spacing:4) {
                HStack(spacing:6) {
                    Text(peer.name).font(.system(size:14.5,weight:.semibold)).lineLimit(1)
                    if peer.sharingInternet { Tag(title:"可上网") }
                }
                if peer.ready {
                    HStack(spacing:5) {
                        Image(systemName:"lock.fill").font(.system(size:10)).foregroundStyle(Color.sea)
                        Text("已加密")
                        if let ping = peer.latency { Text("·   \(String(format:"%.1f",ping)) ms") }
                        Text("·   " + peer.model).lineLimit(1)
                    }.foregroundStyle(Color.muted).font(.system(size:12))
                } else {
                    Text(peer.confirmedHere ? "等待对方确认" : "需要核对配对码").foregroundStyle(Color.ochre).font(.system(size:12))
                }
            }
            Spacer()
            if peer.ready {
                if peer.sharingInternet && app.state == .off {
                    Action("一键上网","globe",.primary) { app.connectInternet(peer.id); app.section = .internet }
                }
                Action("发文件","arrow.up.doc",.soft) { app.selection = peer.id; app.pickFiles(for:peer.id) }
            } else {
                Action(peer.confirmedHere ? "查看配对码" : "配对","key",.primary) { app.panel = .code(peer) }
            }
            Menu {
                if peer.ready {
                    if peer.advanced {
                        Button("查看多机中控") { app.section = .control }
                        Button("管理本机授权…") { app.panel = .grant(peer.id) }
                        Divider()
                    }
                    Button("发送文字") { app.selection = peer.id; app.section = .transfer }
                    Button("测速") { app.selection = peer.id; app.mesh?.benchmark(peer.id); app.section = .ports }
                    Divider()
                    Button("在 Finder 中连接共享文件夹") { app.openShare(peer,screen:false) }
                    Button("连接屏幕共享") { app.openShare(peer,screen:true) }
                    Button("远程登录") { app.openTerminal(peer) }
                    Divider()
                }
                Button("复制设备指纹") { app.copy(peer.id) }
                Button(peer.ready ? "取消配对…" : "忽略此设备…",role:.destructive) { app.panel = .confirmForget(peer.id) }
            } label:{ Image(systemName:"ellipsis.circle").font(.title3).foregroundStyle(Color.muted) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
    }
}

struct PortsCompact: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        Card(gap:14) {
            SectionHeading(title:"雷雳端口",count:app.ports.count) {
                LinkButton("查看详情","chevron.right") { app.section = .ports }
            }
            if app.ports.isEmpty {
                Hint(text:app.portError ?? (app.loadingPorts ? "正在读取雷雳总线…" : "系统未报告可用的雷雳端口。"))
            } else {
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:12),count:min(3,app.ports.count)),spacing:10) {
                    ForEach(app.ports) { port in
                        HStack(spacing:10) {
                            PortGlyph(connected:port.connected)
                            VStack(alignment:.leading,spacing:4) {
                                Text("端口 \(port.number)").font(.system(size:13.5,weight:.semibold))
                                Text("最高 \(port.capacity)").font(.system(size:11.5)).foregroundStyle(Color.muted)
                            }
                            Spacer(minLength:0)
                            HStack(spacing:5) {
                                Dot(color:port.connected ? .sea : Color.muted.opacity(0.48))
                                Text(port.connected ? "已连接" : "空闲").foregroundStyle(port.connected ? Color.sea : Color.muted)
                            }.font(.system(size:11.5)).fixedSize()
                        }.padding(.horizontal,12).frame(height:64).background(Color.inset,in:RoundedRectangle(cornerRadius:10,style:.continuous))
                    }
                }
            }
        }
    }
}
