# 参与开发

欢迎贡献实机测试、可复现的修复、中文与英文文档。请只使用自己有权操作的设备和网络。安全报告请参阅 [SECURITY.md](SECURITY.md)。

## 本地运行

安装 macOS 的 Apple Command Line Tools。推荐 Swift 6 工具链，使用 Swift 5 语言模式，目标系统为 macOS 14 及以上。开发环境为 Apple 芯片。构建脚本不依赖第三方包。Apple 设备端模型分支需要包含 FoundationModels 的 SDK，且只会编入 arm64。

```bash
Scripts/check.sh
Scripts/check.sh --loopback
Scripts/check-access.sh
Scripts/build.sh
open dist/麋鹿闪桥.app
```

- `Scripts/check.sh` 编译并运行 BridgeChecks。使用临时文件、套接字对、合成键鼠消息和模拟路由系统。检查网络计划时不启用真实 IP 转发。
- `Scripts/check-access.sh` 用应用的 Swift 控制器和独立偏好域运行三设备授权测试。模拟锁屏，不调用录屏、真实键鼠注入或管理员授权。请在登录的 macOS 图形会话中运行。
- `--loopback` 增加八路合成屏幕检查以及三轮 IPv6 本机 TCP 集成检查，涵盖键鼠独立通道、并发传输、临时 HTTP 入口和模型服务模拟。会用系统框架处理程序生成的图片、音频和视频。需允许本机监听端口，不会把测试按键注入桌面。
- 用 `Scripts/check.sh --parallel-only --loopback` 单独检查多机算力，含扫描 PDF、合成视频拼接、固定响应的模型服务和故障恢复。`Scripts/check.sh --parallel-only --video-only` 可专测横屏、竖屏和非整数帧率。视频与识字需系统框架及可用的图形登录会话。
- 大屏测试只使用合成图像。预览中的四个示例桌面由 `WallExamples.swift` 绘制，只编入调试版。真实屏幕录制与控制应在有明确授权的测试设备上按[验收清单](Docs/Validation.md)进行。
- `Scripts/build.sh` 编译两个架构，先合并并本地签名网络助手，将助手摘要嵌入主程序，再签名整个 App。单独运行 SwiftPM 的调试主程序不具备发布版的助手校验信息。验证真实网络功能请使用完整构建。
- `Scripts/build.sh --review` 生成独立的调试包。用下面的命令检查原生界面。预览使用模拟身份和内存内的授权示例，仍会读取本机部分硬件信息。公开界面图前请检查是否含有敏感信息。

```bash
.build/麋鹿闪桥预览.app/Contents/MacOS/FlashBridge --ui-check .build/previews
```

## 代码地图

| 路径 | 职责 |
| --- | --- |
| Sources/FlashBridge | AppKit 应用生命周期、SwiftUI 界面、Quartz 输入和系统权限 |
| Sources/BridgeCore | 在串行队列管理配对、文件传输和协作。耗时计算与套接字读写在独立任务执行 |
| Sources/BridgeRoute | 仅在获得本机管理员授权的共享会话中执行有限的网络操作 |
| Tests/BridgeCoreTests | 无外部测试服务依赖的检查程序，入口为 main.swift |
| Scripts/MakeIcon.swift | 从原创路径绘制鹿与闪电图标并打包 ICNS |
| Docs | 用户手册、可公开的模拟界面、使用边界和实机验收步骤 |

## 提交变更

1. 创建功能分支，尽量让一次改动可独立验证。网络协议扩展要考虑旧版客户端，涉及授权的能力默认关闭。
2. 协议改动应覆盖未授权、取消、失联和资源释放。界面改动需检查小窗口与深色模式。对需要硬件、系统授权或真实模型的结果写明验证环境。
3. 不提交设备身份、模型、用户数据、系统地址、密钥、构建目录或打包产物。报告中请把真实设备名、路径、输入内容替换为示例。
4. 提交拉取请求时说明使用场景、行为变化、测试结果和待验证事项。代码与文档采用 [MIT](LICENSE)。

## 构建压缩包

```bash
Scripts/package.sh
cd dist
shasum -a 256 -c SHA256SUMS.txt
```

如果刚完成同一版本的构建，可用 `Scripts/package.sh --skip-build`。脚本检查架构和签名，重新解压安装包并比较两个可执行文件，然后生成校验清单。默认产物是临时签名版。对外正式公证分发需要 Apple Developer ID。若更改网络助手的签名，应在助手签名完成后重新生成固定摘要，再编译和签署主程序。
