<p align="center">
  <img src="Assets/AppIcon.png" width="120" height="120" alt="Keypulse" />
</p>

<h1 align="center">Keypulse</h1>

<p align="center">macOS 上的 2FA 验证器和密码管理器，常驻菜单栏，网页里能直接填。</p>

[介绍文章](https://oynix.com/2026/11/0079dfcda8a4/#more)

Keypulse 是一个原生 macOS 应用，用来管理 TOTP 验证码、登录账号和敏感笔记。数据默认只保存在本机；开启 S3 备份后，上传的也只是加密后的密文。

## 功能

### 2FA 验证码

支持标准 TOTP（RFC 6238），SHA-1 / SHA-256 / SHA-512，验证码位数可选 6、7、8 位，刷新周期也可以改。列表里带倒计时，点一下即可复制。`otpauth://` 链接可以直接粘贴导入。

### 密码管理

同一条目可以是纯 2FA、纯账号密码，或者两者都有。内置密码生成器，长度 8 到 64 位，大小写字母、数字、符号都可以按需勾选。浏览器访问对应网站时，扩展会按条目里配置的匹配域名给出账号密码。

### 安全笔记

主窗口有一个独立的「安全笔记」标签页，适合放恢复码、密钥片段这类多行文本。列表里不显示正文，点开才能看到内容；这类笔记也不会出现在菜单栏和浏览器扩展里。

### 搜索与菜单栏

搜索支持服务名、账号、中文全拼和拼音首字母，多个关键词用空格隔开。主窗口和菜单栏面板共用同一套搜索。

菜单栏图标常驻，不打开主窗口也能查看和复制验证码，面板是原生的透明毛玻璃样式。关闭主窗口后 Dock 图标会隐藏，只留菜单栏；再从启动台或 Spotlight 打开就会回到主窗口。

列表里点卡片名称进入编辑，点卡片其他区域复制当前的验证码或密码，按住左侧的手柄可以上下拖动排序，菜单栏里的顺序会跟着变。

### 浏览器自动填充

支持 Chrome、Arc、Edge、Brave 等 Chromium 浏览器。扩展通过 Native Messaging 连接本机的 Keypulse，只在本应用解锁时工作，主密码和 2FA 密钥不会进入浏览器。

- 账号密码：严格按条目里配置的匹配域名返回，且要求条目同时有用户名和密码。在密码框上会自动读取页面上已填的账号做二次筛选，跨域 iframe 的登录页也能用。
- 2FA 验证码：点验证码输入框就会弹出面板，单个输入框和拆成多格的输入框都支持。面板放在 Closed Shadow DOM 里，不受网页样式和脚本影响。

首次使用需要在浏览器里加载一次扩展：

1. 打开 Keypulse，进入「设置（⌘,）→ 浏览器扩展集成」，点「安装插件」。应用会把扩展准备到固定目录，并在访达中选中 `BrowserExtension` 文件夹。
2. 在浏览器打开 `chrome://extensions/`，开启右上角的「开发者模式」。
3. 把访达里的 `BrowserExtension` 文件夹拖进扩展页面。

扩展使用固定 ID。升级 Keypulse 后，固定目录里的扩展文件会自动更新，在扩展页点一次「重新加载」，再刷新已经打开的页面就能用上新版本。

### S3 云端备份

在设置里填 S3 兼容存储的地址、Bucket 和密钥即可，兼容 AWS S3、Cloudflare R2、Backblaze B2、MinIO、阿里云 OSS 等服务。Secret Access Key 存在 macOS 钥匙串里，不写进配置文件。

打开「每次修改自动备份」后，每次改动会上传两份：一份覆盖最新备份，一份带时间戳放进 `history/`。换设备时可以从云端恢复，恢复前需要验证主密码，避免误覆盖本地数据。

### 更新

打开主窗口时会静默检查一次 GitHub Releases，有新版本就在设置图标上亮一个蓝点，不会弹窗打扰。更新时显示下载进度，也可以取消；下载完成后可以一键替换并重启。

## 安全与数据

- 保险库文件位于 `~/Library/Application Support/Keypulse/vault.enc`，权限 `0600`。
- 加密使用 AES-256-GCM，密钥由主密码经 PBKDF2-HMAC-SHA256（200,000 次迭代）派生。
- 解锁可以用主密码，也可以在设置里开启 Touch ID；开启后主密码会交给 macOS 钥匙串保管。
- `⌘L` 一键锁定，立即清空内存中的明文。
- 旧版本的明文 `accounts.json` 会在首次设置主密码后自动加密迁移。

## 安装

需要 macOS 13.0 (Ventura) 及以上。从 [Releases](https://github.com/oynix/keypulse/releases) 下载 `Keypulse-*-macOS-arm64.zip` 或 `Keypulse-*-macOS-universal.zip`，解压后把 `Keypulse.app` 拖进「应用程序」。Apple Silicon 用 arm64 包就够，universal 包同时支持 Intel。

首次启动会要求设置主密码，之后每次打开用主密码或 Touch ID 解锁。

首次打开如果提示「无法验证开发者」，可以在 Finder 里右键点击 App 选择「打开」，或者执行：

```bash
xattr -dr com.apple.quarantine /Applications/Keypulse.app
```

## 从源码构建

需要 macOS 13.0 及以上、Swift 5.9+（Xcode 15 或更新的命令行工具）。

```bash
swift test                          # 单元测试
swift run Keypulse                  # 开发模式运行
./scripts/build_app.sh arm64 dist   # 打包成 .app
open dist/Keypulse.app
```

`build_app.sh` 第一个参数是架构（`arm64`、`x86_64`、`universal`），第二个是输出目录，第三个是版本号，不填就取最近的 git tag。打包时会一并编译 `KeypulseNativeHost`、内置浏览器扩展。换图标的话，用 1024×1024 的 PNG 覆盖 `Assets/AppIcon.png` 再打包即可。

## 导入与导出

设置里支持导出和导入 JSON 备份，也支持直接粘贴 `otpauth://` 链接。导出大概长这样，除 `id` 和 `issuer` 外其余字段都有默认值，旧版备份也能继续导入：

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
      "domains": ["github.com"]
    }
  ]
}
```

## 项目结构

```text
Keypulse/
├── BrowserExtension/          # Chromium 扩展（Chrome / Arc / Edge / Brave）
├── Sources/
│   ├── KeypulseCore/          # TOTP、加密、S3 备份、IPC、拼音搜索、更新检查
│   ├── KeypulseApp/           # SwiftUI 主窗口、菜单栏、设置
│   └── KeypulseNativeHost/    # Native Messaging 转发程序
├── Tests/KeypulseCoreTests/
├── scripts/
│   ├── build_app.sh
│   ├── install_browser_host.sh
│   └── generate_icon.swift
└── .github/workflows/         # CI 与 Release
```

## 开源协议

[MIT License](LICENSE)
