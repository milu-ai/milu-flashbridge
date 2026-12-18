import SwiftUI
import BridgeCore
import UniformTypeIdentifiers

private enum ParallelChoice: String, CaseIterable {
    case pdf = "扫描 PDF", movie = "长视频", batch = "批量素材", text = "长文 AI"
    var icon: String {
        switch self {
        case .pdf:return "doc.text.viewfinder"
        case .movie:return "film"
        case .batch:return "photo.stack"
        case .text:return "sparkles"
        }
    }
    var color:Color {
        switch self {
        case .pdf:return .bridgeBlue
        case .movie:return .iris
        case .batch:return .sea
        case .text:return .ochre
        }
    }
    var subtitle:String {
        switch self {
        case .pdf:return "按页识别文字"
        case .movie:return "分段转码合片"
        case .batch:return "图片和视频"
        case .text:return "摘要与翻译"
        }
    }
    var task: ParallelTask {
        switch self {
        case .pdf:return .pdf
        case .movie:return .video
        case .batch:return .media(.preview)
        case .text:return .summary
        }
    }
    func matches(_ kind:ParallelTask) -> Bool {
        if kind.usesAI { return self == .text }
        if kind.isBatch { return self == .batch }
        return task == kind
    }
}

private struct UnitRequest:Equatable {
    let files:[URL]
    let kind:ParallelTask
    let workers:Int
}

