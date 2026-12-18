import AppKit
import SwiftUI
import BridgeCore

struct AIScreen:View {
    @EnvironmentObject var app:AppState
    @ViewLocal private var limit = 8
    var local:Bool { app.desk.chatPeer.isEmpty }
    var selected:String { app.chatTarget }
    var entries:[Answer] { app.desk.answers.filter { $0.peerID == selected } }
    var selectable:[NearbyMac] { app.studioPeers.filter { app.desk.engines[$0.id] != nil } }
    var valid:Bool {
        if local { return app.desk.language.service == .apple ? app.desk.engineIssue == nil : !app.desk.language.model.isEmpty }
        return app.desk.engines[selected] != nil
    }
    var body:some View {
        HStack {
            Picker("工具",selection:$app.desk.useExtract) {
                Text("模型对话").tag(false)
                Text("离线摘要").tag(true)
            }.labelsHidden().pickerStyle(.segmented).frame(width:205)
            Spacer()
            if app.desk.useExtract { Tag(title:"仅在本机执行") }
        }
        if app.desk.useExtract { ExtractPanel() } else { conversation }
    }
    @ViewBuilder var conversation:some View {
        Card(gap:13) {
            HStack(spacing:10) {
                SmallIcon(symbol:"sparkles",color:.iris)
                Text("选择计算设备").font(.system(size:16,weight:.semibold))
                Picker("设备",selection:$app.desk.chatPeer) {
                    Text("本机").tag("")
                    ForEach(selectable) { peer in Text(peer.name).tag(peer.id) }
                    if !local && app.desk.engines[selected] == nil { Text("设备不可用").tag(selected) }
                }.labelsHidden().frame(maxWidth:240)
                Spacer()
                LinkButton("管理授权","arrow.right") { app.section = .control }
            }
            if local { LocalModelPicker() }
            else {
                DescriptionRow(icon:"macmini",color:.sea,title:app.desk.engines[selected] ?? "无法使用对方的模型",
                               caption:"文字与最近几轮对话会通过加密连接传给这台 Mac。模型和推理服务由对方选择。") { EmptyView() }
            }
            if !app.desk.serving.isEmpty {
                Hairline()
                ForEach(app.desk.serving.keys.sorted(by:{ $0.uuidString < $1.uuidString }),id:\.self) { key in
                    if let name = app.desk.serving[key] {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("\(app.displayName(name)) 正在调用本机模型")
                            Spacer()
                            LinkButton("停止") { app.mesh?.cancelAI(key) }
                        }
                    }
                }
            }
        }
        Card(gap:12) {
            SectionHeading(title:"对话",count:entries.count) {
                if !entries.isEmpty {
                    LinkButton("新对话","square.and.pencil") {
                        app.desk.answers.removeAll { $0.peerID == selected }
                        app.desk.prompt = ""
                    }.disabled(entries.contains(where:\.pending))
                }
            }
            ZStack(alignment:.topLeading) {
                if app.desk.prompt.isEmpty {
                    Text("输入问题，或粘贴项目笔记、报错和代码片段…").foregroundStyle(Color.muted).padding(.vertical,11).padding(.horizontal,15)
                }
                TextEditor(text:$app.desk.prompt).font(.system(size:14)).scrollContentBackground(.hidden).frame(minHeight:84,maxHeight:155).padding(9)
            }.background(Color.inset,in:RoundedRectangle(cornerRadius:10))
            HStack(spacing:9) {
                Menu("快捷提示词") {
                    ForEach(["提取待办事项与负责人","总结这段文字，保留关键数据","解释错误原因，并给出修复建议","翻译成简体中文","检查这段代码，按影响列出问题"],id:\.self) { prompt in
                        Button(prompt) { app.desk.prompt = prompt+"\n\n"+app.desk.prompt }
                    }
                }.fixedSize()
                Text("\(app.desk.prompt.utf8.count) / 24576 B").font(.caption.monospacedDigit()).foregroundStyle(Color.muted)
                Spacer()
                if let pending = entries.first(where:\.pending) {
                    ProgressView().controlSize(.small)
                    Action("停止","stop.fill") { app.mesh?.cancelAI(pending.id) }
                } else {
                    Action(local ? "本机生成" : "发送到所选 Mac","arrow.up",.primary) { app.submitPrompt() }
                        .disabled(!valid || app.desk.prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || app.desk.prompt.utf8.count > 24_576)
                        .keyboardShortcut(.return,modifiers:.command)
                }
            }
            Hint(text:"麋鹿闪桥仅在本次运行中保留对话，按设备和模型附上近期上下文。其他 Mac 需在「多机中控」中允许使用本地 AI。",icon:"lock.shield")
        }
        if !entries.isEmpty {
            LazyVStack(alignment:.leading,spacing:12) {
                ForEach(entries.prefix(limit)) { entry in AnswerRow(entry:entry) }
                if entries.count > limit { LinkButton("查看更多","chevron.down") { limit += 8 } }
            }
        }
    }
}

