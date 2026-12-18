import SwiftUI
import AppKit
import BridgeCore

struct BackupScreen:View {
    @EnvironmentObject var app:AppState
    @ViewLocal var visible = 5
    @ViewLocal var openHistory = false
    var remote:Bool { !app.desk.backupTarget.isEmpty }
    var ready:Bool {
        app.desk.source != nil && (remote ? app.desk.permitted[app.desk.backupTarget]?.backup == true : app.desk.destination != nil)
    }
    var destinations:[NearbyMac] { app.studioPeers.filter { app.desk.permitted[$0.id]?.backup == true } }
    var body: some View {
        Card {
            SectionHeading(title:"备份一个项目") { Tag(title:"按内容比对 · SHA-256",color:.sea) }
            HStack(alignment:.center,spacing:14) {
                folderTile(icon:"folder.fill",color:.bridgeBlue,title:"源文件夹",
                           value:app.desk.source.map(Format.compact) ?? "选择需要保护的项目") {
                    app.chooseFolder("选择源文件夹") { app.desk.source = $0 }
                }
                Image(systemName:"arrow.right").font(.title3.weight(.medium)).foregroundStyle(Color.muted)
                if remote {
                    folderTile(icon:"macmini.fill",color:.sea,title:"已授权的备份设备",value:app.displayName(app.desk.backupTarget)) {
                        app.desk.backupTarget = ""
                    }
                } else {
                    folderTile(icon:"externaldrive.fill",color:.sea,title:"备份位置",
                               value:app.desk.destination.map(Format.compact) ?? "选择本机或外接存储目录") {
                        app.chooseFolder("选择独立的备份位置") { url in
                            app.desk.destination = url; app.defaults.set(url,forKey:"destination.v2")
                        }
                    }
                }
            }
            HStack(spacing:10) {
                Picker("保存到",selection:$app.desk.backupTarget) {
                    Text("本机或外接盘").tag("")
                    ForEach(destinations) { peer in Text(peer.name).tag(peer.id) }
                    if remote && !destinations.contains(where:{ $0.id == app.desk.backupTarget }) {
                        Text("设备不可用").tag(app.desk.backupTarget)
                    }
                }.frame(maxWidth:275)
                Spacer()
                Action("保存方案","bookmark") { app.saveBackup(start:false) }.disabled(!ready)
                Action("立即备份","play.fill",.primary) { app.saveBackup(start:true) }.disabled(!ready)
            }
            Hint(text:"首次保存完整副本，之后只传变更文件，每次保留独立版本。仅含普通文件，跳过隐藏项、链接、常见依赖缓存和空目录。",icon:"doc.on.doc")
        }
        if !app.desk.snapshots.isEmpty {
            Card {
                SectionHeading(title:"备份任务",count:app.desk.activeCopies.count) {
                    LinkButton("清除已结束记录") { app.desk.snapshots.removeAll { $0.phase.complete } }
                }
                ForEach(app.desk.activeCopies + Array(app.desk.snapshots.filter { $0.phase.complete }.prefix(4))) { item in
                    SnapshotRow(item:item)
                }
            }
        }
        if !app.desk.plans.isEmpty {
            Card {
                SectionHeading(title:"已保存方案",count:app.desk.plans.count) { EmptyView() }
                ForEach(app.desk.plans) { plan in BackupPlanRow(plan:plan) }
            }
        }
        Card {
            SectionHeading(title:"恢复与校验",count:app.desk.versions.count) {
                LinkButton("从其他版本恢复","folder") {
                    app.chooseFolder("选择包含麋鹿闪桥备份清单的版本目录") { input in
                        app.chooseFolder("选择恢复位置 · 将新建一个目录") { dir in app.recover(input,title:"项目",to:dir) }
                    }
                }.disabled(app.desk.restoring != nil)
            }
            if let status = app.desk.restoring {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(status)
                    Spacer()
                    LinkButton("取消") { app.desk.recovery?.cancel() }
                }
            }
            if app.desk.versions.isEmpty {
                Hint(text:"这里列出保存在这台 Mac 和外接盘上的版本。远程备份请在接收设备上恢复，也可以通过只读文件夹取回需要的文件。",icon:"clock.arrow.circlepath")
            } else {
                ForEach(app.desk.versions.prefix(visible)) { saved in
                    HStack {
                        SmallIcon(symbol:"folder.badge.clock",color:.sea)
                        VStack(alignment:.leading,spacing:4) {
                            Text(saved.title).fontWeight(.semibold).lineLimit(1)
                            Text("\(saved.date.formatted(date:.numeric,time:.standard)) · \(saved.count) 项 · \(Format.bytes(saved.bytes)) · \(app.nameFor(saved.from))")
                                .font(.caption).foregroundStyle(Color.muted).lineLimit(1)
                        }.help(saved.location.path)
                        Spacer()
                        LinkButton("在访达显示") { NSWorkspace.shared.activateFileViewerSelecting([saved.location]) }
                        LinkButton("校验") { app.recover(saved.location,title:saved.title,to:nil) }.disabled(app.desk.restoring != nil)
                        Action("恢复副本","arrow.uturn.backward",.soft) {
                            app.chooseFolder("将恢复到新的独立目录") { target in app.recover(saved.location,title:saved.title,to:target) }
                        }.disabled(app.desk.restoring != nil)
                    }
                }
                if app.desk.versions.count > visible { LinkButton("显示更多版本","chevron.down") { visible += 10 } }
            }
        }
        Card {
            DescriptionRow(icon:"externaldrive.badge.plus",color:.iris,title:"接收其他 Mac 的备份",caption:Format.compact(app.desk.storage)) {
                LinkButton("打开位置","arrow.up.right") { app.revealFolder(app.desk.storage) }
                Action("更改位置") {
                    app.chooseFolder("选择用来接收备份的目录") { url in
                        app.desk.storage = url; app.defaults.set(url,forKey:"storage.v2");app.applyAccess()
                    }
                }.disabled(!app.desk.activeCopies.isEmpty)
            }
            HStack {
                Hint(text:"只有已获「接收项目备份」授权的 Mac 能写入。请预留保留历史版本所需的磁盘空间。")
                Spacer()
                LinkButton("管理授权","arrow.right") { app.section = .control }
            }
        }
    }

    private func folderTile(icon:String,color:Color,title:String,value:String,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            HStack(spacing:11) {
                SmallIcon(symbol:icon,color:color,size:38)
                VStack(alignment:.leading,spacing:6) {
                    Text(title).font(.system(size:14,weight:.semibold))
                    Text(value).foregroundStyle(Color.muted).font(.system(size:12.5)).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength:2)
                Image(systemName:"chevron.right").font(.caption).foregroundStyle(Color.muted)
            }.padding(14).frame(maxWidth:.infinity,minHeight:76,alignment:.leading)
                .background(Color.inset,in:RoundedRectangle(cornerRadius:12))
        }.buttonStyle(Tap()).help(value)
    }
}

