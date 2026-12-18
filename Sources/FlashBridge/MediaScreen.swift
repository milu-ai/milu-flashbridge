import SwiftUI
import AppKit
import BridgeCore

struct MediaScreen:View {
    @EnvironmentObject var app:AppState
    @ViewLocal private var focus = false
    @ViewLocal private var expand = false
    @ViewLocal private var count = 12
    var recipe:MediaRecipe { app.desk.recipe }
    var compatible:Int { app.desk.staged.filter { recipe.accepts($0.lastPathComponent) }.count }
    var finished:[MediaJob] { app.desk.jobs.filter { $0.phase.complete } }
    var body:some View {
        Card(gap:15) {
            HStack(spacing:12) {
                SmallIcon(symbol:"film.stack",color:.iris)
                Text("批量处理").font(.system(size:16,weight:.semibold))
                Spacer()
                Picker("类型",selection:Binding(get:{ recipe.category },set:{ value in
                    app.desk.recipe = value == "视频" ? .proxy : value == "照片" ? .jpeg : .ocr
                })) {
                    ForEach(["视频","照片","视觉 AI"],id:\.self) { Text($0).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width:213)
                Picker("预设",selection:$app.desk.recipe) {
                    ForEach(MediaRecipe.allCases.filter { $0.category == recipe.category }) { item in Text(item.title).tag(item) }
                }.labelsHidden().frame(width:183)
            }
            Hint(text:recipe.detail,icon:"wand.and.stars")
            HStack(spacing:14) {
                Image(systemName:recipe.category == "视频" ? "video.badge.plus":"photo.badge.plus")
                    .font(.system(size:28,weight:.medium)).foregroundStyle(Color.iris)
                VStack(alignment:.leading,spacing:5) {
                    Text(app.desk.staged.isEmpty ? "拖入素材，或从访达添加" : "已添加 \(app.desk.staged.count) 项 · 适用 \(compatible) 项")
                        .font(.system(size:14,weight:.semibold))
                    Text(recipe.category == "视频" ? "MOV、MP4、M4V 等 · 最多 500 项":"JPEG、PNG、HEIC、TIFF 等 · 最多 500 项")
                        .font(.system(size:12.5)).foregroundStyle(Color.muted)
                }
                Spacer()
                if !app.desk.staged.isEmpty { LinkButton("清空") { app.desk.staged = [] } }
                Action("添加素材","plus",.soft) { app.pickMedia() }
            }.padding(20).frame(maxWidth:.infinity,minHeight:94)
                .background(Color.iris.opacity(focus ? 0.12:0.045),in:RoundedRectangle(cornerRadius:12))
                .overlay { RoundedRectangle(cornerRadius:12).strokeBorder(Color.iris.opacity(focus ? 0.8:0.4),style:StrokeStyle(lineWidth:1,dash:[5,4])) }
                .dropDestination(for:URL.self) { urls,_ in
                    guard !urls.isEmpty else { return false }
                    app.addMedia(urls);return true
                } isTargeted:{ value in focus = value }
            if !app.desk.staged.isEmpty {
                DisclosureGroup("查看已选素材",isExpanded:$expand) {
                    ScrollView {
                        LazyVStack(spacing:8) {
                            ForEach(app.desk.staged,id:\.self) { url in
                                HStack {
                                    Image(systemName:"doc")
                                    Text(url.lastPathComponent).lineLimit(1).help(url.path)
                                    Spacer()
                                    if !recipe.accepts(url.lastPathComponent) { Tag(title:"本次跳过",color:.ochre) }
                                    LinkButton("移除") { app.desk.staged.removeAll { $0 == url } }
                                }.padding(.trailing,10)
                            }
                        }
                    }.frame(maxHeight:155)
                }
            }
            Hairline()
            WorkerPicker()
            HStack(spacing:9) {
                Image(systemName:"folder").foregroundStyle(Color.muted)
                Text(Format.compact(app.desk.output)).lineLimit(1).truncationMode(.middle).help(app.desk.output.path)
                LinkButton("更改") {
                    app.chooseFolder("选择成品目录") { url in
                        app.desk.output = url; app.defaults.set(url,forKey:"output.v2")
                    }
                }
                LinkButton("打开","arrow.up.right") { app.revealFolder(app.desk.output) }
                Spacer()
                Action(compatible == 0 ? "开始处理" : "开始处理 \(compatible) 项","play.fill",.primary) {
                    app.dispatchMedia()
                }.disabled(compatible == 0 || app.availableWorkers.isEmpty)
            }
        }
        Card {
            SectionHeading(title:"计算队列",count:app.desk.activeJobs.count) {
                if !finished.isEmpty {
                    Text("成功 \(finished.filter { $0.phase == .finished }.count) · 未完成 \(finished.filter { $0.phase != .finished }.count)")
                        .font(.caption).foregroundStyle(Color.muted)
                    LinkButton("清除记录") { app.desk.jobs.removeAll { $0.phase.complete } }
                }
                if !app.desk.activeJobs.isEmpty {
                    LinkButton("停止全部") { app.desk.activeJobs.forEach { app.mesh?.cancelJob($0.id) } }
                }
            }
            if app.desk.jobs.isEmpty {
                DescriptionRow(icon:"square.stack.3d.up",color:.iris,title:"分配素材到空闲设备",caption:"每台 Mac 同时处理一份素材，完成后领取下一份。成品自动回到发起端，同名文件会另存，原件保留。") { EmptyView() }
            } else {
                let work = app.desk.activeJobs.filter { $0.phase != .queued } + app.desk.activeJobs.filter { $0.phase == .queued } + finished
                LazyVStack(spacing:14) { ForEach(work.prefix(count)) { item in MediaRow(item:item) } }
                if work.count > count { LinkButton("查看更多","chevron.down") { count += 20 } }
            }
        }
    }
}

private struct WorkerPicker:View {
    @EnvironmentObject var app:AppState
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("处理设备").font(.system(size:14,weight:.semibold))
                Tag(title:"已选 \(app.availableWorkers.count) 台",color:.iris)
                Spacer()
                LinkButton("管理授权","arrow.right") { app.section = .control }
            }
            HStack {
                Toggle("本机",isOn:$app.desk.localWorker)
                Text(app.desk.reports[app.localID]?.chip ?? app.model).font(.caption).foregroundStyle(Color.muted)
                Spacer()
                if app.studioPeers.isEmpty {
                    Text("连接其他 Mac 后，可在这里选择更多设备").font(.system(size:12)).foregroundStyle(Color.muted)
                }
            }
            ForEach(app.studioPeers) { peer in
                let allowed = app.desk.permitted[peer.id]?.compute == true
                HStack {
                    Toggle(peer.name,isOn:Binding(get:{ app.desk.workers.contains(peer.id) },set:{ value in
                        if value { app.desk.workers.insert(peer.id) } else { app.desk.workers.remove(peer.id) }
                    })).disabled(!allowed)
                    Spacer()
                    if let report = app.desk.reports[peer.id] {
                        Text(report.chip+" · \(report.runningJobs) 项任务").foregroundStyle(Color.muted).font(.caption)
                    }
                    Tag(title:allowed ? "已授权" : "请对方启用分担媒体任务",color:allowed ? .sea:.ochre)
                }
            }
        }
    }
}