struct ParallelScreen:View {
    @EnvironmentObject private var app:AppState
    @ViewLocal private var over = false
    @ViewLocal private var estimate:Int?
    @ViewLocal private var issue:String?
    @ViewLocal private var expanded = false
    private var draft:ParallelDraft { app.desk.draft }
    private var kind:ParallelTask { draft.kind }
    private var workers:[String] { app.parallelWorkers(kind) }
    private var request:UnitRequest { .init(files:draft.files,kind:kind,workers:workers.count) }
    private var busy:Bool { app.desk.parallelBusy || draft.submitting }
    private var hint:String {
        switch kind {
        case .trial:return ""
        case .video:return "MOV、MP4 或 M4V · 输出 H.264 MOV，保留原音轨"
        case .pdf:return "中英文识别 · 按页合成一份 TXT，最多 1500 页"
        case .media(let recipe):return recipe.title+" · 最多 500 份，自动汇集到新文件夹"
        case .summary,.translation:return "UTF-8 的 TXT 或 Markdown · 每次一篇，最多 1 MiB"
        }
    }

    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            header
            Card(gap:14) {
                HStack(spacing:10) {
                    ForEach(ParallelChoice.allCases,id:\.rawValue) { choice in choiceButton(choice) }
                }
                options
                dropZone
                if let issue { Hint(text:issue,icon:"exclamationmark.triangle",color:.ochre) }
                else if estimate == 1 && workers.count > 1 {
                    Hint(text:kind.isBatch ? "这一批只有一个文件。添加更多文件，或选「长视频」分段处理。" : "这份素材只有一个处理单元，将由一台 Mac 完成。")
                }
                HStack(spacing:12) {
                    Image(systemName:"folder").foregroundStyle(Color.muted)
                    Text("成品").foregroundStyle(Color.muted)
                    LinkButton(Format.compact(app.desk.output),"chevron.down") {
                        app.chooseFolder("选择成品目录") { folder in
                            app.desk.output = folder
                            app.defaults.set(folder,forKey:"output.v2")
                        }
                    }.lineLimit(1).truncationMode(.middle).help(app.desk.output.path)
                    Spacer(minLength:5)
                    if let estimate,estimate > 0 {
                        Text("\(estimate) \(kind.unit) · 最多 \(min(estimate,workers.count)) 台").foregroundStyle(Color.muted)
                    }
                    if busy {
                        Action("查看进度","chart.bar",.primary) { app.showParallelBoard() }
                    } else {
                        Action("开始处理","play.fill",.primary) { app.submitParallel() }
                            .disabled((estimate ?? 0) == 0 || workers.isEmpty || issue != nil)
                    }
                }
            }
            devices
            if !draft.history.isEmpty { ParallelHistory() }
            Hint(text:"雷雳网桥负责传输分片。计算量较大时更容易节省时间，小文件可能在本机更快。原文件保持不变。",icon:"bolt.fill")
        }.task(id:request) {
            let spec = request
            estimate = nil
            issue = nil
            guard !spec.files.isEmpty else { return }
            do {
                let value = try await spec.kind.units(spec.files,workers:spec.workers)
                if !Task.isCancelled { estimate = value }
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }
    private var header:some View {
        let trial = app.parallelWorkers(.trial)
        let count = trial.count
        return HStack(spacing:16) {
            Image(systemName:"cpu").font(.system(size:27,weight:.medium))
                .frame(width:52,height:52).background(.white.opacity(0.14),in:RoundedRectangle(cornerRadius:15))
            VStack(alignment:.leading,spacing:6) {
                Text(busy ? "多机算力正在工作" : count > 1 && !kind.usesAI ? "\(count) 台 Mac 可以一起处理" : "让多台 Mac 一起处理任务")
                    .font(.system(size:19,weight:.bold))
                Text(busy ? "在任务大屏查看每台设备的分工、耗时和成品。" : "用内置 4K 样图试跑，自动分工，可与本机用时对比。")
                    .font(.system(size:12.5)).foregroundStyle(.white.opacity(0.83))
            }
            Spacer(minLength:4)
            if busy {
                Action("任务大屏","rectangle.split.2x2",.onDark) { app.showParallelBoard() }
            } else {
                Action("一键试跑","bolt.fill",.onDark) { app.submitParallel(trial:true) }
                    .disabled(count == 0).help("使用已勾选且支持媒体处理的 \(count) 台 Mac")
            }
        }.padding(.horizontal,21).padding(.vertical,18).foregroundStyle(.white)
            .background(LinearGradient(colors:[Color(rgb:0x13295D),Color(rgb:0x214CB2),Color(rgb:0x3E75E3)],
                                       startPoint:.leading,endPoint:.trailing),in:RoundedRectangle(cornerRadius:17))
    }
    private func choiceButton(_ choice:ParallelChoice) -> some View {
        let selected = choice.matches(kind)
        return Button { if !selected { app.desk.draft.choose(choice.task) } } label:{
            HStack(spacing:10) {
                Image(systemName:choice.icon).font(.system(size:20,weight:.medium))
                    .foregroundStyle(choice.color).frame(width:26)
                VStack(alignment:.leading,spacing:4) {
                    Text(choice.rawValue).font(.system(size:14,weight:.semibold))
                    Text(choice.subtitle).font(.system(size:11.5)).foregroundStyle(Color.muted)
                }.lineLimit(1)
            }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,13).padding(.horizontal,12)
                .background(selected ? Color.bridgeBlue.opacity(0.08) : Color.inset,in:RoundedRectangle(cornerRadius:11))
                .overlay { if selected { RoundedRectangle(cornerRadius:11).strokeBorder(Color.bridgeBlue,lineWidth:1.5) } }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected:[])
    }

    @ViewBuilder private var options:some View {
        if case .media(let recipe) = kind {
            HStack {
                Picker("批量处理",selection:Binding(get:{ recipe },set:{ app.desk.draft.choose(.media($0)) })) {
                    ForEach(["照片","视觉 AI","视频"],id:\.self) { group in
                        Section(group) {
                            ForEach(MediaRecipe.allCases.filter { $0.category == group }) { Text($0.title).tag($0) }
                        }
                    }
                }.frame(width:265)
                Spacer()
                LinkButton("打开媒体工坊","arrow.up.right") { app.section = .studio }
            }
        } else if kind.usesAI {
            HStack {
                Picker("文字任务",selection:Binding(get:{kind},set:{app.desk.draft.choose($0)})) {
                    Text("分段摘要").tag(ParallelTask.summary)
                    Text("译成中文").tag(ParallelTask.translation)
                }.pickerStyle(.segmented).frame(width:245)
                Text("用各机的模型独立处理，结果请复核。").font(.caption).foregroundStyle(Color.muted)
                Spacer()
                LinkButton("配置模型","arrow.up.right") { app.section = .ai }
            }
        }
    }

    private var dropZone:some View {
        let count = draft.files.count
        let title = count == 0 ? (kind.isBatch ? "将素材拖到这里" : "将文件拖到这里") :
            count == 1 ? draft.files[0].lastPathComponent : "已选 \(count) 份素材"
        return VStack(alignment:.leading,spacing:10) {
            HStack(spacing:13) {
                Image(systemName:count == 0 ? "square.and.arrow.down" : "doc.badge.checkmark")
                    .font(.system(size:23)).foregroundStyle(count == 0 ? Color.accentInk:.sea)
                VStack(alignment:.leading,spacing:5) {
                    Text(title).font(.system(size:14,weight:.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(hint).font(.system(size:12)).foregroundStyle(Color.muted)
                }
                Spacer()
                if count > 1 { LinkButton(expanded ? "收起" : "清单") { expanded.toggle() } }
                if count > 0 { LinkButton("清空") { app.desk.draft.files.removeAll() } }
                Action(count == 0 ? "选择文件" : kind.isBatch ? "添加" : "更换","plus",.soft) { app.chooseParallelFiles() }
            }
            if expanded && count > 1 {
                ScrollView {
                    LazyVStack(spacing:8) {
                        ForEach(draft.files,id:\.self) { file in
                            HStack {
                                Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle).help(file.path)
                                Spacer()
                                Button { app.desk.draft.files.removeAll { $0 == file } } label:{
                                    Image(systemName:"minus.circle")
                                }.buttonStyle(.plain).accessibilityLabel("移除 "+file.lastPathComponent)
                            }
                        }
                    }
                }.frame(maxHeight:132)
            }
        }.padding(.horizontal,17).padding(.vertical,18)
            .background((over ? Color.bridgeBlue.opacity(0.09) : Color.surface),in:RoundedRectangle(cornerRadius:12))
            .overlay { RoundedRectangle(cornerRadius:12).strokeBorder(over ? Color.bridgeBlue:Color.muted.opacity(0.42),
                                                                      style:StrokeStyle(lineWidth:1,dash:[5,4])) }
            .dropDestination(for:URL.self,action:{ files,_ in
                app.addParallelFiles(files)
                return !files.isEmpty
            },isTargeted:{ over = $0 })
    }

    private var devices:some View {
        Card(gap:12) {
            SectionHeading(title:"参与设备",count:workers.count) {
                if !draft.excluded.isEmpty { LinkButton("自动选择") { app.desk.draft.excluded.removeAll() } }
                LinkButton("授权中心","arrow.right") { app.section = .access }
            }
            ForEach(app.parallelCandidates,id:\.self) { id in worker(id) }
            if workers.isEmpty {
                Hint(text:kind.usesAI ? "请在至少一台 Mac 上配置本地模型，或切换到文档识别等任务。" : "请勾选至少一台可用设备。",color:.ochre)
            } else if app.paired.isEmpty {
                Hint(text:"现在可以用本机试跑。连接并配对后，在工作机的「授权中心」找到这台 Mac，点「仅开算力」。",icon:"cable.connector")
            } else {
                Hint(text:"空闲设备自动领取下一份。断线会改派给本次勾选的其他设备，无需接入工作机屏幕。",icon:"bolt.fill")
            }
        }
    }
    private func worker(_ id:String) -> some View {
        let problem = app.workerIssue(id,for:kind)
        let report = app.desk.reports[id]
        let selected = problem == nil && !draft.excluded.contains(id)
        return HStack(spacing:12) {
            Toggle("",isOn:Binding(get:{ selected },set:{ enabled in
                if enabled { app.desk.draft.excluded.remove(id) } else { app.desk.draft.excluded.insert(id) }
            })).labelsHidden().toggleStyle(.checkbox).disabled(problem != nil).accessibilityLabel("使用 "+app.nameFor(id))
            Image(systemName:id == app.localID ? "desktopcomputer" : "macmini").foregroundStyle(Color.muted)
            Text(app.nameFor(id)).fontWeight(.medium).lineLimit(1)
            if id != app.localID { Text(String(id.prefix(8)).uppercased()).font(.system(size:10,design:.monospaced)).foregroundStyle(Color.muted) }
            Spacer()
            if problem == nil, kind.usesAI {
                Text(id == app.localID ? app.desk.language.label:app.desk.engines[id] ?? "远端模型")
                    .font(.caption).foregroundStyle(Color.muted).lineLimit(1)
            } else if let report {
                Text(report.chip).font(.caption).foregroundStyle(Color.muted).lineLimit(1)
                if let usage = report.cpu { Text("CPU \(Int(usage*100))%").font(.caption).monospacedDigit().foregroundStyle(Color.muted) }
            }
            Tag(title:problem ?? (selected ? "已加入" : "已排除"),color:problem != nil ? .ochre : selected ? .sea:.muted)
        }
    }
}
