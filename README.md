<p align="center">
  <img src="Assets/AppIcon.png" width="128" height="128" alt="Keypulse App Icon" />
</p>

<h1 align="center">Keypulse</h1>

<p align="center">
  一款轻量、零第三方依赖的原生 macOS TOTP 一次性验证码（2FA）桌面与菜单栏应用。<br/>
  基于 <strong>Swift + SwiftUI + CryptoKit</strong> 构建。
</p>

[介绍文章](https://oynix.com/2026/11/0079dfcda8a4/#more)

---

## 功能特性

- **标准 TOTP 算法**：完整实现 RFC 6238 / RFC 4226，支持 `SHA-1`、`SHA-256`、`SHA-512`，支持 6~8 位验证码及自定义刷新周期，已通过 RFC 官方测试向量校验。
- **添加与修改账号**：支持手动输入 Base32 密钥，也支持粘贴 `otpauth://totp/...` 链接一键解析；输入合法密钥后实时预览当前验证码与倒计时。
- **实时展示与一键复制**：主窗口卡片式展示大号等宽验证码与平滑倒计时圆环（剩余 ≤ 5 秒高亮提醒），点击卡片即复制；内置 macOS 顶部菜单栏快捷面板，随时快速复制。
- **丝滑拖拽排序**：按住卡片左侧三条短线手柄可上下拖动自定义排序，自动持久化并实时同步至菜单栏列表。
- **JSON 导出与导入**：支持将所有账号导出为带缩进与时间戳的标准 JSON 备份文件，并支持从 JSON 恢复（自动跳过重复项与无效密钥）。
- **本地离线存储**：所有密钥仅保存在本地 `~/Library/Application Support/Keypulse/accounts.json`（文件权限 `0600`），无任何网络请求。

## 系统要求

- macOS 13.0 (Ventura) 及以上版本
- 从源码编译需要 Swift 5.9+（Xcode 15+ 或 Command Line Tools）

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
./scripts/build_app.sh
open dist/Keypulse.app
```

> 如需替换应用图标，直接用 `1024×1024` PNG 覆盖 `Assets/AppIcon.png`，再重新执行 `./scripts/build_app.sh` 即可。

### 4. 首次打开未签名 App 提示处理

如果你从 GitHub Releases 下载了预编译的 `Keypulse.app` 且未经过 Apple 公证，macOS 首次打开可能会提示“无法验证开发者”。可以通过以下任一方式放行：
- 在 Finder 中右键点击 `Keypulse.app` → 选择「打开」；或
- 在终端执行：
  ```bash
  xattr -dr com.apple.quarantine /Applications/Keypulse.app
  ```

## 导入 / 导出 JSON 格式

支持标准导出结构（带外层元数据）或纯账号数组格式：

```json
{
  "version": 1,
  "exportedAt": "2026-12-01T02:00:00Z",
  "accounts": [
    {
      "id": "E621E1F8-C36C-495A-93FC-0C247A3E6E5F",
      "issuer": "GitHub",
      "accountName": "alice@example.com",
      "secret": "JBSWY3DPEHPK3PXP",
      "algorithm": "SHA1",
      "digits": 6,
      "period": 30,
      "createdAt": "2026-12-01T01:55:00Z",
      "updatedAt": "2026-12-01T01:55:00Z"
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
├── Sources/
│   ├── KeypulseCore/          # TOTP 算法、Base32、URI 解析、数据存储
│   └── KeypulseApp/           # SwiftUI 主窗口、编辑器、菜单栏视图
├── Tests/
│   └── KeypulseCoreTests/     # RFC 6238 向量、CRUD、排序与导入导出测试
├── scripts/
│   ├── build_app.sh           # 编译并打包为 macOS .app
│   └── generate_icon.swift    # 生成默认 1024x1024 应用图标
└── .github/workflows/
    ├── ci.yml                 # Push / PR 自动测试与构建
    └── release.yml            # 推送 v* 标签自动打包并发布 GitHub Release
```

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
