import SwiftUI
import BridgeCore

private func runtime(_ seconds:TimeInterval) -> String {
    let whole = Int(max(0,seconds))
    if whole < 60 { return String(format:"%.1f 秒",max(0,seconds)) }
    if whole < 3600 { return String(format:"%d 分 %02d 秒",whole/60,whole%60) }
    return String(format:"%d 时 %02d 分",whole/3600,(whole/60)%60)
}

struct ParallelFullScreen:View {
    @EnvironmentObject private var app:AppState
    @ObservedObject var wall:WallController
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                Image(systemName:"rectangle.split.2x2").foregroundStyle(Color.accentInk)
                Text("任务大屏").fontWeight(.bold)
                Text("·  并行进度").foregroundStyle(Color.muted)
                Spacer()
                if !wall.feeds.isEmpty {
                    Action("查看多台设备","display",.normal) { wall.progressTab = false }
                }
                Action("退出全屏","arrow.down.right.and.arrow.up.left",.normal) { wall.toggleFullScreen() }
                    .keyboardShortcut(.escape,modifiers:[])
            }.font(.system(size:18)).padding(.horizontal,32).padding(.top,30).padding(.bottom,16)
            ScrollView {
                ParallelBoard(immersive:true).padding(.horizontal,32).padding(.bottom,30)
                    .frame(maxWidth:1620).frame(maxWidth:.infinity)
            }
        }.font(.system(size:14)).foregroundStyle(Color.ink)
            .background(Color.page).preferredColorScheme(.dark)
    }
}

