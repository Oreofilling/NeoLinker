<div align="right">

[English](README.md) | **简体中文**

</div>

<p align="center">
  <img src="design/png/neolink-logo-tile-512.png" width="88" alt="NeoLinker">
</p>

<h1 align="center">NeoLinker</h1>

<p align="center">
  CamThink NE 系列相机和 EK410 墨水屏的桌面配置工具。<br>
  蓝牙写入配置并留下回执。热点或局域网则在应用内打开设备自己的网页。
</p>

<p align="center">
  <a href="https://github.com/camthink-ai/NeoLinker/actions/workflows/ci.yml"><img src="https://github.com/camthink-ai/NeoLinker/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache_2.0-blue.svg?logo=apache" alt="License: Apache-2.0"></a>
</p>

<p align="center">
  <a href="#安装"><strong>安装</strong></a>
  &nbsp;·&nbsp;
  <a href="#机型">机型</a>
  &nbsp;·&nbsp;
  <a href="#协议">协议</a>
</p>

界面中英双语、亮暗双主题。它是固件的配套工具：不拆机，不接线，也不需要云账号。

## 界面

真实界面，设备名和地址是示例。

<table>
<tr>
<td width="50%" valign="top">
<img width="100%" src="docs/readme/discover-selfcheck-zh.webp" alt="环境自检：蓝牙可用，无线网卡提示去系统定位服务授权">
<br><strong>1 · 自检。</strong> 哪一路受限，写明去哪里处理。
</td>
<td width="50%" valign="top">
<img width="100%" src="docs/readme/discover-scan-zh.webp" alt="设备扫描列表：NE101、NE301、NE503、EK410">
<br><strong>2 · 同一张表。</strong> 蓝牙、热点、局域网，带信号和状态。
</td>
</tr>
<tr>
<td width="50%" valign="top">
<img width="100%" src="docs/readme/configure-sections-zh.webp" alt="只列出设备声明的模块，旁边是即将下发的请求">
<br><strong>3 · 只问声明过的模块。</strong> 一次请求，密钥保持掩码。
</td>
<td width="50%" valign="top">
<img width="100%" src="docs/readme/receipts-result-zh.webp" alt="下发结果和纯文本回执">
<br><strong>4 · 回执。</strong> 设备确认保存后，得到一段纯文本。
</td>
</tr>
</table>

列表可按机型过滤、分页。扫机身二维码或上传照片，对应的那一行会高亮。

## 两条路径

**蓝牙**在应用内走完：连接、读能力、配置、下发、回执。表单只出现这台设备声明的模块（Wi-Fi、蜂窝、MQTT、webhook，或更少），并预填当前值。链路断开时，已填内容还在，重新连接后再下发。回执和本次运行的历史可以复制或导出。退出应用后历史清空。

**热点和局域网**不进这段会话。NeoLinker 连上热点，或在局域网里找到设备，然后在窗口里打开设备自己的网页。网页打不开时，可以改用系统浏览器。

## 机型

| 机型 | 蓝牙 | 热点 | 局域网 | |
| ---- | :---: | :---: | :---: | --- |
| NE101 | ✅ | ✅ | — | 主目标相机 |
| NE301 | ✅ | ✅ | — | Wi-Fi、蜂窝、MQTT、Webhook |
| NE503 | — | — | ✅ | 局域网发现，管理页在应用内打开 |
| EK410 | ✅ | ✅ | — | 墨水屏，ESP32-C61，固件 1.3.10+。热点为 WPA2，应用自己加入 |

短横表示这台设备不走那条路。应用内的配置会话只在蓝牙这一列。

## 安装

### Windows

