import SwiftUI
import AppKit
import BridgeCore

struct RootView: View {
    @EnvironmentObject private var app: AppState
    var body: some View { RootPresentation(wall:app.wall) }
}

private struct RootPresentation: View {
    @ObservedObject var wall:WallController
    var body: some View {
        if wall.fullScreen {
            Group {
                if wall.progressTab { ParallelFullScreen(wall:wall) }
                else { WallStage(wall:wall,immersive:true) }
            }.frame(minWidth:965,minHeight:636).ignoresSafeArea()
        } else { WorkspaceView() }
    }
}

private struct WorkspaceView: View {
    @EnvironmentObject private var app: AppState
    var body: some View {
        GeometryReader { layout in
        HStack(spacing:0) {
            Sidebar(compact:layout.size.height < 725).frame(width:198)
            Rectangle().fill(Color.hairline).frame(width:0.75)
            VStack(spacing:0) {
                TopBar()
                ScrollView {
                    VStack(alignment:.leading,spacing:18) {
                        if let issue = app.startupIssue {
                            Hint(text:"无法读取本机身份 · " + issue,icon:"exclamationmark.triangle.fill",color:.red)
                        }
                        switch app.section {
                        case .overview: Overview()
                        case .internet: InternetScreen()
                        case .transfer: TransferScreen()
                        case .roam: RoamingScreen(controller:app.roamer)
                        case .wall: WallScreen(wall:app.wall,stageHeight:max(382,min(850,layout.size.height-195)))
                        case .compute: ParallelScreen()
                        case .control: ControlScreen()
                        case .backup: BackupScreen()
                        case .studio: MediaScreen()
                        case .ai: AIScreen()
                        case .developer: DeveloperScreen()
                        case .ports: PortsScreen()
                        case .diagnostics: Diagnostics()
                        case .access: AccessScreen()
                        case .settings: Preferences()
                        }
                    }.padding(.horizontal,28).padding(.bottom,26).padding(.top,2)
                    .frame(maxWidth:1112,alignment:.leading).frame(maxWidth:.infinity)
                }.id(app.section)
            }.frame(maxWidth:.infinity,maxHeight:.infinity).background(Color.page)
            .overlay(alignment:.bottom) {
                if let item = app.notice {
                    HStack(spacing:10) {
                        Image(systemName:item.warning ? "exclamationmark.triangle.fill":"checkmark.circle.fill")
                            .foregroundStyle(item.warning ? Color.orange : Color.sea)
                        Text(item.message).fontWeight(.medium).lineLimit(3).textSelection(.enabled)
                        Button { app.notice = nil } label:{ Image(systemName:"xmark.circle.fill").foregroundStyle(Color.muted) }.buttonStyle(.plain)
                    }.padding(.horizontal,16).padding(.vertical,12)
                    .background(.regularMaterial,in:RoundedRectangle(cornerRadius:14,style:.continuous))
                    .overlay { RoundedRectangle(cornerRadius:14).strokeBorder(Color.hairline) }
                    .shadow(color:.black.opacity(0.12),radius:8,y:3)
                    .frame(maxWidth:570).padding(22).transition(.opacity.combined(with:.move(edge:.bottom)))
                }
            }
        }
        }.font(.system(size:13)).foregroundStyle(Color.ink)
        .frame(minWidth:965,minHeight:636).background(Color.page)
        .tint(.bridgeBlue)
        .sheet(item:$app.panel) { panel in PanelView(panel:panel).environmentObject(app) }
        .preferredColorScheme(app.colorScheme)
        .ignoresSafeArea()
    }
}