private struct MediaRow:View {
    @EnvironmentObject var app:AppState
    let item:MediaJob
    var worker:String {
        if item.assisting { return "协助 "+app.nameFor(item.origin) }
        return item.worker.map(app.nameFor) ?? "等待分配"
    }
    var body:some View {
        HStack(spacing:11) {
            SmallIcon(symbol:item.recipe.category == "视频" ? "film":"photo",color:.iris)
            VStack(alignment:.leading,spacing:5) {
                HStack {
                    Text(item.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength:5)
                    Text(item.phase.title).font(.system(size:12,weight:.medium)).lineLimit(2)
                        .foregroundStyle(item.phase == .finished ? Color.sea:item.phase.complete ? Color.ochre : Color.accentInk)
                }
                if !item.phase.complete { ProgressView(value:item.progress).progressViewStyle(.linear) }
                Text(item.recipe.title+" · "+worker+" · "+Format.bytes(item.size)+(item.resultSize.map { " → "+Format.bytes($0) } ?? ""))
                    .lineLimit(1).font(.system(size:12)).foregroundStyle(Color.muted)
            }
            if let file = item.output {
                LinkButton("显示成品","arrow.up.right") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            } else if !item.phase.complete {
                LinkButton("取消") { app.mesh?.cancelJob(item.id) }
            } else if !item.assisting,let url = item.file {
                LinkButton("重新处理") { app.dispatchMedia(files:[url],recipe:item.recipe) }
            }
        }
    }
}
