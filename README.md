# heard-anker-app

基于 [`imraywang/openbean`](https://github.com/imraywang/openbean)（Apache-2.0）Fork 并精简改造的 **安克 AI 录音豆（D3200 / Soundcore Work）iOS 脱云采集上传端**，直接对接 [`heard`](../heard) 服务端的 HTTP 收件箱（`POST /api/v1/ingest/upload`）。

## 相比上游 `openbean` 的改动

- **精简定位**：移除了 macOS 桌面端、`sherpa-onnx` 离线转写模型、端侧大模型摘要、本地日记/Obsidian 与 MCP；iPhone 端只做**轻量采集 + 解密 + 校验 + 上传**，重算力转写、声纹与记忆库入库全部交给 `heard` 服务端。
- **账号权限自适应 & iOS 17+**：移除 iOS 26 独占 API 与第三方二进制依赖，**运行时自动读取签名描述文件（`embedded.mobileprovision`）判断是否具备 `HotspotConfiguration` 权限**——付费 Apple Developer 签名自动启用 `NEHotspotConfigurationManager` 一键自动切热点，免费 Apple ID（无该权限）或切换失败时自动降级为手动切热点引导，同一份代码通吃两类账号。
- **合并上游 PR #3（海外 `03.56+ / 03.68` 绑定认证）**：保留国行 `4.92.3.06` 免认证直连（`2E/01` ECDH），同时在 `OpenBeanKit` 与设置页中预留海外版 `0B/87 → 0B/88` 绑定、`0B/8B` 鉴权与 `1B/0E → 1A/0E` 列表回退。
- **对接 `heard` HTTP Ingest**：严格遵循 `heard/contracts/ingest-meta.schema.json`（v1.0），流式分块构造 `multipart/form-data`（`meta` + `audio`），Bearer Token 存入 iOS Keychain；同时在本地保存硬件双击打点时间戳侧车文件（`*.marks.json`）。
- **两段式防误删门禁**：必须同时满足 **① 本地 `.ogg` 全量解码时长核验通过** 且 **② 收到 `heard` 返回 HTTP `200/201` 确认（含 `asset_id`）** 才允许发 `1A/10` 删机指令；默认关闭自动删机（仅手动触发）。
- **自适应 Wi-Fi 快传**：日常默认走 **BLE 后台静默同步**（`bluetooth-central` 状态恢复）；大文件可在电量 `> 30%` 时触发 Wi-Fi SoftAP 快传（保留 `openbean` 四项 iOS 防线），运行时按签名权限自动选择一键切热点或手动切热点。

## 目录结构

```text
.
├── Package.swift                 # 纯 Swift 包：OpenBeanKit + HeardSyncKit + openbean CLI
├── Sources/
│   ├── OpenBeanKit/              # 源自 openbean（含 PR #3 海外 03.56+/03.68 认证），零外部依赖
│   ├── HeardSyncKit/             # heard HTTP 流式上传、Keychain、本地索引与两段式删机门禁
│   └── openbean/                 # 可选 macOS BLE 命令行工具（支持 list / pull / bind）
├── Tests/
│   ├── OpenBeanKitTests/         # 106 项硬件协议、解密、续传、Wi-Fi 与绑定认证单测
│   └── HeardSyncKitTests/        # heard 契约、流式上传与两段式防误删单测
├── App/
│   ├── HeardAnker.xcodeproj/     # iOS 17+ 工程（无付费 entitlements，Automatic Signing）
│   └── HeardAnker/               # 极简三标签 SwiftUI 壳（同步 / 设置 / 日志）
└── docs/PROTOCOL.md              # D3200 BLE / Wi-Fi / 加密 / 03.56+ 认证协议文档
```

## 真机编译安装（免费 Apple ID / 付费开发者账号通用）

1. 用 Xcode 打开 `App/HeardAnker.xcodeproj`。
2. 按你的签名账号选择顶部 **Scheme**（Xcode 会在签名前校验 `.entitlements`，无法在单次构建里对免费账号静默忽略付费 capability，因此用两个 Scheme 区分构建期权限，运行时代码完全一致）：
   - **免费 Apple ID（7 天续签）或通用默认**：使用 **`HeardAnker`** Scheme（不声明付费 entitlement，运行时自动走手动切热点）。
   - **付费 Apple Developer 账号（$99/年）**：切换到 **`HeardAnker-AutoWiFi`** Scheme（启用 `HeardAnkerAutoWiFi.entitlements`，运行时自动检测并开启一键自动切热点）。
3. 选中 `HeardAnker` Target → **Signing & Capabilities**：
   - **Team** 选择你的 Apple ID；
   - 如提示 Bundle Identifier 冲突，将 `local.heard.anker` 改为你自己的唯一后缀（例如 `com.yourname.heard.anker`）。
4. 连接 iPhone 并点击 **Run**；首次安装后在 iPhone「设置 → 通用 → VPN 与设备管理」信任开发者证书。
5. 在 App「设置」页填入你的 `heard` 服务地址（如 `http://192.168.x.x:4327`、Tailscale 地址或 HTTPS 域名）与 `HEARD_AUTH_TOKEN`，点击「测试连接」。

## 使用与联调注意

- **国行 D3200（`4.92.3.06`）**：**切勿升级固件**；联调期间无需在飞书里解绑（避免销毁首绑赠品），只需在 iPhone 系统设置里暂时关闭飞书 App 的蓝牙权限，防止飞书后台抢连。
- **后台静默拉取**：依赖 iOS `bluetooth-central` 状态恢复，请勿手动上滑强杀 App。
- **海外 `03.56+ / 03.68`**：在「设置 → 海外固件 03.56+/03.68 绑定认证」导入 `accountId + bindingKeyHex`，或对未绑定设备发起 `0B/87` 绑定（需按一次充电盒按键确认）。国行 `4.92` 留空即可。

## 运行测试

```bash
# 运行全部 Swift 单元测试（OpenBeanKit + HeardSyncKit）
swift test

# 验证 iOS App 模拟器编译
xcodebuild -project App/HeardAnker.xcodeproj -scheme HeardAnker \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

## 发布版本（GitHub Actions）

推送 `v*` 标签（例如 `git tag v0.1.0 && git push origin v0.1.0`）或在 GitHub Actions 手动触发 `Release` workflow 后，将自动运行全部 Swift 单元测试、校验双 Scheme 编译，并打包发布未签名 `.ipa`（`HeardAnker-<tag>-unsigned.ipa`）与 `SHA256SUMS.txt` 到 GitHub Releases，可直接通过 AltStore / SideStore / Sideloadly 侧载签名安装。

## 许可

本项目沿用上游 `openbean` 的 **Apache License 2.0**（见 `LICENSE` 与 `NOTICE`）。