struct ParallelBoard:View {
    @EnvironmentObject private var app:AppState
    var immersive = false
    @ViewLocal private var confirmStop = false

    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            if let batch = app.desk.parallel {
                headline(batch)
                if let issue = batch.issue {
                    Hint(text:issue,icon:"exclamationmark.triangle.fill",color:.ochre)
                } else if batch.phase == .paused {
                    Hint(text:"已暂停领取新任务，正在处理的部分会正常完成。",icon:"pause.fill")
                } else if batch.blanks > 0 {
                    Hint(text:"有 \(batch.blanks) 页未识别到文字，已保留页码。",icon:"doc.text")
                }
                if !batch.workers.isEmpty {
                    SectionHeading(title:"设备分工",count:batch.workers.count) {
                        Label("重派 \(batch.retries) 次",systemImage:"arrow.triangle.2.circlepath")
                            .font(.system(size:12)).foregroundStyle(Color.muted)
                    }
                    let columns = min(batch.workers.count,immersive ? 3 : batch.workers.count == 4 ? 2 : 3)
                    LazyVGrid(columns:Array(repeating:GridItem(.flexible(minimum:150),spacing:13),count:columns),spacing:13) {
                        ForEach(batch.workers) { worker in
                            WorkerProgress(worker:worker,batch:batch,immersive:immersive)
                        }
                    }
                }
                if let url = batch.output {
                    Card(gap:10,padding:15) {
                        DescriptionRow(icon:"checkmark.circle.fill",color:.sea,title:url.lastPathComponent,caption:Format.compact(url.deletingLastPathComponent())) {
                            Action("显示成品","folder",.soft) { app.revealParallel(url) }
                        }
                    }
                } else if batch.kind == .trial && batch.phase == .finished {
                    trialResult(batch)
                }
                if !batch.failedInputs.isEmpty {
                    DisclosureGroup("未完成的文件 · \(batch.failedInputs.count) 份") {
                        ForEach(batch.failedInputs,id:\.self) { file in
                            Text(file.path).font(.caption).foregroundStyle(Color.muted)
                                .frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
                        }
                    }
                }
                if !immersive && app.desk.draft.history.count > 1 { ParallelHistory(omitCurrent:true) }
            } else {
                Card {
                    DescriptionRow(icon:"cpu",color:.iris,title:"还没有并行任务",caption:"先用内置样图试跑，或选择 PDF、视频、图片和长文。查看进度无需录屏。") {
                        Action("多机算力","arrow.right",.primary) { app.section = .compute }
                    }
                }
            }
        }
    }

    @ViewBuilder private func trialResult(_ batch:ParallelBatch) -> some View {
        if let original = app.desk.draft.comparison,original.total == batch.total,batch.elapsed > 0,original.elapsed > 0 {
            let ratio = original.elapsed / batch.elapsed
            let message = abs(1-ratio) < 0.01 ? "两次用时接近" :
                ratio < 1 ? "本次多机少用 \(String(format:"%.1f",(1-ratio)*100))% 时间" :
                "本次多机多用 \(String(format:"%.1f",(ratio-1)*100))% 时间"
            Card(gap:12) {
                SectionHeading(title:message) { Tag(title:"同一组 \(batch.total) 张样图",color:.accentInk) }
                trialBar("\(original.participating) 台协作",original.elapsed,max(batch.elapsed,original.elapsed),.sea)
                trialBar("仅本机",batch.elapsed,max(batch.elapsed,original.elapsed),.accentInk)
                Hint(text:"包含准备、传输和结果检查。后台负载、文件类型和链路带宽都会影响耗时。",icon:"info.circle")
            }
        } else if batch.participating > 1 {
            Card(gap:10,padding:15) {
                DescriptionRow(icon:"stopwatch",color:.sea,title:"多机协作节省了时间吗？",caption:"只用本机重跑同一组样图，比较两次总用时。") {
                    Action("与本机对比","chart.bar.xaxis",.soft) { app.submitParallel(trial:true,compare:batch) }
                        .disabled(app.desk.draft.submitting)
                }
            }
        } else {
            Hint(text:"已检查缩图尺寸并清理样图。接入更多已授权的 Mac 后可以再次试跑。",icon:"checkmark.circle.fill",color:.sea)
        }
    }
    private func trialBar(_ name:String,_ seconds:Double,_ longest:Double,_ color:Color) -> some View {
        HStack {
            Text(name).frame(width:92,alignment:.leading)
            FractionBar(value:seconds/longest,tint:color).frame(height:8)
            Text(String(format:"%.2f 秒",seconds)).monospacedDigit().frame(width:99,alignment:.trailing)
        }
    }

    private func headline(_ run: ParallelBatch) -> some View {
        let ended = run.phase.ended
        let fraction = run.progress
        let tint:Color = run.issue != nil ? .ochre : run.phase == .finished ? .sea:.accentInk
        return Card(gap:immersive ? 22 : 16,padding:immersive ? 27 : 19) {
            HStack(spacing:11) {
                SmallIcon(symbol:"cpu",color:tint,size:immersive ? 48:38)
                Text(run.kind.title).font(.system(size:immersive ? 24:17,weight:.bold)).lineLimit(1)
                Tag(title:run.phase.rawValue,color:tint)
                Spacer()
                if ended {
                    if !run.failedInputs.isEmpty && !immersive {
                        Action("重试失败项","arrow.clockwise",.soft) { app.submitParallel(retry:run) }
                    }
                    Action("新建任务","plus",.primary) { app.section = .compute }
                } else {
                    if run.phase == .running || run.phase == .paused {
                        let paused = run.phase == .paused
                        Action(paused ? "继续" : "暂停分配",paused ? "play.fill":"pause.fill",.normal) {
                            app.mesh?.pauseParallel(run.id,paused:!paused)
                        }
                    }
                    Action("停止","stop.fill",.destructive) { confirmStop = true }
                        .confirmationDialog("停止整个任务？未交付的分片会被清理，原文件保留。",isPresented:$confirmStop,titleVisibility:.visible) {
                            Button("停止任务",role:.destructive) { app.mesh?.cancelParallel(run.id) }
                            Button("继续处理",role:.cancel) {}
                        }
                }
            }
            HStack(spacing:16) {
                Text("\(Int(fraction*100))%").font(.system(size:immersive ? 43:30,weight:.bold,design:.rounded))
                    .foregroundStyle(tint).monospacedDigit()
                VStack(alignment:.leading,spacing:6) {
                    HStack {
                        Text(run.total == 0 ? "正在检查文件和设备" : "已完成 \(run.completed) / \(run.total) \(run.kind.unit)")
                        Spacer()
                        if run.phase == .assembling {
                            Text(run.kind == .video ? "正在合并画面与原音轨" : "正在检查处理结果")
                        } else if !run.failedInputs.isEmpty { Text("未完成 \(run.failedInputs.count) 份") }
                    }.font(.system(size:immersive ? 16:12,weight:.medium)).foregroundStyle(Color.muted)
                    FractionBar(value:fraction,tint:tint).frame(height:immersive ? 8:6)
                }
            }
            Hairline()
            TimelineView(.periodic(from:run.started,by:ended ? 3600 : 0.5)) { _ in
                HStack(spacing:18) {
                    metric("实际参与","\(run.participating) 台")
                    metric("总用时",runtime(run.elapsed))
                    metric("平均处理速度",run.elapsed < 0.25 || run.completed == 0 ? "计算中" : String(format:"%.2f",run.throughput)+" "+run.kind.unit+"/秒")
                    metric("已完成的跨机传输",Format.bytes(run.transferred))
                }
            }
        }
    }
    private func metric(_ title:String,_ value:String) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(title).font(.system(size:immersive ? 14:11.5)).foregroundStyle(Color.muted)
            Text(value).font(.system(size:immersive ? 23:16,weight:.semibold,design:.rounded)).monospacedDigit()
        }.frame(maxWidth:.infinity,alignment:.leading).lineLimit(1).minimumScaleFactor(0.72)
    }
}

