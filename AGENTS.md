# Keypulse 项目指引

Keypulse 是一款零第三方依赖的原生 macOS 13+ TOTP（2FA）验证器，采用 **Swift 5.9 + SwiftUI + AppKit + CryptoKit** 构建（Swift Package 项目）。

## 目录结构

- `Sources/KeypulseCore/`：核心库（RFC 6238 TOTP 算法、Base32、`otpauth://` 解析、本地 JSON 存储与导入/导出、中文全拼/首字母搜索匹配）
- `Sources/KeypulseApp/`：macOS 界面（主窗口、卡片列表、添加/编辑弹窗、顶部菜单栏 `MenuBarExtra`）
- `Tests/KeypulseCoreTests/`：核心单元测试（含 RFC 6238 SHA-1/256/512 测试向量、CRUD、拖拽排序持久化、拼音搜索）
- `Assets/AppIcon.png`：`1024×1024` 应用图标源文件（打包时自动生成 `.icns`）
- `scripts/build_app.sh`：编译、生成图标、动态注入版本号、Ad-hoc 签名并打包 `Keypulse.app`

## 关键约定

- **应用标识**：Name `Keypulse`，Bundle ID `com.authenticator.keypulse`
- **数据存储**：`~/Library/Application Support/Keypulse/accounts.json`（权限 `0600`，支持旧版 `MacAuthenticator` 路径自动迁移）
- **交互行为**：
  - 关闭主窗口隐藏 Dock 图标，保留顶部菜单栏常驻（禁止拖出移除，重开 App 自动唤出主窗口）
  - 仅按住卡片左侧三条短线手柄可上下拖拽排序，松手持久化并同步至菜单栏
  - 菜单栏弹窗采用原生透明毛玻璃风格，点击复制后在倒计时左侧显示「已复制」
  - 主窗口与菜单栏搜索均支持原文、全拼、拼音首字母及空格多词匹配
- **发布流程**：默认分支 `master`；推送 `v*` 标签触发 `.github/workflows/release.yml`，自动构建 `arm64` + `universal` 双包，Release 标题为去掉 `v` 的纯数字版本号并注入 `Info.plist`；Workflow 中 `uses:` 保持锁定完整 Commit SHA。

## 常用命令

```bash
# 运行测试
swift test

# 打包 arm64 / universal 版本
./scripts/build_app.sh arm64 dist
./scripts/build_app.sh universal dist/universal

# 清理编译缓存（移动目录后如遇构建异常可执行）
swift package clean
```
