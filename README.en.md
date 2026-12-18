<p align="center"><img src="Docs/images/milu.png" width="112" alt="Milu FlashBridge icon"></p>

# Milu FlashBridge · 麋鹿闪桥

[简体中文](README.md) · [Download the beta](https://github.com/milu-ai/milu-flashbridge/releases/tag/v2.1.0-beta.1) · [MIT license](LICENSE)

Use one keyboard and mouse across two or three Macs connected with Thunderbolt cables. Send files, share an IPv4 connection, distribute media jobs, back up project folders, run inference on a selected Mac, or share a local development site with a trusted peer. The application is built with SwiftUI and AppKit. The user interface is in Simplified Chinese.

![Simulated three-Mac layout](Docs/images/roaming.png)

**Beta status** — macOS 14 or later. The universal build includes Apple silicon and Intel binaries. Development and testing took place on Apple silicon. The app has an ad hoc signature and has not been notarized by Apple. Hardware testing on multiple physical Macs is still needed for roaming, privileged routing, cable reconnection, and throughput. Keep a second input device available when testing.

## Who this is for

- **Multi-display desks** with a MacBook, Mac mini or Mac Studio. Each Mac displays its own desktop. Use macOS Screen Sharing to see a headless machine.
- **Editors and photographers** who move footage or distribute conversion, proxies, OCR and image work across idle Macs. Each file goes to one worker. The results return to the initiating Mac.
- **Home labs and small studios** that use selected project snapshots, health reports, idle-sleep prevention, and macOS remote services.
- **Developers and local AI users** who want to preview an HTTP site or call a model running on a specific Mac. Each inference runs on one machine.
- **Single-Mac users** can still run media jobs, extract original sentences and keywords, create local snapshots, and benchmark a drive.

## Install

1. Download the universal ZIP and `SHA256SUMS.txt` from the [release](https://github.com/milu-ai/milu-flashbridge/releases/tag/v2.1.0-beta.1). Verify the archive in the download directory.

```bash
grep 'universal.zip$' SHA256SUMS.txt | shasum -a 256 -c -
```

2. Extract the ZIP. Move `麋鹿闪桥.app` into Applications on each Mac. If Gatekeeper blocks the app, verify its origin and checksum first. Check the app-specific options under System Settings → Privacy & Security. Keep system protections enabled. Building from the source is another option.
3. Connect B directly to A with a Thunderbolt 3, 4 or 5 data cable. For three Macs, connect C to another port on A. Avoid cable loops. Unlock each machine, allow the accessories, local network access and incoming connections. Verify the six digits on both screens before confirming pairing.

## Choose a task

| Goal | Steps |
| --- | --- |
| Share a mouse and keyboard | On B, open **键鼠漫游 → 接收控制**, select A, grant the required Accessibility permission and allow control. On A, choose **使用本机键鼠**, grant Accessibility and Input Monitoring if requested, select the local display and B's side and entrance screen, then click **开启漫游**. Repeat for C. Move back through the facing edge. Press **Control + Option + Esc** to stop. A physical mouse click on the receiving Mac also takes back control during a session. |
| Share internet | On A with Wi-Fi or Ethernet, click **共享本机网络**. On B and C click **一键上网**. Each machine requires local administrator approval for networking. Stop sharing when done. IPv6, more specific routes, VPNs and proxies may follow a different path. |
| Transfer files | Use **传输中心**. Select recipients, then send or drag files. Receivers can accept or decline individually. Both apps must stay running for interrupted ordinary transfers to resume within one hour. |
| Borrow compute or storage | In **多机中控** on B, grant A the particular permission under **本机授权**. Then select B for a job from A. New grants default to off. Keyboard sharing always has separate, temporary consent. |
| Try local language models | Open **本地 AI**. Apple models require a supported device, region and macOS 26 or later. A local service can provide unauthenticated OpenAI-compatible model listing and chat endpoints on 127.0.0.1. The service itself may contact external providers. |
| Preview a web app | Start a trusted HTTP development service, then publish a single loopback port to one Mac in **开发预览**. The recipient opens a temporary loopback entry. This grants access to writes as well as reads. |

## Privacy and limitations

The peer connection uses authenticated ephemeral keys and AES-GCM. Keyboard and pointer packets have a separate authenticated TCP stream. A wired link avoids much wireless contention, although cable quality, host load and total bandwidth still matter. The keyboard sends physical key codes only during a confirmed handoff. Return to the local Mac before entering secrets. Only share control with people you trust.

The temporary IPv4 gateway uses ordinary IP forwarding and PF. Application encryption does not extend to all routed traffic. Use HTTPS. Project snapshots skip hidden entries, links, empty folders and common dependency caches. Keep independent backups and verify recovery. See the Chinese guides on [privacy](PRIVACY.md), [testing](Docs/Validation.md) and [architecture](Docs/Architecture.md).

## Build

Install Apple's current Command Line Tools with a recent Swift 6 toolchain. No third-party packages are required.

```bash
git clone https://github.com/milu-ai/milu-flashbridge.git
cd milu-flashbridge
Scripts/check.sh
Scripts/build.sh
Scripts/check.sh --loopback
Scripts/package.sh --skip-build
```

The resulting app lives at `dist/麋鹿闪桥.app`. The release script signs the route helper before embedding its SHA-256 digest in the app. Local tests use temporary files, synthetic inputs and mock network changes. See [contributing](CONTRIBUTING.md) and [security reporting](SECURITY.md).
