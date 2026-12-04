<div align="right">

[English](README.md) | **简体中文**

</div>

<p align="center">
  <img src="design/png/neolink-logo-tile-512.png" width="96" alt="NeoLinker">
</p>

<h1 align="center">NeoLinker</h1>

<p align="center">
  <strong>你的相机，接入你的网络。</strong><br>
  在桌面上找到 CamThink NE 系列低功耗 AI 相机和 EK410 墨水屏。<br>
  经蓝牙写入配置并留下回执；经热点或局域网，在应用内打开设备自己的网页。
</p>

<p align="center">
  <a href="https://github.com/camthink-ai/NeoLinker/actions/workflows/ci.yml"><img src="https://github.com/camthink-ai/NeoLinker/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache_2.0-blue.svg?logo=apache" alt="License: Apache-2.0"></a>
</p>

<p align="center">
  <a href="https://github.com/camthink-ai/NeoLinker/releases"><strong>下载 Windows 版</strong></a>
  &nbsp;·&nbsp;
  <a href="#macos">macOS</a>
  &nbsp;·&nbsp;
  <a href="#文档">协议文档</a>
</p>

<p align="center">
  <code>3</code> 路发现：蓝牙、热点、局域网
  &nbsp;&nbsp;·&nbsp;&nbsp;
  <code>5</code> 步会话，从连接到回执<br>
  <code>4</code> 款设备：NE101、NE301、NE503、EK410
  &nbsp;&nbsp;·&nbsp;&nbsp;
  <code>0</code> 个云账号，配置留在本机
</p>

界面中英双语、亮暗双主题。配套工具，不是固件：不拆机、不接线。唤醒设备，在列表里选中，只填它声明支持的模块。

## 从自检到回执

下面六张图按真实界面渲染，文案来自应用自己的语言包。设备名、序列号和地址是示例数据。

蓝牙会话固定五步：**连接 → 读能力 → 配置 → 下发 → 回执**。断链后已填内容还在，重新连接再下发一次即可。

<table>
<tr>
<td width="50%" valign="top">
<img src="docs/readme/discover-selfcheck-zh.webp" alt="环境自检：蓝牙可用，无线网卡提示去系统定位服务授权，随后自动进入扫描">
<br><strong>先自检，再扫描</strong><br>
启动时逐路检查蓝牙适配器、无线网卡和局域网。哪一路受限、去哪里处理，直接写在这一页上，不会悄悄消失。
</td>
<td width="50%" valign="top">
<img src="docs/readme/discover-scan-zh.webp" alt="设备扫描：NE101、NE301、NE503、EK410 出现在同一张列表，带通道、信号和状态">
<br><strong>三路同扫，应答即入列</strong><br>
蓝牙广播、热点 SSID 和局域网通告进同一张表：通道、信号、空闲或信号消失、最后出现。没扫到的那一台，可以扫机身二维码定位。
</td>
</tr>
<tr>
<td width="50%" valign="top">
<img src="docs/readme/configure-sections-zh.webp" alt="配置内容：设备声明的 MQTT、Webhook、Wi-Fi 和蜂窝模块，旁边是即将下发的请求">
<br><strong>设备说支持什么，表单就只问什么</strong><br>
先读能力，再出现字段。没声明的不显示、也不提交。旁边是即将发出的那一次请求，密钥保持掩码。
</td>
<td width="50%" valign="top">
<img src="docs/readme/configure-wifi-zh.webp" alt="Wi-Fi 表单：预填当前网络，并列出设备自己扫到的网络和信号">
<br><strong>网络在设备一侧扫描</strong><br>
打开模块就能看到当前值。支持扫描的模块由设备自己列出网络、信号和信道；隐藏网络直接输入名称。没打开的模块保持原样。
</td>
</tr>
<tr>
<td width="50%" valign="top">
<img src="docs/readme/receipts-result-zh.webp" alt="下发结果：设备已保存 Wi-Fi、蜂窝和 MQTT，可复制或导出回执">
<br><strong>一张纯文本回执</strong><br>
设备确认已经保存。回执里是名称、序列号、型号、写入的模块和完成时间，复制到工单里也不会走样。生效与否以设备提示为准。
</td>
<td width="50%" valign="top">
<img src="docs/readme/receipts-history-zh.webp" alt="历史会话：本次运行内完成的配置，可整表导出">
<br><strong>历史只留这一次运行</strong><br>
完成的会话按时间列出，可整表导出。关闭应用即清空，不在本机之外留一份配置档案。
</td>
</tr>
</table>

热点设备和 NE503 不进这五步：NeoLinker 连上热点或在局域网里找到它之后，在应用内打开设备自己的网页。

## 功能