private struct Sidebar: View {
    let compact: Bool
    @EnvironmentObject var app: AppState
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:9) {
                AppIcon(side:46).padding(-3)
                VStack(alignment:.leading,spacing:2) {
                    HStack(spacing:6) {
                        Text("麋鹿闪桥").font(.system(size:17,weight:.bold))
                        Text("β").font(.system(size:11,weight:.bold,design:.rounded)).foregroundStyle(Color.accentInk)
                            .padding(.horizontal,5).padding(.vertical,2).background(Color.bridgeBlue.opacity(0.12),in:RoundedRectangle(cornerRadius:5))
                    }
                    Text("Milu FlashBridge").font(.system(size:11.5,weight:.medium,design:.rounded)).foregroundStyle(Color.muted)
                }
            }.padding(.horizontal,18).padding(.top,compact ? 36:43).padding(.bottom,compact ? 11:16)
            ScrollView(.vertical,showsIndicators:false) {
            VStack(spacing:2) {
                row(.overview)
                row(.internet)
                row(.transfer)
                label("工作空间")
                row(.roam)
                row(.compute)
                row(.wall)
                row(.control)
                row(.backup)
                row(.studio)
                row(.ai)
                row(.developer)
                label("硬件与网络")
                row(.ports)
                row(.diagnostics)
            }.padding(.horizontal,12)
            }
            VStack(spacing:2) {
                if !app.activeTransfers.isEmpty {
                    Button { app.section = .transfer } label: {
                        HStack {
                            Image(systemName:"arrow.left.arrow.right.circle.fill")
                            Text("\(app.activeTransfers.count) 个传输任务")
                            Spacer()
                            Image(systemName:"chevron.right").font(.caption)
                        }.font(.system(size:12.5,weight:.medium)).foregroundStyle(Color.accentInk).padding(11)
                    }.buttonStyle(Tap())
                }
                if app.state != .off {
                    Button { app.section = .internet } label: {
                        HStack {
                            Dot(color:.sea)
                            Text(app.state.label).lineLimit(1)
                            Spacer()
                        }.foregroundStyle(Color.sea).font(.system(size:12.5,weight:.medium)).padding(11)
                    }.buttonStyle(Tap())
                }
                row(.access)
                row(.settings)
            }.padding(.horizontal,12)
            Hairline().padding(.horizontal,20).padding(.vertical,8)
            Button { app.panel = .address } label: {
                HStack(spacing:9) {
                    Image(systemName:"desktopcomputer").font(.system(size:19,weight:.medium)).foregroundStyle(Color.muted)
                    VStack(alignment:.leading,spacing:4) {
                        Text(app.machineName).font(.system(size:13,weight:.semibold)).lineLimit(1)
                        Text("本机 · \(app.machine.bridge?.name ?? "网桥未就绪")").foregroundStyle(Color.muted).font(.system(size:11.5))
                    }
                    Spacer(minLength:0)
                    Image(systemName:"ellipsis").foregroundStyle(Color.muted)
                }.padding(8)
            }.buttonStyle(Tap()).padding(.horizontal,12).padding(.bottom,9).help("查看本机连接地址")
        }.frame(maxHeight:.infinity).background(Color.sidebar)
    }
    private func label(_ name:String) -> some View {
        Text(name).font(.system(size:11.5,weight:.semibold)).foregroundStyle(Color.muted)
            .frame(maxWidth:.infinity,alignment:.leading).padding(.leading,14).padding(.top,compact ? 6:9).padding(.bottom,2)
    }
    private func row(_ id:SectionID) -> some View {
        let selected = app.section == id
        let badge: Int = {
            switch id {
            case .overview: return app.pending.count
            case .transfer: return app.fileOffers.count
            case .compute: return app.desk.parallelBusy ? 1:0
            case .studio: return app.desk.activeJobs.count
            case .backup: return app.desk.activeCopies.count
            case .ai: return app.desk.serving.count + app.desk.answers.filter(\.pending).count
            case .developer: return app.desk.web.count
            default: return 0
            }
        }()
        return Button { app.section = id } label: {
            HStack(spacing:11) {
                // The paired display symbol is much wider at the same point size.
                // Match the optical width of the adjacent grid and clock icons.
                Image(systemName:id.symbol).symbolVariant(selected ? .fill : .none)
                    .font(.system(size:id == .control ? 11.5 : 16,
                                  weight:selected ? .semibold : (id == .control ? .medium : .regular)))
                    .frame(width:22)
                Text(id.rawValue).font(.system(size:14,weight:selected ? .semibold : .medium))
                Spacer(minLength:0)
                if badge > 0 {
                    Text("\(badge)").font(.system(size:11,weight:.bold)).foregroundStyle(.white)
                        .padding(.horizontal,6).frame(minHeight:18).background(Color.bridgeBlue,in:Capsule())
                }
            }.padding(.horizontal,12).frame(height:compact ? 27:33)
            .foregroundStyle(selected ? Color.accentInk : Color.ink.opacity(0.82))
            .background(selected ? Color.bridgeBlue.opacity(0.12) : .clear,in:RoundedRectangle(cornerRadius:10,style:.continuous))
        }.buttonStyle(Tap(hover:selected ? .clear : Color.muted.opacity(0.08)))
    }
}

private struct TopBar: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        HStack(spacing:12) {
            Text(app.section.rawValue).font(.system(size:25,weight:.bold))
            if app.section == .internet && app.state != .off { Tag(title:app.state.label) }
            Spacer()
            WallStatus(wall:app.wall)
            RoamStatus(controller:app.roamer)
            if app.paused { LinkButton("恢复连接","play.fill") { app.togglePause() } }
            if app.section != .settings {
                Button { app.rescan() } label:{
                    Image(systemName:"arrow.clockwise").font(.system(size:15,weight:.medium)).foregroundStyle(Color.muted)
                        .frame(width:30,height:30)
                }.buttonStyle(Tap()).help("重新扫描设备和端口  ⌘R").accessibilityLabel("刷新")
                Rectangle().fill(Color.hairline).frame(width:1,height:16)
            }
            Button { app.panel = .guide } label:{
                HStack(spacing:6) {
                    Image(systemName:"questionmark.circle").font(.system(size:14,weight:.medium))
                    Text("使用指南").font(.system(size:13,weight:.medium))
                }.foregroundStyle(Color.muted).padding(.vertical,6).padding(.horizontal,3)
            }.buttonStyle(Tap())
        }.padding(.top,29).padding(.bottom,19).padding(.horizontal,28)
        .frame(maxWidth:1112).frame(maxWidth:.infinity)
    }
}