private struct LocalModelPicker:View {
    @EnvironmentObject var app:AppState
    @ViewLocal private var port = ""
    var config:LanguageConfig { app.desk.language }
    var models:[String] { app.desk.modelNames.contains(config.model) ? app.desk.modelNames : [config.model]+app.desk.modelNames }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:12) {
                Picker("本机引擎",selection:Binding(get:{ config.service },set:{ value in
                    port = String(value.port)
                    app.desk.modelNames = []
                    app.changeEngine(.init(service:value,port:value.port))
                    if value == .apple { app.loadModels() }
                })) {
                    ForEach(LanguageBackend.allCases) { service in Text(service.rawValue).tag(service) }
                }.frame(width:258)
                if config.service != .apple {
                    HStack(spacing:3) {
                        Text("127.0.0.1").font(.system(size:12,design:.monospaced)).foregroundStyle(Color.muted)
                        TextField("端口",text:$port).frame(width:66).textFieldStyle(.roundedBorder)
                    }
                }
                Spacer()
                if app.desk.loadingModels { ProgressView().controlSize(.small) }
                Action(config.service == .apple ? "检查状态" : "读取模型","arrow.clockwise",.soft) {
                    if config.service != .apple {
                        guard let value = Int(port),(1024...65535).contains(value) else { app.tell("请输入 1024 到 65535 的端口",warning:true);return }
                        if value != config.port { app.changeEngine(.init(service:config.service,port:value)); app.desk.modelNames = [] }
                    }
                    app.loadModels()
                }.disabled(app.desk.loadingModels)
            }
            if config.service == .apple {
                if app.desk.engineIssue == nil && !app.desk.loadingModels {
                    Hint(text:"Apple 设备端模型已就绪，使用系统提供的语言模型。",icon:"checkmark.circle.fill",color:.sea)
                }
            } else {
                if !config.model.isEmpty || !app.desk.modelNames.isEmpty {
                    Picker("当前模型",selection:Binding(get:{ config.model },set:{ name in
                        var value = config; value.model = name; app.changeEngine(value)
                    })) {
                        ForEach(models,id:\.self) { model in Text(model.isEmpty ? "选择模型":model).tag(model) }
                    }.frame(maxWidth:500)
                }
                Hint(text:"先在本机启动支持 /v1 的服务，再读取模型。麋鹿闪桥只连接本机地址，服务本身可能联网，请选择可信的离线模型。")
            }
            if let issue = app.desk.engineIssue {

                HStack {
                    Hint(text:issue+(config.service == .apple ? "。可切换至本地服务。":""),icon:"exclamationmark.circle",color:.ochre)
                    Spacer()
                    LinkButton("无需模型，试用离线摘要","arrow.right") { app.desk.useExtract = true }
                }
            }
        }.onAppear {
            port = String(config.port)
            if config.service == .apple { app.loadModels() }
        }
    }
}

private struct AnswerRow:View {
    @EnvironmentObject var app:AppState
    let entry:Answer
    var body:some View {
        Card {
            HStack {
                Text(entry.engine).fontWeight(.semibold).lineLimit(1)
                Spacer()
                if !entry.pending { Text(String(format:"%.1f 秒",entry.duration)).font(.caption).foregroundStyle(Color.muted) }
                LinkButton("再次编辑") { app.desk.prompt = entry.question }
                if let output = entry.output { LinkButton("复制回答","doc.on.doc") { app.copy(output) } }
            }
            Text(entry.question).foregroundStyle(Color.muted).lineLimit(5).textSelection(.enabled)
            Hairline()
            if let output = entry.output { Text(output).textSelection(.enabled).lineSpacing(5).fixedSize(horizontal:false,vertical:true) }
            else if let issue = entry.error { Hint(text:issue,icon:"exclamationmark.circle",color:.ochre) }
            else { Hint(text:"模型正在生成内容…",icon:"sparkles",color:.iris) }
        }
    }
}

private struct ExtractPanel:View {
    @EnvironmentObject var app:AppState
    @ViewLocal var count = 5
    var body:some View {
        Card {
            SectionHeading(title:"原文摘录与关键词") {
                Picker("最多摘录",selection:$count) {
                    ForEach([3,5,8,12],id:\.self) { number in Text("\(number) 句").tag(number) }
                }.frame(width:155)
            }
            TextEditor(text:$app.desk.notes).font(.system(size:14)).scrollContentBackground(.hidden)
                .frame(minHeight:125,maxHeight:220).padding(10).background(Color.inset,in:RoundedRectangle(cornerRadius:10))
                .disabled(app.desk.analyzing)
            HStack(spacing:10) {
                Text("\(Format.bytes(Int64(app.desk.notes.utf8.count))) / 1 MB").font(.caption).foregroundStyle(Color.muted)
                Spacer()
                LinkButton("清空") { app.desk.notes = "";app.desk.extract = nil }
                Action("粘贴原文","doc.on.clipboard") {
                    if let value = NSPasteboard.general.string(forType:.string),value.utf8.count <= 1_048_576 {
                        app.desk.notes = value; app.desk.extract = nil
                    } else { app.tell("请复制 1 MB 以内的文字") }
                }
                if app.desk.analyzing { ProgressView().controlSize(.small) }
                Action("提取要点","text.alignleft",.primary) { analyze() }.disabled(app.desk.notes.isEmpty)
            }.disabled(app.desk.analyzing)
            Hint(text:"粘贴笔记或会议记录。使用 macOS 分词、词频和句子重合度摘取原句，并查找含有待办词的句子。无需下载模型。",icon:"lock.shield")
        }
        if let summary = app.desk.extract {
            Card {
                SectionHeading(title:"上次提取 · 共 \(summary.total) 条原句") {
                    LinkButton("复制结果","doc.on.doc") { app.copy(summary.text) }
                }
                Text(summary.text).font(.system(size:14)).lineSpacing(5).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            }
        }
    }
    func analyze() {
        let text = app.desk.notes,n = count
        app.desk.analyzing = true
        Task {
            let result = await Task.detached { Result { try Extract.analyze(text,maxSentences:n) } }.value
            app.desk.analyzing = false
            switch result {
            case .success(let summary):app.desk.extract = summary
            case .failure(let error):app.tell(error.localizedDescription,warning:true)
            }
        }
    }
}
