<p align="center">
  <img src="Assets/AppIcon.png" width="128" height="128" alt="Keypulse App Icon" />
</p>

<h1 align="center">Keypulse</h1>

<p align="center">
  一款轻量、零第三方依赖的原生 macOS 密码与 TOTP（2FA）管理工具，支持顶部菜单栏快捷面板与 Chromium（Chrome / Arc）浏览器自动填充。<br/>
  基于 <strong>Swift + SwiftUI + CryptoKit + LocalAuthentication</strong> 构建。
</p>

[介绍文章](https://oynix.com/2026/11/0079dfcda8a4/#more)

---

## 功能特性

- **本地 AES-256-GCM 加密保险库**：采用 `PBKDF2-HMAC-SHA256`（200,000 次迭代）+ `AES-256-GCM` 加密保存至 `~/Library/Application Support/Keypulse/vault.enc`（权限 `0600`）。支持主密码与 **Touch ID** 解锁、一键锁定（`⌘L`）清空内存，以及在设置中通过旧密码或 Touch ID 修改主密码；旧版明文 `accounts.json` 在首次设置主密码后会自动加密迁移。
- **密码 + 2FA 一体化管理**：支持「仅 2FA」「仅用户名与密码」「用户名 + 密码 + 2FA」三种形态。完整实现 RFC 6238 / RFC 4226（`SHA-1`、`SHA-256`、`SHA-512`，6~8 位及自定义周期），内置可自定义字符集（`a-z`、`A-Z`、`0-9`、特殊符号）与长度（8~64 位）的强密码生成器，并支持按需展开 `otpauth://` 链接解析。
- **加密安全笔记（Secure Note）**：主窗口提供独立的「安全笔记」标签页，适合存放 Recovery Codes、密钥片段等敏感多行纯文本。列表卡片不露出正文、查看时默认隐藏防肩窥，与浏览器插件及菜单栏严格隔离，仅限在 App 内查看与复制。
- **S3 兼容云端加密备份**：零第三方依赖实现标准 AWS SigV4 签名，兼容 **AWS S3、Cloudflare R2、Backblaze B2、MinIO、阿里云 OSS** 等平台。`Secret Access Key` 安全存于 macOS 钥匙串，仅上传 AES-256-GCM 密文且每次自动上传 **2 份**（最新覆盖版 + `history/` 时间戳快照）；支持修改自动备份、打开设置实时查询云端最新备份时间与多设备新版本提醒，以及先验密码再覆盖的安全恢复。
- **浏览器自动填充（Chrome / Arc / Edge / Brave）**：内置 Chromium Manifest V3 扩展与原生 `KeypulseNativeHost`，通过本机 Unix Domain Socket（权限 `0600`）仅在主应用解锁状态下提供服务，**主密码与 2FA 密钥永不进入浏览器**：
  - 登录凭据严格按自定义「匹配域名」匹配，且仅返回同时配置了用户名和密码的条目（密码框支持自动读取已填账号做二次过滤，兼容跨域 `iframe` 登录页）。
  - 2FA 验证码支持按域名过滤与 Closed Shadow DOM 隔离浮层，兼容单框及 6 格拆分验证码输入框。
  - 扩展内置固定 RSA 公钥 ID，在「设置 → 浏览器扩展集成」点击「安装插件」即可自动部署并授权。
- **流畅体验与中文拼音搜索**：主窗口采用 `LazyVStack` 懒加载与全局共享 1 秒时钟源，百余条目快速滑动依然流畅；支持原文、全拼、拼音首字母与多词搜索；点击卡片名称打开详情/编辑，点击其余区域一键复制，按住左侧手柄拖拽排序并同步至顶部菜单栏透明毛玻璃面板。
- **应用内更新与 JSON 备份**：启动时静默检测 GitHub Releases 新版本（设置图标亮蓝点提示），支持带进度条的下载取消与一键替换重启；设置弹窗内支持标准 JSON 备份导出与导入。

## 系统要求

- macOS 13.0 (Ventura) 及以上版本
- 从源码编译需要 Swift 5.9+（Xcode 15+ 或 Command Line Tools）

## 浏览器插件安装

插件已内置在 `Keypulse.app` 中（也会随 GitHub Release 同步产出独立 `.zip` 包）：

1. 打开 Keypulse，进入 **设置（`⌘,`）→ 浏览器扩展集成**，点击 **「安装插件」**，Keypulse 会自动将插件部署到系统固定目录并在访达中选中 `BrowserExtension` 文件夹（同时自动授权内置扩展 ID）。
2. 在 Chrome / Arc 打开 `chrome://extensions/` 并开启右上角 **「开发者模式」**。
3. 将访达中的 `BrowserExtension` 文件夹拖入扩展页面即可自动连接使用。

> 后续升级 `Keypulse.app` 时，固定目录内的插件文件会自动同步更新，扩展 ID 保持不变，在浏览器刷新扩展即可。

## 构建与运行

### 1. 运行单元测试

```bash
swift test
```

### 2. 开发模式运行

```bash
swift run Keypulse
```

### 3. 打包为可双击运行的 `Keypulse.app`

```bash
# 支持 arm64 / x86_64 / universal，可按需指定输出目录与版本号
./scripts/build_app.sh arm64 dist
open dist/Keypulse.app
```

> 打包时会自动编译并内置同架构的 `KeypulseNativeHost` 与 `BrowserExtension`。如需替换应用图标，用 `1024×1024` PNG 覆盖 `Assets/AppIcon.png` 后重新执行 `./scripts/build_app.sh` 即可。

### 4. 首次打开未公证 App 提示处理

如果你从 GitHub Releases 下载了预编译的 `Keypulse.app`，macOS 首次打开可能会提示“无法验证开发者”。可以通过以下任一方式放行：
- 在 Finder 中右键点击 `Keypulse.app` → 选择「打开」；或
- 在终端执行：
  ```bash
  xattr -dr com.apple.quarantine /Applications/Keypulse.app
  ```

## 导入 / 导出 JSON 格式

支持标准导出结构（带外层元数据）或纯账号数组格式，`itemType`、`password`、`notes` 与 `domains` 字段均向后兼容旧版备份：

```json
{
  "version": 1,
  "exportedAt": "2026-12-07T02:00:00Z",
  "accounts": [
    {
      "id": "E621E1F8-C36C-495A-93FC-0C247A3E6E5F",
      "itemType": "login",
      "issuer": "GitHub",
      "accountName": "alice@example.com",
      "password": "ExampleStrongPassword123",
      "secret": "JBSWY3DPEHPK3PXP",
      "algorithm": "SHA1",
      "digits": 6,
      "period": 30,
      "domains": ["github.com"],
      "createdAt": "2026-12-01T01:55:00Z",
      "updatedAt": "2026-12-07T01:55:00Z"
    }
  ]
}
```

## 项目结构

```text
Keypulse/
├── Package.swift
├── Assets/
│   └── AppIcon.png
├── BrowserExtension/              # Chromium Manifest V3 浏览器插件（Chrome / Arc）
│   ├── manifest.json
│   ├── background.js
│   ├── content.js
│   ├── popup.html
│   ├── popup.js
│   └── icons/
├── Sources/
│   ├── KeypulseCore/              # TOTP 算法、AES-GCM 加密库、S3 备份、IPC、拼音搜索、更新检查
│   ├── KeypulseApp/               # SwiftUI 主窗口、锁定页、安全笔记、设置弹窗、菜单栏视图
│   └── KeypulseNativeHost/        # Chromium Native Messaging 轻量转发二进制
├── Tests/
│   └── KeypulseCoreTests/         # RFC 6238 向量、加密库、安全笔记、S3 SigV4 与域名匹配测试
├── scripts/
│   ├── build_app.sh               # 编译打包 .app（内置 NativeHost 与浏览器扩展）
│   ├── install_browser_host.sh    # 命令行手动注册 Native Messaging Host 脚本
│   └── generate_icon.swift        # 生成默认 1024x1024 应用图标
└── .github/workflows/
    ├── ci.yml                     # Swift 代码变更时自动编译与单元测试
    └── release.yml                # 推送 v* 标签自动构建 arm64 / universal 与扩展包并发布 Release
```

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