private struct WorkerProgress:View {
    @EnvironmentObject private var app:AppState
    let worker:ParallelWorker
    let batch:ParallelBatch
    let immersive:Bool
    var body:some View {
        let report = app.desk.reports[worker.id]
        let local = worker.id == app.localID
        let color:Color = worker.unavailable ? .ochre : worker.busy ? .accentInk : worker.completed > 0 ? .sea:.muted
        return Card(gap:immersive ? 18:11,padding:immersive ? 20:14) {
            HStack(spacing:8) {
                SmallIcon(symbol:local ? "desktopcomputer":"macmini",color:color,size:immersive ? 40:32)
                VStack(alignment:.leading,spacing:4) {
                    Text(app.nameFor(worker.id)).font(.system(size:immersive ? 18:13.5,weight:.semibold)).lineLimit(1)
                    Text(report?.chip ?? (local ? "本机" : String(worker.id.prefix(8)).uppercased()))
                        .font(.caption).foregroundStyle(Color.muted).lineLimit(1)
                }
                Spacer(minLength:0)
                Dot(color:color)
            }
            HStack(alignment:.firstTextBaseline) {
                Text("\(worker.completed)").font(.system(size:immersive ? 38:26,weight:.bold,design:.rounded)).monospacedDigit()
                Text(batch.kind.unit+"完成").foregroundStyle(Color.muted).font(.system(size:12))
                Spacer()
                if worker.failures > 0 { Tag(title:"失败 \(worker.failures)",color:.ochre).help(worker.lastError ?? "") }
            }
            VStack(alignment:.leading,spacing:7) {
                Text([worker.current,worker.status].compactMap { $0 }.joined(separator:" · "))
                    .font(.system(size:immersive ? 15:12)).foregroundStyle(worker.unavailable ? Color.ochre:Color.muted)
                    .lineLimit(1).truncationMode(.middle).help(worker.lastError ?? worker.current ?? worker.status)
                if worker.busy && batch.kind.usesAI { ProgressView().progressViewStyle(.linear) }
                else {
                    FractionBar(value:worker.busy ? worker.progress : batch.phase.ended && worker.completed > 0 ? 1:0,tint:color)
                        .frame(height:immersive ? 6:4)
                }
            }
            if immersive {
                HStack {
                    Text(local ? "本机处理" : Format.bytes(worker.sent+worker.received)+" 已传输")
                    Spacer()
                    if let cpu = report?.cpu { Text("CPU \(Int(cpu*100))%") }
                }.font(.system(size:12)).foregroundStyle(Color.muted)
            }
        }
    }
}

private struct FractionBar:View {
    let value:Double
    let tint:Color
    var body:some View {
        GeometryReader { space in
            Capsule().fill(Color.muted.opacity(0.17))
                .overlay(alignment:.leading) {
                    Capsule().fill(tint).frame(width:space.size.width * CGFloat(min(1,max(0,value))))
                }
        }.accessibilityElement().accessibilityLabel("进度").accessibilityValue(value.formatted(.percent))
    }
}

struct ParallelHistory:View {
    @EnvironmentObject private var app:AppState
    var omitCurrent = false
    var body:some View {
        Card(gap:12) {
            SectionHeading(title:"本次运行记录") {
                LinkButton("清除记录") {
                    app.desk.draft.history.removeAll()
                    app.desk.draft.comparison = nil
                    if !app.desk.parallelBusy { app.desk.parallel = nil }
                }
            }
            ForEach(app.desk.draft.history.filter { !omitCurrent || $0.id != app.desk.parallel?.id }) { batch in
                HStack(spacing:12) {
                    Text(batch.kind.title).fontWeight(.medium).lineLimit(1)
                    Tag(title:batch.phase.rawValue,color:batch.phase == .finished ? .sea:.ochre)
                    Text("\(batch.completed) \(batch.kind.unit) · \(batch.participating) 台 · "+runtime(batch.elapsed))
                        .font(.system(size:12)).foregroundStyle(Color.muted)
                    Spacer()
                    if batch.id == app.desk.parallel?.id && app.section != .wall {
                        LinkButton("详情") { app.showParallelBoard() }
                    }
                    if let url = batch.output {
                        LinkButton("显示成品","folder") { app.revealParallel(url) }
                    }
                }
            }
        }
    }
}
