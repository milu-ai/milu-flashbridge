<p align="center"><img src="Docs/images/milu.png" width="112" alt="Milu FlashBridge icon"></p>

# Milu FlashBridge · 麋鹿闪桥

[简体中文](README.md) · [Download the beta](https://github.com/milu-ai/milu-flashbridge/releases/tag/v2.4.0-beta.1) · [MIT license](LICENSE)

**One-click internet sharing for multiple Macs over Thunderbolt.** Watch multiple desktops on a full-screen wall, select an authorized Mac to control it, or move a keyboard and mouse between displays. Send files, split a video, scanned PDF or long document across workers, back up project folders, run inference on a selected Mac, or share a local development site with a trusted peer. The application is built with SwiftUI and AppKit. The user interface is in Simplified Chinese.

![Task Wall in full-screen mode with simulated desktops](Docs/images/wall.png)

**Beta status** — macOS 14 or later. The universal build includes Apple silicon and Intel binaries. Development and testing took place on Apple silicon. The app has an ad hoc signature and has not been notarized by Apple. Hardware testing on multiple physical Macs is still needed for display capture, remote control, roaming, privileged routing, cable reconnection, and throughput. Keep a second input device available when testing.

## Who this is for

- **Studios and Mac labs** can follow work on multiple Macs at once and focus a single desktop for remote input.
- **Multi-display desks** with a MacBook, Mac mini or Mac Studio. Each Mac displays its own desktop. Use macOS Screen Sharing to see a headless machine.
- **Editors and photographers** who move footage or distribute conversion, proxies, OCR and image work across idle Macs. Each file goes to one worker. The results return to the initiating Mac.
- **Home labs and small studios** that use selected project snapshots, health reports, idle-sleep prevention, and macOS remote services.
- **Developers and local AI users** who want to preview an HTTP site or call a model running on a specific Mac. Each inference runs on one machine.
- **Single-Mac users** can still run media jobs, extract original sentences and keywords, create local snapshots, and benchmark a drive.

## Install

1. Download the universal ZIP and `SHA256SUMS.txt` from the [release](https://github.com/milu-ai/milu-flashbridge/releases/tag/v2.4.0-beta.1). Verify the archive in the download directory.

```bash
grep 'universal.zip$' SHA256SUMS.txt | shasum -a 256 -c -
```

2. Extract the ZIP. Move `麋鹿闪桥.app` into Applications on each Mac. If Gatekeeper blocks the app, verify its origin and checksum first. Check the app-specific options under System Settings → Privacy & Security. Keep system protections enabled. Building from the source is another option.
3. Use a Thunderbolt 3, 4 or 5 data cable from each client to an available port on the host Mac. Avoid cable loops. Unlock each machine, allow the accessories, local network access and incoming connections. Verify the six digits on both screens before confirming pairing.

## Choose a task

| Goal | Steps |
| --- | --- |
| One-click internet sharing | On A with Wi-Fi or Ethernet, click **共享本机网络** and choose which paired Macs may connect. Other Macs click **一键上网**. Approve the networking changes locally on each Mac. Up to five IPv4 guest addresses are available. Stop sharing when done. IPv6, more specific routes, VPNs and proxies may follow a different path. |
| Monitor multiple desktops | Each sender can grant **按需查看屏幕** once or send a temporary invitation from **任务大屏 → 共享本机屏幕**. Grant screen recording permission. The optional control checkbox also requires Accessibility. On the viewer, click **全部接入** and **全屏**. Click a tile to zoom in and control it if authorized. Esc returns to the grid. Each sender can stop from the on-screen indicator. The app supports up to eight peers subject to ports and hardware. See the [wall guide](Docs/Wall.md). |
| Share a mouse and keyboard | On B, grant **接收键鼠漫游** to A once under **授权中心**, or offer a temporary session from **键鼠漫游 → 接收控制**. Grant Accessibility on B. On A, choose **使用本机键鼠**, grant Accessibility and Input Monitoring if requested, select the local display and B's side and entrance screen, then click **开启漫游**. Repeat for C. Move back through the facing edge. Press **Control + Option + Esc** to stop. A physical mouse click on the receiving Mac also takes back control during a session. |
| Transfer files | Use **传输中心**. Select recipients, then send or drag files. Receivers can accept or decline individually. Both apps must stay running for interrupted ordinary transfers to resume within one hour. |
| Borrow compute or storage | In **授权中心** on B, grant the specific permission to A. Then select B for a job from A. New grants default to off. Access can be revoked per device. |
| Try local language models | Open **本地 AI**. Apple models require a supported device, region and macOS 26 or later. A local service can provide unauthenticated OpenAI-compatible model listing and chat endpoints on 127.0.0.1. The service itself may contact external providers. |
| Preview a web app | Start a trusted HTTP development service, then publish a single loopback port to one Mac in **开发预览**. The recipient opens a temporary loopback entry. This grants access to writes as well as reads. |

## Parallel compute and Task Wall

1. Install version 2.4 on all Macs and pair them. On each worker, open **授权中心**, find the coordinator and choose **仅开算力** to grant media processing alone. If there are existing grants, enable **分担媒体任务**. No display, screen recording permission or desktop control is needed for computation.
2. On the coordinator, open **多机算力 → 一键试跑**. The app uses a generated 4K image for 72 resize jobs. When several nodes took part, choose **与本机对比** to repeat the same workload locally and compare total times.
3. Pick a task, drop files, check which Macs will receive data, and click **开始处理**. Use **任务大屏 → 并行进度** for per-device progress, full screen, pause, stop and output location. Switching to progress releases keyboard and mouse control. Connected screen feeds remain active until you end viewing.

![Parallel compute using simulated devices](Docs/images/compute.png)

- **扫描 PDF** rasterizes each page on the coordinator and uses Vision to recognize Chinese and English. One unencrypted PDF of up to 1,500 pages produces one ordered UTF-8 text file.
- **长视频** splits a single MOV, MP4 or M4V video track at sample boundaries, uses the system 1080p H.264 preset on workers and joins the returned clips with the original audio on the coordinator. Use ordinary SDR footage. Check color and sync before using the MOV. For complex tracks, use whole-file processing.
- **批量素材** assigns up to 500 independent files to idle workers. The coordinator keeps successful outputs and can retry failed files separately.
- **长文 AI** uses separate requests to summarize or translate UTF-8 TXT or Markdown files of up to 1 MiB into Chinese. Each worker needs **使用本机 AI** and a configured engine. Prompts are separate from chat history. Services may retain input or contact other providers. Review generated text for omissions and errors.

Each machine uses its own memory, processors and available media engines. Thunderbolt carries the encrypted data. The app does not pool memory, shard one model or accelerate arbitrary software. A short job can finish faster locally. If a worker disappears, only selected, authorized alternatives may receive a retry. The coordinator publishes combined files only after all parts arrive. See the [compute guide in Chinese](Docs/Compute.md).

## Set up unattended Macs

For a daily driver A and a worker B, configure access **on B**. Pair them once, checking the six digits on both machines. On B, select **同时将对方设为本机的长期主控** at pairing, or open **授权中心** and choose **设为主控** next to A. Only use this preset with a Mac you fully trust. It grants A access to the signed-in desktop and input, status and power actions, automatic file receipt, backup storage, media processing and the configured local AI engine. For a narrower role choose **选择权限**. Network sharing, a read-only folder, a development port and skipping media or text dispatch confirmation are separate choices.

![Access Center showing simulated devices](Docs/images/access.png)

- Under **无人值守准备**, check launch at login, idle sleep prevention, inbox and backup folder access, Screen Recording and Accessibility. The roaming sender may also need Input Monitoring. macOS manages those approvals. Ad hoc builds can require new approvals after an update.
- After setup, initiate a wall or roaming session from A. No new invitation from B is needed. Active sessions and one-time tickets end on disconnect. The saved policy belongs to the two device identities. A logged-in, unlocked graphical session with a capturable display is required for viewing. The app cannot log in for you, unlock a session or create a virtual display.
- On B, pause grants, disable a single capability, use **撤销** for one peer or **撤销全部** for every peer. Pairing, saved files and plans are preserved. From A, use **授权给我的设备** to relinquish access to one or all workers. Offline requests target the last known grant revision on reconnection.
- The networking helper restores configuration on disconnect and, by default, remains available only while the app runs. Under **网络共享**, you can authorize it in advance and opt into automatic sharing or reconnecting to one pinned gateway. Each Mac needs local administrator approval again after quitting, rebooting or losing the helper. Passwords are never stored.
- Existing collaboration grants carry over. The former automatic inbox switch is migrated only to previously paired devices. Temporary sharing never silently becomes a permanent grant. See the [setup guide in Chinese](Docs/Access.md).

## Privacy and limitations

The peer connection uses authenticated ephemeral keys and AES-GCM. Keyboard and pointer packets have a separate authenticated TCP stream. A wired link avoids much wireless contention, although cable quality, host load and total bandwidth still matter. The keyboard sends physical key codes only during a confirmed handoff. Return to the local Mac before entering secrets. Only share control with people you trust.

Screen sharing streams the selected display to one paired viewer. Everyone with access to that viewer can see the display, including notifications. The app does not record the stream or capture audio. Stop sharing before entering credentials.

The temporary IPv4 gateway uses ordinary IP forwarding and PF. Application encryption does not extend to all routed traffic. Use HTTPS. Project snapshots skip hidden entries, links, empty folders and common dependency caches. Keep independent backups and verify recovery. See the Chinese guides on [privacy](PRIVACY.md), [testing](Docs/Validation.md) and [architecture](Docs/Architecture.md).

## Build

Install Apple's current Command Line Tools with a recent Swift 6 toolchain. No third-party packages are required.

```bash
git clone https://github.com/milu-ai/milu-flashbridge.git
cd milu-flashbridge
Scripts/check.sh
Scripts/check-access.sh
Scripts/build.sh
Scripts/check.sh --loopback
Scripts/package.sh --skip-build
```

The resulting app lives at `dist/麋鹿闪桥.app`. The release script signs the route helper before embedding its SHA-256 digest in the app. Local tests use temporary files, synthetic inputs and mock network changes. See [contributing](CONTRIBUTING.md) and [security reporting](SECURITY.md).
