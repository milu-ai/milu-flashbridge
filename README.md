<p align="center"><img src="Docs/images/milu.png" width="118" alt="麋鹿闪桥图标"></p>

<h1 align="center">麋鹿闪桥 · Milu FlashBridge</h1>

<p align="center">一套键鼠操作两三台 Mac，沿一根雷雳线传素材、共享网络、分担处理任务。</p>
<p align="center"><a href="README.en.md">English</a> · <a href="https://github.com/milu-ai/milu-flashbridge/releases/tag/v2.1.0-beta.1">下载预发布版</a> · <a href="Docs/Start.md">快速开始</a> · <a href="Docs/Roaming.md">键鼠漫游</a> · <a href="LICENSE">MIT</a></p>

![麋鹿闪桥连接概览，示例为模拟设备](Docs/images/overview.png)

麋鹿闪桥是用 Swift、SwiftUI 和 AppKit 开发的 macOS 应用。Mac 之间通过 Thunderbolt Bridge 本地直连。无需注册账号。配对、文件传输和媒体处理可离线工作。界面为简体中文。

> **2.1.0-beta.1 是预发布版。** 提供 Apple 芯片与 Intel 通用构建，最低 macOS 14。采用本地临时签名，未经 Apple 公证。主要开发和测试在 Apple 芯片上进行。物理雷雳链路、真实键鼠跨机控制和管理员授权联网仍需多台真机验证。试用前请保留项目原件和备用输入设备。

## 适合谁

| 你的桌面 | 先试这几步 |
| --- | --- |
| MacBook 搭配 Mac mini 或 Mac Studio，各有一块显示器 | 配对后将另一台设为右屏，鼠标从右边缘移过去，键盘跟随。需要看远端桌面时可打开系统屏幕共享 |
| 剪辑师、摄影师、设计师 | 从传输中心将素材发给多台设备。媒体工坊按文件分配转码、代理图或 OCR 任务，成品回到发起端 |
| 有一两台常开 Mac mini 的家庭或小工作室 | 查看 CPU、内存、磁盘空间和温度状态，远程响铃，临时保持唤醒。为项目保存多份备份版本 |
| 本地 AI 用户和开发者 | 借用另一台已启动模型服务的 Mac 对话，或让另一台预览本机开发网页 |
| 只有一台 Mac 或暂时没带雷雳线 | 单机可用媒体处理、离线文本摘要、本地版本备份、外接盘测速和硬件查看 |

键鼠漫游要求两台 Mac 均已登录桌面且有可用显示器。它不传输屏幕画面。只有一块显示器时可考虑系统屏幕共享。多个计算节点按独立素材并行，单次模型推理由一台 Mac 执行。项目备份面向普通文件，整机恢复请另备系统备份。

## 下载安装