- **环境自检**——启动时逐路检查 BLE 适配器 / WLAN / LAN 的可用性。
- **三路发现**——BLE 广播扫描、设备热点 SSID 扫描、局域网发现（CT-Disc）；
  支持机型过滤、分页，以及扫码录入（扫描或上传设备二维码图片）。
- **相位驱动的配置会话**（BLE）——连接 → 读能力 → 逐模块配置 → 下发 →
  结果；断链自动检测，一键原位恢复。
- **能力驱动的配置表单**——设备上报自身支持的配置模块（Wi-Fi / 蜂窝 /
  MQTT / webhook …），表单按上报生成并预填当前值。
- **内嵌网页**——热点设备的配置网页和 NE503 的管理页在应用内直接打开。
- **回执与历史**——已完成会话的回执保存在本次运行的内存中，可复制或导出为
  纯文本；关闭应用后历史清空。

## 机型支持

| 机型 | BLE（应用内配置） | 设备热点（打开设备网页） | LAN（CT-Disc） | 备注 |
| ---- | :---: | :---: | :---: | ---- |
| NE101 | ✅ | ✅ | — | 主目标机型 |
| NE301 | ✅ | ✅ | — | 可配置 Wi-Fi、蜂窝、MQTT 和 Webhook |
| NE503 | — | — | ✅ | 局域网发现 + 内嵌管理页 |
| EK410 | ✅ | ✅ | — | 墨水屏终端（ESP32-C61，固件 1.3.10+）；热点带 WPA2 密码，应用自动连接 |

应用内的配置会话走 BLE。经设备热点找到的设备，在它自己的配置网页里配置，
NeoLinker 连上热点后在应用内打开这个网页；NE503 经局域网发现，管理页同样在
应用内打开。

## 下载

