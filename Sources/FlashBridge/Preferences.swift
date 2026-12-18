import SwiftUI
import BridgeCore
import ServiceManagement

struct Preferences: View {
    @EnvironmentObject var app: AppState
    @ViewLocal private var local = ""
    var body: some View {
        Card(gap:17) {
            SectionHeading(title:"本机与外观") {
                LinkButton("关于麋鹿闪桥","info.circle") { app.panel = .help }
            }
            DescriptionRow(icon:"desktopcomputer",title:"本机显示名称",caption:"仅用于麋鹿闪桥。修改后需要重连。") {
                HStack {
                    TextField("名称",text:$local).frame(maxWidth:195).textFieldStyle(.roundedBorder)
                    Action("保存",nil,.soft) { app.setName(local); local = app.machineName }
                        .disabled(local == app.machineName || local.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || app.sending || app.state != .off)
                }
            }
            DescriptionRow(icon:"circle.lefthalf.filled",color:.iris,title:"外观",caption:"选择应用的浅色或深色显示。") {
                Picker("外观",selection:$app.theme) {
                    Text("跟随系统").tag("system")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }.labelsHidden().pickerStyle(.segmented).frame(width:220).onChange(of:app.theme) { app.savePreferences() }
            }
            setting("menubar.rectangle","显示菜单栏图标","在菜单栏查看连接数，快速发送文件或停止共享。",$app.menuVisible)
            DescriptionRow(icon:"power",color:.muted,title:"登录时启动",caption:"登录 Mac 后自动打开麋鹿闪桥。建议先放入「应用程序」。") {
                Toggle("登录时启动",isOn:Binding(get:{app.launchedAtLogin},set:{app.toggleLogin($0)})).labelsHidden().toggleStyle(.switch)
            }
        }.onAppear { local = app.machineName }
        Card(gap:17) {
            SectionHeading(title:"发现与传输") {
                LinkButton(app.paused ? "恢复连接" : "暂停连接",app.paused ? "play" : "pause") { app.togglePause() }.disabled(app.sending || app.state != .off)
            }
            setting("dot.radiowaves.left.and.right","自动发现","仅在雷雳网桥上寻找设备。关闭后仍可手动连接。",$app.autoDiscover)
                .disabled(app.sending || app.state != .off)
            setting("moon.zzz","任务期间保持唤醒","传输文件或共享网络时防止空闲睡眠，合盖或手动睡眠仍会断开。",$app.awake)
            DescriptionRow(icon:"tray.and.arrow.down",color:.muted,title:"自动收件与设备授权",caption:"按设备选择自动收件、键鼠、监看、网络及其他权限。") {
                Action("授权中心","lock.shield",.soft) { app.section = .access }
            }
            DescriptionRow(icon:"folder",color:.sea,title:"收件箱",caption:Format.compact(app.receiveDirectory)) {
                HStack {
                    Action("打开","folder") { app.openInbox() }
                    Action("更改…") { app.chooseInbox() }
                }
            }
        }
        Card {
            SectionHeading(title:"已配对设备",count:app.trusted.count) { EmptyView() }
            if app.trusted.isEmpty { Hint(text:"双方核对配对码后，麋鹿闪桥会在这里保存设备指纹。") }
            ForEach(app.trusted.keys.sorted(),id:\.self) { id in
                DescriptionRow(icon:"lock.shield",color:.sea,title:app.displayName(id),caption:String(id.prefix(24)).uppercased()) {
                    Action("取消配对",nil,.destructive) { app.panel = .confirmForget(id) }
                }
            }
        }
        Hint(text:"文字和传输记录仅保留在本次运行中。退出后已保存的文件仍留在收件箱。")
    }
    private func setting(_ icon:String,_ title:String,_ caption:String,_ binding:Binding<Bool>) -> some View {
        DescriptionRow(icon:icon,color:.muted,title:title,caption:caption) {
            Toggle(title,isOn:binding).labelsHidden().toggleStyle(.switch)
                .onChange(of:binding.wrappedValue) { app.savePreferences() }
        }
    }
}