从 [Releases](https://github.com/camthink-ai/NeoLinker/releases) 下载 `NeoLinker_v*_windows_x64.zip`，解压后运行 `NeoLinker.exe`。没有安装包。

需要 Windows 10/11 x64。WebView2 Evergreen 在 Windows 11 和多数已更新的 Windows 10 上已经自带。走蓝牙需要蓝牙适配器。

> 当前源码是 `0.3.0`。带版本号的下载包可能是更早的功能集，请看该版本的发布说明。

### macOS

支持 Apple 芯片，功能与 Windows 相同，包括摄像头扫码。热点的发现和加入已在 macOS 26 的真机上用 NE101 验证。

macOS 只向已授权定位服务的应用提供 Wi-Fi 名称。NeoLinker 不读取位置。未授权时，热点通道显示为受限，通道卡片可以跳到这项设置。

没有签名过的下载包。手动触发 CI 并打开构建选项，下载 `neolinker-macos-arm64`，在应用上右键选择「打开」。摄像头打不开时，改为上传二维码照片。

## 构建

Windows 需要 Flutter 3.47.8（更新的 stable 会因本仓库尚未迁移的弃用提示使 `flutter analyze` 失败，见 [ci.yml](.github/workflows/ci.yml)）、带 *使用 C++ 的桌面开发* 工作负载的 Visual Studio 2022 Build Tools，以及 `PATH` 上的 `nuget.exe`。macOS 需要 Xcode 和 CocoaPods，最后一条命令把 `windows` 换成 `macos`。仓库检查还需要 Python 3。

```bash
git clone https://github.com/camthink-ai/NeoLinker.git
cd NeoLinker/apps/desktop_app
flutter pub get
flutter gen-l10n
flutter analyze
flutter test
flutter run -d windows    # 或 flutter build windows --release
```

每次 push 都会在 Windows 和 macOS 两个 runner 上对所有包做 analyze 和 test（[tool/ci.sh](tool/ci.sh)）。Windows 的 release 构建只在 `v*` 标签和手动触发时跑。macOS 每次运行都构建。产物 `neolinker-windows-x64` 和 `neolinker-macos-arm64` 只在标签和手动构建时上传。

<details>
<summary>检查、目录和设计约定</summary>

在仓库根目录执行，环境为 Flutter 3.47.8 和 Python 3：

```bash
bash tool/ci.sh check
python3 tool/repository.py check
python3 tool/repository.py clean --dry-run
python3 tool/repository.py clean
```

`check` 会解析依赖、生成本地化、分析并测试全部包、BLE 真机诊断示例和桌面应用。`build` 追加 Windows release 构建，`build-macos` 追加 macOS，各自需要对应的系统。

Windows 上 `tool/verify.ps1` 会跑应用集成测试，也可以探测一台 CT-Prov 真机。报告写到 `%TEMP%/neolinker-verification/`。只有要做可选的 MSIX 签名时才设置 `NEOLINK_SIGNING_DIRECTORY`。

清理会去掉构建输出、缓存、依赖元数据、生成的本地化、插件注册和临时报告。字体、图标、SVG 母版和品牌 PNG 保留。清理后再分析或构建前，先执行 `flutter pub get` 和 `flutter gen-l10n`。

源码、注释、测试名和配置用英文。中文界面文案只放在 ARB 里，Markdown 可以用中文。`tool/repository.py check` 会检查这一点。

```text
neolinker/
├── apps/desktop_app/          # 桌面应用（Flutter；Windows、macOS）
├── packages/
│   ├── neolinker_ui/          # OKLCH 令牌和基础组件
│   ├── ct_prov_core/          # CT-Prov/1 编解码
│   ├── test_vectors/          # CT-Prov/1 黄金向量
│   ├── discovery_domain/      # 三路发现，一个模型
│   ├── provisioning_session/  # 会话状态机
│   ├── communication_domain/  # 配置 schema 与校验
│   ├── ble_universal/         # universal_ble 扫描桥和 GATT
│   ├── ble_adapter/           # CT-Prov over BLE
│   ├── softap_transport/      # CT-Prov over softAP HTTP
│   ├── ap_discovery_adapter/  # 热点发现，以及 Windows 的 WLAN 加入
│   └── ct_disc_adapter/       # CT-Disc 组播监听
├── design/                    # 链·N 标志：SVG 母版和 PNG
└── tool/                      # CI、源码检查、真机验证、图标生成
```

文案在 `apps/desktop_app/lib/l10n/app_*.arb`，中文是模板语言，英文是第二种。查表扩展在 `lib/l10n/labels.dart`。`neolinker_ui` 不写死文案，标签由调用方传入。新增一种语言就是新增一个 ARB。语言和主题都是会保存的设置。改完文案要跑 `flutter gen-l10n`；生成的 `app_localizations*.dart` 不入库，CI 会自己生成。

颜色在 `packages/neolinker_ui/lib/src/tokens.dart` 手工维护，规则见 [界面设计规则](docs/design-rules.md)。亮暗令牌经 `ThemeExtension` 注册，界面用 `context.nl.*` 读取。

标志母版是 `design/logo.svg`（随语境着色）和 `design/logo-tile.svg`（图标基形）。应用里用 `NLLogo`，不贴图。`tool/gen_app_icon.py` 导出 16–256 的 PNG，24px 及以下用简化形。改几何时母版、组件和脚本一起改，坐标都是 0..96。

</details>

## 协议

- [CT-Prov/1 通讯配置协议](docs/ct-prov-protocol.md) — BLE GATT 和 softAP HTTP
- [CT-Prov/1 配置模式](docs/ct-config-schema.md) — 各 `config.set` 配置节的字段
- [CT-Disc 设备发现与管理协议](docs/ct-disc-protocol.md) — 本客户端使用 UDP 组播通告，并打开设备网页。规范里还有 MQTT

## 参与

见 [CONTRIBUTING.md](CONTRIBUTING.md)。本项目遵循 [贡献者公约](CODE_OF_CONDUCT.md)。安全问题走 [SECURITY.md](SECURITY.md)，不要开公开 issue。

## 许可

Apache-2.0，见 [LICENSE](LICENSE)。Copyright 2026 CamThink Team.