1. 在 [GitHub Releases](https://github.com/milu-ai/milu-flashbridge/releases/tag/v2.1.0-beta.1) 下载 `MiluFlashBridge-2.1.0-beta.1-universal.zip` 和 `SHA256SUMS.txt`。校验时把两个文件放在同一目录。
2. 在该目录打开终端，执行下面的命令。输出应为 `OK`。也可以按[构建说明](CONTRIBUTING.md)从源码编译。

```bash
grep 'universal.zip$' SHA256SUMS.txt | shasum -a 256 -c -
```

3. 解压，分别将「麋鹿闪桥.app」拖到每台 Mac 的「应用程序」。系统若阻止打开，先确认下载来源与校验值，再到「系统设置 → 隐私与安全性」查看针对该 App 的打开选项。请保持系统安全防护开启。
4. 从旧版闪桥升级时，先结束传输和共享并退出旧版，只运行一个版本。沿用原有配对身份和偏好标识。新构建可能需要重新授予系统权限。

## 三台 Mac 怎样连接

```text
Mac B ── 雷雳线 ── Mac A ── 雷雳线 ── Mac C
                  │
            Wi-Fi 或以太网
```

两台设备只用左半段。三台设备分别接到 A 的两个雷雳口，避免闭环。使用支持 Thunderbolt 3、4 或 5 的数据线。解锁设备，允许配件、本地网络及传入连接。打开「连接概览」，让 A 与 B、A 与 C 分别核对六位配对码。

- **共享上网**　在有互联网的 A 上点「共享本机网络」，B、C 分别点「一键上网」。按系统提示授权。网络共享会临时调整 IPv4 路由、DNS 和 PF，停止时尝试恢复。仅在可信有线环境使用。
- **键鼠漫游**　在 B、C 的「键鼠漫游 → 接收控制」中选 A 并允许。在 A 选择本机屏幕，把 B 放左侧、C 放右侧，选择各自入口屏幕后开启。按 **Control + Option + Esc** 随时停止。
- **计算与存储**　如果要让 A 使用 B 的资源，请在 **B** 的「多机中控」中找到 A，点「本机授权」，只开启需要的权限。首次配对不会自动开放键鼠、算力或备份写入。

![键鼠漫游的左右屏配置，模拟连接示例](Docs/images/roaming.png)

## 功能与边界

| 页面 | 功能 |
| --- | --- |
| 连接概览、网络共享 | 雷雳网桥发现、手动地址、配对、临时 IPv4 出口、按设备暂停、HTTPS 连通性检查 |
| 传输中心 | 批量及多台发送、ZIP 文件夹、文字、手动剪贴板、临时只读目录、SHA-256 校验、同名另存。已接收的普通传输支持进程内续传 |
| 键鼠漫游 | 选择四个方向与目标显示器，调整指针倍率，避开热角。单独认证加密通道，当前会话单独允许 |
| 多机中控 | 资源监控、响铃定位、阻止闲置睡眠一小时、访达与系统远程服务入口 |
| 增量备份 | 本地或远端项目快照、重连时可选自动执行、内容比对、旧版校验、恢复到新目录。默认保留所有版本 |
| 媒体工坊 | 13 个预设，包括 H.264、HEVC、ProRes 422、代理、音频、封面、照片、Vision 抠图和中英文 OCR |
| 本地 AI、开发预览 | 本机关键词与摘录、Apple 设备端模型、兼容 Ollama / LM Studio / MLX 的本机服务、定向 HTTP 开发预览 |
| 雷雳端口、连接诊断、偏好设置 | 端口和外设、流量曲线、128 MiB 加密链路与磁盘读写测试、诊断摘要、登录启动、菜单栏和主题 |

![媒体工坊的模拟多节点任务选择](Docs/images/media.png)

## 稳定性和安全

有线连接可以绕开 Wi-Fi 和蓝牙的无线干扰。键鼠使用独立 TCP 连接，避免与大文件共用同一发送队列。系统负载、线材、交换路径和物理链路拥塞仍可能影响延迟。仓库的回环测试使用合成消息，不代表真实穿屏延迟。

使用前请阅读[隐私与授权](PRIVACY.md)及[安全边界](SECURITY.md)。互联网共享是普通 IPv4 转发，应用内加密不覆盖所有上网流量。开发预览允许访问指定开发端口上的读写接口。请勿授权不可信设备。

## 文档与开发

- [接线、安装与排错](Docs/Start.md) · [离线 HTML 手册](Docs/快速开始.html) · [键鼠穿屏细节](Docs/Roaming.md)
- [架构和网络行为](Docs/Architecture.md) · [实机验收清单](Docs/Validation.md) · [版本记录](CHANGELOG.md)
- [构建与贡献](CONTRIBUTING.md) · [安全问题报告](SECURITY.md) · [MIT 许可](LICENSE)

```bash
git clone https://github.com/milu-ai/milu-flashbridge.git
cd milu-flashbridge
Scripts/check.sh
Scripts/build.sh
```

构建产物位于 `dist/麋鹿闪桥.app`。构建使用 macOS 自带框架，无第三方运行时。图标由 [Swift 绘图脚本](Scripts/MakeIcon.swift) 生成。