struct PanelView: View {
    let panel: Panel
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    @ViewLocal var remote = ""
    @ViewLocal var copied = false
    @ViewLocal private var master = false
    var body: some View {
        VStack(alignment:.leading,spacing:19) {
            switch panel {
            case .grant(let id):
                title("本机授权","lock.shield")
                ScrollView { AccessControls(peer:id) }.frame(height:414)
                footer {
                    Action("撤销此设备授权",nil,.destructive) { app.revokeDevice(id);dismiss() }
                    Action("完成",nil,.primary) { dismiss() }
                }
            case .networkAccess:
                title("允许哪些设备上网","globe")
                NetworkAccessPicker()
            case .guide: guide
            case .code(let peer): pair(peer)
            case .manual: manual
            case .address:
                title("本机连接信息","desktopcomputer")
                KeyValue(key:"显示名称",value:app.machineName)
                KeyValue(key:"本机型号",value:app.model)
                KeyValue(key:"设备指纹",value:String(app.localID.prefix(24)).uppercased(),mono:true)
                addressBlock
                footer { Action("完成",nil,.primary) { dismiss() } }
            case .confirmForget(let id):
                title("移除 \(app.displayName(id))？","person.crop.circle.badge.minus")
                Text("当前连接和传输会停止，下次需要重新核对配对码。已经保存的文件会保留。").lineSpacing(4)
                footer {
                    Action("取消") { dismiss() }
                    Action("确认移除",nil,.destructive) { app.mesh?.forget(id); dismiss() }
                }
            case .help:
                HStack(spacing:14) {
                    AppIcon(side:68)
                    VStack(alignment:.leading,spacing:5) {
                        Text("麋鹿闪桥  Milu FlashBridge").font(.title2.bold())
                        Text("版本 \(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "2.4.0")\n\(Bundle.main.object(forInfoDictionaryKey:"MiluPrerelease") as? String ?? "")  ·  macOS 14+").foregroundStyle(Color.muted)
                    }
                }
                Text("多台 Mac 通过雷雳线一键网络共享。支持多机算力、任务大屏与控制、键鼠漫游、文件互传、备份、媒体处理、本地 AI 与开发预览。").lineSpacing(4)
                Link("MIT 开源 · milu-ai/milu-flashbridge",destination:URL(string:"https://github.com/milu-ai/milu-flashbridge")!)
                Hint(text:"麋鹿闪桥无需云端账户，设备密钥保存在本机。第三方模型或开发服务如何处理内容取决于该服务。")
                footer { Action("完成",nil,.primary) { dismiss() } }
            case .networkInfo:
                title("网络共享如何工作","globe")
                item("1","在有网的 Mac 上共享","麋鹿闪桥在雷雳网桥上添加临时 IPv4 地址。配对设备申请入网时，主机会启用 IP 转发，并为获分配的地址加载独立的 PF 转换规则。")
                item("2","在其他 Mac 上接入","通过加密连接接收网关和 DNS。客户机为 IPv4 添加两条临时路由，已有的更具体路由和 IPv6 仍可能走原网络。")
                item("3","停止时撤销","退出、断线或停止共享会触发清理。无需关闭 Wi-Fi。若遇到 VPN、企业网络策略或代理冲突，请保留原配置。")
                Hint(text:"只在可信的物理连接中使用。互联网数据走普通 IP 转发，主机可能看到未加密的内容。请注意使用 HTTPS。",icon:"lock.shield")
                footer { Action("知道了",nil,.primary) { dismiss() } }
            }
        }.padding(28).frame(width:512).foregroundStyle(Color.ink).background(Color.page).tint(.bridgeBlue)
        .onExitCommand { dismiss() }
    }