private struct BackupPlanRow:View {
    @EnvironmentObject var app:AppState
    let plan:BackupPlan
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                SmallIcon(symbol:"folder",color:.bridgeBlue)
                VStack(alignment:.leading,spacing:5) {
                    Text(plan.folder.lastPathComponent).lineLimit(1).fontWeight(.semibold)
                    Text("→ "+(plan.device.map(app.displayName) ?? plan.destination.map(Format.compact) ?? "未知"))
                        .font(.caption).foregroundStyle(Color.muted).truncationMode(.middle).lineLimit(1)
                }.help(plan.folder.path)
                Spacer()
                if let last = plan.lastSuccess {
                    Text(last.formatted(date:.numeric,time:.shortened)).font(.caption).foregroundStyle(Color.muted)
                }
                Action("运行","play.fill",.soft) { app.runPlan(plan) }
                Menu {
                    Button("在访达显示源目录") { NSWorkspace.shared.activateFileViewerSelecting([plan.folder]) }
                    Button("移除方案，保留所有版本") {
                        app.desk.plans.removeAll { $0.id == plan.id }; app.saveSetting("plans.v2",app.desk.plans)
                    }
                } label: { Image(systemName:"ellipsis.circle") }.fixedSize()
            }
            if plan.device != nil {
                Toggle("每次重新连接后自动备份 · 至少间隔 10 分钟",isOn:Binding(get:{ plan.automatic },set:{ value in
                    if let i = app.desk.plans.firstIndex(where:{ $0.id == plan.id }) {
                        app.desk.plans[i].automatic = value; app.saveSetting("plans.v2",app.desk.plans)
                    }
                })).font(.system(size:12)).foregroundStyle(Color.muted)
            }
        }
    }
}
private struct SnapshotRow:View {
    @EnvironmentObject var app:AppState
    let item:SnapshotInfo
    var body:some View {
        VStack(alignment:.leading,spacing:7) {
            HStack {
                Text(item.title).fontWeight(.semibold).lineLimit(1)
                Text(item.origin == app.localID ? "→ "+(item.destination == app.localID ? "本机目录":app.displayName(item.destination)):"来自 "+app.displayName(item.origin))
                    .foregroundStyle(Color.muted).lineLimit(1)
                Spacer()
                Text(item.phase.title).font(.system(size:12,weight:.medium))
                    .foregroundStyle(item.phase == .finished ? Color.sea : item.phase.complete ? Color.ochre : Color.accentInk)
                if !item.phase.complete { LinkButton("取消") { app.mesh?.cancelBackup(item.id) } }
            }
            if !item.phase.complete {
                ProgressView(value:item.total == 0 ? 0 : min(1,Double(item.completed)/Double(item.total))).progressViewStyle(.linear)
            }
            Text("\(item.completed) / \(item.total) 项 · 复用 \(item.reused) · 跳过 \(item.skipped) · 已复制 \(Format.bytes(item.sentBytes))")
                .font(.caption).foregroundStyle(Color.muted)
        }
    }
}