从 [Releases](https://github.com/camthink-ai/NeoLinker/releases) 下载最新的
`NeoLinker_v*_windows_x64.zip`，解压后直接运行 `NeoLinker.exe`，无需安装。

运行要求：Windows 10/11 x64、WebView2 Evergreen 运行时（Win11 及多数已更新
的 Win10 自带）、BLE 通道需要蓝牙适配器。

当前源码版本为 `0.3.0`。本文描述当前工作区的实现，发布标签中的下载包可能
包含较早的功能集，请同时阅读对应版本的发布说明。

## macOS

macOS 版支持 Apple 芯片，功能与 Windows 一致：BLE / 设备热点 / 局域网发现、
配置会话、回执、自检页的 Wi-Fi 状态、应用内设备网页和摄像头扫码。热点的发现与
加入已在 macOS 26 的真机上用 NE101 验证过。

扫描设备热点需要定位权限：macOS 只把 Wi-Fi 网络名称提供给已获定位授权的
应用，NeoLinker 不会读取你的位置。首次扫描时系统会询问；未授权时 AP 通道
显示为受限，AP 详情卡提供跳转到该设置的入口。

获取构建：手动触发 CI 并启用构建选项，下载 `neolinker-macos-arm64` 产物。
产物未签名，需要在应用上右键选择"打开"。

内嵌管理页加载失败时，失败面板可以转用系统浏览器打开；摄像头打不开时，
上传图片识别仍然可用。

## 从源码构建

前置条件（构建 Windows 版）：

- Windows 10/11 x64
- Flutter 3.47.8（钉版——更新的 stable 会因本仓库尚未迁移的弃用 info 使
  `flutter analyze` 失败，见 [ci.yml](.github/workflows/ci.yml)）
- Visual Studio 2022 Build Tools（*使用 C++ 的桌面开发* 工作负载）
- `PATH` 上有 `nuget.exe`（WebView2 插件构建时还原 NuGet 包）

构建 macOS 版需要 macOS、Xcode 和 CocoaPods；命令相同，把 `windows` 换成
`macos`。

```bash
git clone https://github.com/camthink-ai/NeoLinker.git
cd NeoLinker/apps/desktop_app
flutter pub get
flutter gen-l10n          # Regenerate after ARB edits
flutter analyze
flutter test
flutter run -d windows    # Or: flutter build windows --release
```

CI 在每次 push 对所有包跑 analyze + test（Windows、macOS 两个 runner 各一遍）；
Windows release 构建仅在 `v*` 标签与手动触发时执行，构建产物
（`neolinker-windows-x64`、`neolinker-macos-arm64`）也只在这时上传。macOS 每次运行
都会执行 release 构建。入口
[tool/ci.sh](tool/ci.sh)。

## 验证与清理

环境需提供 Flutter 3.47.8（Dart 3.13.7）和 Python 3。在仓库根目录执行：

```bash
bash tool/ci.sh check
python3 tool/repository.py check
python3 tool/repository.py clean --dry-run
python3 tool/repository.py clean
```

CI 检查覆盖全部包、BLE 真机诊断示例和桌面应用。`build` 模式追加 Windows
release 构建，`build-macos` 追加 macOS release 构建，分别需要对应系统。
Windows 下的 `tool/verify.ps1` 还会运行应用集成测试及可选真机探测，报告和转录
写到 `%TEMP%/neolinker-verification/`。可选 MSIX 签名目录通过
`NEOLINK_SIGNING_DIRECTORY` 指定。

清理会移除构建输出、缓存、依赖元数据、本地化代码、插件注册文件和临时输出。
字体、图标、SVG 母版和品牌 PNG 是正式资源，予以保留。清理后再次开发前应执行
`flutter pub get`，桌面应用还需 `flutter gen-l10n`。

源码、注释、测试名称和配置说明统一英文；中文界面文案只保留在 ARB 资源中，
Markdown 文档可以使用中文。CI 中的源码检查会验证这一约定。

## 仓库结构

```text
neolinker/
├── apps/desktop_app/          # 桌面应用（Flutter；Windows、macOS）
├── packages/
│   ├── neolinker_ui/          # 设计系统（OKLCH 令牌 + 基础组件）
│   ├── ct_prov_core/          # CT-Prov/1 协议核心（分片/信封/错误码）
│   ├── test_vectors/          # CT-Prov/1 黄金向量（广播/分片/信封）
│   ├── discovery_domain/      # 发现领域层（三路通道归一化）
│   ├── provisioning_session/  # 配置会话状态机
│   ├── communication_domain/  # 通讯配置 schema 与校验
│   ├── ble_universal/         # universal_ble 具体适配（扫描桥 + GATT 通道）
│   ├── ble_adapter/           # CT-Prov BLE 适配层（广播解析 + GATT 传输）
│   ├── softap_transport/      # CT-Prov over softAP HTTP（会话语义同 BLE）
│   ├── ap_discovery_adapter/  # softAP 发现适配（Windows WLAN SSID 扫描）
│   └── ct_disc_adapter/       # CT-Disc 局域网发现适配（组播 announce 监听）
├── design/                    # 品牌标（链·N）：SVG 母版 + PNG 导出
└── tool/                      # CI 入口、源码检查与清理、真机验证和图标生成脚本
```

## 文档

本应用实现的线上协议规范发布在 [`docs/`](docs/)（英文）：

- [CT-Prov/1 通讯配置协议](docs/ct-prov-protocol.md)（BLE GATT + softAP HTTP 绑定）
- [CT-Prov/1 配置模式](docs/ct-config-schema.md)（`config.set` 各配置节字段）
- [CT-Disc 设备发现与管理协议](docs/ct-disc-protocol.md)（UDP 组播 + MQTT）

## 工程注记（中文维护者向）

### 中英双语（i18n）

- 方案：Flutter 官方 `gen-l10n`（ARB 文件 + 代码生成），zh 为模板语言，
  en 为第二语言。
- 文案位置：`apps/desktop_app/lib/l10n/app_*.arb`；查表扩展
  `lib/l10n/labels.dart`。
- 规则：**neolinker_ui 组件不硬编码文案**（label 一律由应用层传入并本地化）；
  新增语言 = 新增一个 ARB 文件。
- 语言与主题同为工具设置项（持久化）。
- 本地改词后必须 `flutter gen-l10n`（产物 `lib/l10n/app_localizations*.dart`
  已 gitignore；CI 自动执行，本地 analyze 前记得手动跑）。

### 设计令牌

`packages/neolinker_ui/lib/src/tokens.dart` 现为**手工维护**，使用规则见
[界面设计规则](docs/design-rules.md)。亮暗令牌经 `ThemeExtension` 注册，
Widget 使用 `context.nl.background` 等访问。旧原型令牌生成器已移除。

### 品牌标（链·N）

- 母版 `design/logo.svg`（单墨 currentColor，随语境着色）；`design/logo-tile.svg`
  （App 图标基形）。过时的概念展示页已移除。
- App 图标与 PNG 由 `tool/gen_app_icon.py` 生成（16–256 多尺寸；≤24px 用
  简化形）。
- UI 内一律用 `NLLogo` 组件，不贴图；改几何时同步母版 / 组件 / 生成脚本
  三处（同为 0..96 坐标空间）。

## 参与

见 [CONTRIBUTING.md](CONTRIBUTING.md)。本项目遵循
[贡献者公约](CODE_OF_CONDUCT.md)；安全问题请走 [SECURITY.md](SECURITY.md)
的私密渠道，勿开公开 issue。

## 许可

Apache-2.0，见 [LICENSE](LICENSE)。Copyright 2026 CamThink Team.