    private var guide: some View {
        Group {
            title("连接多台 Mac","cable.connector")
            HStack(spacing:9) {
                diagramNode("laptopcomputer","Mac B")
                line
                diagramNode("desktopcomputer","Mac A · 有网")
                line
                diagramNode("laptopcomputer","Mac C")
            }.padding(.horizontal,17).padding(.vertical,15).background(Color.inset,in:RoundedRectangle(cornerRadius:12))
            item("1","使用真正的雷雳数据线","用雷雳 3 / 4 / 5 数据线将其他 Mac 分别接到 A，不要首尾相接形成环路。普通 USB-C 充电线无法替代。")
            item("2","打开麋鹿闪桥并核对配对码","每台 Mac 都打开麋鹿闪桥，允许本地网络、传入连接和配件连接。点击配对，在两端核对相同的六位数字。")
            item("3","一键网络共享","在 A 点「共享本机网络」并选择设备，其他 Mac 各自点「一键上网」。可启用助手待命和自动重连。")
            item("4","任务大屏","在工作机的授权中心将 A 设为主控并检查系统权限。回到 A 点「全部接入」，可全屏监看，点击已授权的画面即可控制。")
            item("5","多机算力","工作机可选「仅开算力」。在 A 点「一键试跑」，再选素材开始处理。进度可在任务大屏全屏查看。")
            Hint(text:"授权中心支持逐项调整和一键撤销。关闭窗口后仍会继续处理任务。",icon:"lock.shield")
            footer {
                LinkButton("完整使用说明","arrow.up.right") { app.openManual() }
                Action("连接诊断","waveform.path.ecg") { dismiss(); app.section = .diagnostics }
                Action("知道了",nil,.primary) { dismiss() }
            }
        }
    }
    private func pair(_ peer:NearbyMac) -> some View {
        let confirmed = app.peers.first { $0.id == peer.id }?.confirmedHere == true
        return Group {
            title("与 \(peer.name) 配对","lock.shield")
            Text("请在两台 Mac 上确认名称与下方数字完全相同。如果数字不一致，请立即取消。").lineSpacing(4)
            Text(String(peer.verificationCode.prefix(3)) + " " + String(peer.verificationCode.suffix(3)))
                .font(.system(size:41,weight:.semibold,design:.monospaced)).tracking(4)
                .foregroundStyle(Color.accentInk).frame(maxWidth:.infinity).padding(20)
                .background(Color.bridgeBlue.opacity(0.08),in:RoundedRectangle(cornerRadius:14))
            if confirmed { Hint(text:"已在本机确认，等待另一台 Mac 确认。") }
            else {
                Toggle("同时将对方设为本机的长期主控",isOn:$master).disabled(!app.mayGrant || app.access.restricted)
                Hint(text:master ? "允许对方查看并操作本机桌面、漫游键鼠、查看状态、响铃和保持唤醒、自动收件、备份、处理媒体和使用 AI。请仅用于自己的可信设备。" : "默认仅配对。首次设置无人值守工作机时，可勾选上方选项。")
            }
            footer {
                Action("取消配对",nil,.destructive) { app.mesh?.forget(peer.id); dismiss() }
                if confirmed { Action("等待对方确认") { dismiss() } }
                else { Action("数字一致，确认配对","checkmark",.primary) {
                    if master && app.mayGrant && !app.access.restricted { app.pendingWorkstation[peer.id] = peer.verificationCode }
                    app.mesh?.confirm(id:peer.id,code:peer.verificationCode)
                } }
            }
        }
    }
    private var manual: some View {
        Group {
            title("手动连接","link")
            addressBlock
            Hairline()
            Text("对方的连接地址").fontWeight(.semibold)
            TextField("[fe80::…]:端口号",text:$remote).textFieldStyle(.roundedBorder).controlSize(.large)
            Hint(text:"只需一端粘贴另一台 Mac 的完整地址。地址可在对方麋鹿闪桥左下角的本机信息中复制。")
            footer {
                Action("取消") { dismiss() }
                if app.address == nil {
                    Action("检查连接","waveform.path.ecg",.primary) { dismiss(); app.section = .diagnostics }
                } else {
                    Action("连接","link",.primary) { app.mesh?.connect(address:remote); dismiss() }.disabled(remote.isEmpty)
                }
            }
        }
    }
    private var addressBlock: some View {
        VStack(alignment:.leading,spacing:9) {
            Text("本机连接地址").fontWeight(.semibold)
            if let address = app.address {
                HStack {
                    Text(address).font(.system(size:12,design:.monospaced)).textSelection(.enabled)
                    Spacer()
                    LinkButton(copied ? "已复制" : "复制","doc.on.doc") { app.copy(address); copied = true }
                }
            } else { Hint(text:"雷雳网桥尚未就绪，请先接上线缆并启用网桥。") }
        }
    }
    private func title(_ text:String,_ symbol:String) -> some View {
        HStack(spacing:12) {
            SmallIcon(symbol:symbol,size:42)
            Text(text).font(.system(size:20,weight:.bold)).lineLimit(2)
            Spacer()
            Button { dismiss() } label:{ Image(systemName:"xmark.circle.fill").font(.system(size:19)).foregroundStyle(Color.muted) }.buttonStyle(.plain).accessibilityLabel("关闭")
        }
    }
    private func item(_ index:String,_ name:String,_ text:String) -> some View {
        HStack(alignment:.top,spacing:12) {
            Text(index).font(.system(size:13,weight:.bold,design:.rounded)).foregroundStyle(Color.accentInk)
                .frame(width:25,height:25).background(Color.bridgeBlue.opacity(0.10),in:Circle())
            VStack(alignment:.leading,spacing:6) {
                Text(name).font(.system(size:14,weight:.semibold))
                Text(text).lineSpacing(3).foregroundStyle(Color.muted).fixedSize(horizontal:false,vertical:true)
            }
        }
    }
    private func diagramNode(_ symbol:String,_ text:String) -> some View {
        VStack(spacing:7) { Image(systemName:symbol).font(.system(size:24)).foregroundStyle(Color.accentInk); Text(text).font(.caption.bold()) }
    }
    private var line: some View {
        HStack(spacing:0) { Rectangle().frame(height:1); Image(systemName:"bolt.fill").font(.caption); Rectangle().frame(height:1) }.foregroundStyle(Color.bridgeBlue)
    }
    private func footer<Buttons:View>(@ViewBuilder _ buttons:()->Buttons) -> some View {
        HStack { Spacer(); buttons() }.padding(.top,2)
    }
}
