import SwiftUI
import KeypulseCore

/// Keypulse 设置弹窗：管理主密码/Touch ID、导入导出备份、浏览器扩展授权与检查更新
struct SettingsView: View {
    @ObservedObject var store: AccountStore
    @ObservedObject var biometricManager: BiometricAuthManager
    @ObservedObject var updateManager: UpdateManager
    @ObservedObject var browserHostManager: BrowserHostManager
    @ObservedObject var cloudBackupManager: CloudBackupManager
    @ObservedObject var launchAtLoginManager: LaunchAtLoginManager
    let onImportJSON: () -> Void
    let onExportJSON: () -> Void

    @Environment(\.dismiss) private var dismiss

    // 浏览器扩展输入
    @State private var showAddExtensionInput: Bool = false
    @State private var newExtensionID: String = ""

    // S3 云端备份表单状态
    @State private var showS3ConfigForm: Bool = false
    @State private var s3Draft = S3BackupConfig()
    @State private var showRestoreConfirmation: Bool = false
    @State private var restoreMasterPassword: String = ""

    // 修改主密码状态
    @State private var showChangePasswordForm: Bool = false
    @State private var oldPassword: String = ""
    @State private var newPassword: String = ""
    @State private var confirmNewPassword: String = ""
    @State private var passwordFeedback: String?
    @State private var passwordFeedbackIsError: Bool = false
    @State private var isChangingPassword: Bool = false

    // 开启 Touch ID 需要一次主密码校验以写入 Keychain
    @State private var showEnableTouchIDPrompt: Bool = false
    @State private var touchIDConfirmPassword: String = ""

    var body: some View {
        VStack(spacing: 0) {
            // 顶部标题栏
            HStack {
                Text("设置")
                    .font(.headline)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                        .font(.title3)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    generalSection
                    securitySection
                    cloudBackupSection
                    backupSection
                    browserExtensionSection
                    updateSection
                }
                .padding(20)
            }
        }
        .frame(width: 490, height: 600)
        .onAppear {
            launchAtLoginManager.statusMessage = nil
            launchAtLoginManager.refreshStatus()
            browserHostManager.reload()
            updateManager.checkFeedbackMessage = nil
            s3Draft = cloudBackupManager.config
            cloudBackupManager.refreshRemoteStatus()
        }
        .confirmationDialog(
            "确定要从 S3 云端恢复加密保险库吗？",
            isPresented: $showRestoreConfirmation,
            titleVisibility: .visible
        ) {
            Button("确认恢复并覆盖本地", role: .destructive) {
                cloudBackupManager.restoreFromCloud(store: store, biometricManager: biometricManager)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("Keypulse 会先验证云端密文完整性与主密码，验证通过后将替换本地数据。")
        }
    }

    // MARK: - 通用设置区

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("通用", systemImage: "gearshape")
                .font(.subheadline.weight(.semibold))

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("开机自动开启")
                        .font(.system(size: 12.5, weight: .medium))
                    Text("登录 macOS 时自动启动 Keypulse 并常驻顶部菜单栏")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                Toggle(
                    "",
                    isOn: Binding(
                        get: { launchAtLoginManager.isEnabled },
                        set: { launchAtLoginManager.setEnabled($0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            if launchAtLoginManager.requiresApproval {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text("请在系统设置「登录项」中允许 Keypulse")
                        .font(.caption)
                        .foregroundColor(.orange)
                    Spacer()
                    Button("打开登录项设置") {
                        launchAtLoginManager.openSystemLoginItemsSettings()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            } else if let statusMessage = launchAtLoginManager.statusMessage {
                HStack(spacing: 6) {
                    Image(systemName: launchAtLoginManager.isErrorMessage ? "exclamationmark.triangle.fill" : "info.circle.fill")
                        .foregroundColor(launchAtLoginManager.isErrorMessage ? .orange : .secondary)
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundColor(launchAtLoginManager.isErrorMessage ? .orange : .secondary)
                }
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - 安全与主密码区

    private var securitySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("安全与主密码", systemImage: "lock.shield")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button(showChangePasswordForm ? "收起" : "修改主密码") {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showChangePasswordForm.toggle()
                        passwordFeedback = nil
                    }
                }
                .buttonStyle(.link)
                .font(.caption)
            }

            if biometricManager.isBiometricsAvailable {
                Toggle(isOn: Binding(
                    get: { biometricManager.isTouchIDEnabled },
                    set: { wantEnable in
                        if wantEnable {
                            touchIDConfirmPassword = ""
                            showEnableTouchIDPrompt = true
                            passwordFeedback = nil
                        } else {
                            biometricManager.setTouchIDEnabled(false, masterPassword: nil)
                            showEnableTouchIDPrompt = false
                            passwordFeedback = "已关闭 Touch ID 快捷解锁"
                            passwordFeedbackIsError = false
                        }
                    }
                )) {
                    Text("启用 Touch ID 快捷解锁与验证")
                        .font(.system(size: 12.5))
                }
                .toggleStyle(.checkbox)

                if showEnableTouchIDPrompt {
                    HStack(spacing: 8) {
                        SecureField("请输入当前主密码以启用 Touch ID...", text: $touchIDConfirmPassword)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                            .onSubmit { confirmEnableTouchID() }

                        Button("确认") {
                            confirmEnableTouchID()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(touchIDConfirmPassword.isEmpty)

                        Button("取消") {
                            showEnableTouchIDPrompt = false
                            touchIDConfirmPassword = ""
                        }
                        .controlSize(.small)
                    }
                }
            }

            if showChangePasswordForm {
                VStack(alignment: .leading, spacing: 8) {
                    SecureField("当前主密码（若使用 Touch ID 修改可留空）", text: $oldPassword)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))

                    SecureField("新主密码（至少 4 位）", text: $newPassword)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))

                    SecureField("确认新主密码", text: $confirmNewPassword)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))

                    HStack(spacing: 8) {
                        Button("验证旧密码并修改") {
                            changePasswordWithOldPassword()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(oldPassword.isEmpty || newPassword.isEmpty || confirmNewPassword.isEmpty || isChangingPassword)

                        if biometricManager.isBiometricsAvailable {
                            Button {
                                changePasswordWithTouchID()
                            } label: {
                                Label("使用 Touch ID 修改", systemImage: "touchid")
                            }
                            .controlSize(.small)
                            .disabled(newPassword.isEmpty || confirmNewPassword.isEmpty || isChangingPassword)
                        }
                    }
                }
                .padding(.top, 4)
            }

            if let passwordFeedback {
                HStack(spacing: 6) {
                    Image(systemName: passwordFeedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundColor(passwordFeedbackIsError ? .orange : .green)
                    Text(passwordFeedback)
                        .font(.caption)
                        .foregroundColor(passwordFeedbackIsError ? .orange : .secondary)
                }
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - 云端加密备份（S3 兼容）

    private var cloudBackupSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("云端加密备份（S3 兼容）", systemImage: "icloud.and.arrow.up")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if cloudBackupManager.isConfigured {
                    if cloudBackupManager.isRefreshingRemoteStatus {
                        Text("检查云端中...")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    } else if let latest = cloudBackupManager.formattedLatestBackupTime {
                        Text("云端最新：\(latest)")
                            .font(.caption2)
                            .foregroundColor(cloudBackupManager.hasNewerRemoteBackup ? .blue : .secondary)
                            .monospacedDigit()
                    } else if cloudBackupManager.remoteMetadata?.exists == false {
                        Text("云端尚无备份")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    } else {
                        Text("已配置")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                Button(showS3ConfigForm ? "收起配置" : (cloudBackupManager.isConfigured ? "修改配置" : "配置 S3")) {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        if !showS3ConfigForm {
                            s3Draft = cloudBackupManager.config
                        }
                        showS3ConfigForm.toggle()
                    }
                }
                .buttonStyle(.link)
                .font(.caption)
            }

            if cloudBackupManager.hasNewerRemoteBackup {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                        .foregroundColor(.blue)
                    Text("检测到云端有其他设备上传的新备份\(cloudBackupManager.formattedLatestBackupTime.map { "（\($0)）" } ?? "")，建议先点击「从云端恢复」避免覆盖。")
                        .font(.caption)
                        .foregroundColor(.blue)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack(spacing: 10) {
                Text("仅上传本地 AES-256-GCM 密文，兼容 AWS S3、Cloudflare R2、Backblaze B2、MinIO、阿里云 OSS 等。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                Button {
                    cloudBackupManager.backupNow(store: store)
                } label: {
                    if cloudBackupManager.isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 52)
                    } else {
                        Text("立即备份")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!cloudBackupManager.isConfigured || cloudBackupManager.isBusy)

                Button("从云端恢复") {
                    showRestoreConfirmation = true
                }
                .controlSize(.small)
                .disabled(!cloudBackupManager.isConfigured || cloudBackupManager.isBusy)
            }

            if cloudBackupManager.showRestorePasswordPrompt {
                VStack(alignment: .leading, spacing: 8) {
                    Text("云端备份使用了不同的主密码，请输入该备份对应的主密码：")
                        .font(.caption)
                        .foregroundColor(.orange)

                    HStack(spacing: 8) {
                        SecureField("输入云端备份的主密码...", text: $restoreMasterPassword)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                            .onSubmit { submitRestorePassword() }

                        Button("验证并恢复") {
                            submitRestorePassword()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(restoreMasterPassword.isEmpty)

                        Button("取消") {
                            cloudBackupManager.showRestorePasswordPrompt = false
                            cloudBackupManager.pendingRestoreEncryptedData = nil
                            restoreMasterPassword = ""
                        }
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .background(Color.orange.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if showS3ConfigForm {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Endpoint（如 https://s3.us-west-004.backblazeb2.com 或 R2/MinIO 地址）", text: $s3Draft.endpoint)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))

                    HStack(spacing: 8) {
                        TextField("Region（如 auto / us-east-1）", text: $s3Draft.region)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))

                        TextField("Bucket 名称", text: $s3Draft.bucket)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }

                    TextField("对象路径（默认 keypulse/vault.enc）", text: $s3Draft.objectKey)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))

                    TextField("Access Key ID", text: $s3Draft.accessKeyID)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))

                    SecureField("Secret Access Key（安全保存在 macOS 钥匙串）", text: $s3Draft.secretAccessKey)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))

                    HStack(spacing: 16) {
                        Toggle("每次修改自动备份", isOn: $s3Draft.autoBackup)
                            .toggleStyle(.checkbox)
                            .font(.caption)

                        Toggle("Path-Style 路径（R2/MinIO/B2 推荐）", isOn: $s3Draft.usePathStyle)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                    }

                    HStack {
                        Spacer()
                        Button("保存并测试连接") {
                            cloudBackupManager.saveAndTestConnection(s3Draft)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(cloudBackupManager.isBusy)
                    }
                }
                .padding(.top, 4)
            }

            if let message = cloudBackupManager.feedbackMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: cloudBackupManager.feedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundColor(cloudBackupManager.feedbackIsError ? .orange : .green)
                    Text(message)
                        .font(.caption)
                        .foregroundColor(cloudBackupManager.feedbackIsError ? .orange : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func submitRestorePassword() {
        let pwd = restoreMasterPassword
        cloudBackupManager.confirmRestoreWithPassword(pwd, store: store, biometricManager: biometricManager)
        if !cloudBackupManager.feedbackIsError {
            restoreMasterPassword = ""
        }
    }

    // MARK: - 数据导入与导出区

    private var backupSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("数据导入与导出", systemImage: "externaldrive")
                .font(.subheadline.weight(.semibold))

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("本地保险库已使用 AES-256-GCM 加密存储")
                        .font(.system(size: 12.5))
                    Text("导出的 JSON 为明文备份文件，请妥善保管。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                Button {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        onImportJSON()
                    }
                } label: {
                    Label("导入 JSON", systemImage: "square.and.arrow.down")
                }

                Button {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        onExportJSON()
                    }
                } label: {
                    Label("导出 JSON", systemImage: "square.and.arrow.up")
                }
                .disabled(store.accounts.isEmpty)
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - 浏览器扩展配置区

    private var browserExtensionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("浏览器扩展集成", systemImage: "puzzlepiece.extension")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if browserHostManager.hasHostBinaryAvailable {
                    Text("本地服务就绪")
                        .font(.caption2.weight(.medium))
                        .foregroundColor(.green)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.12))
                        .clipShape(Capsule())
                } else {
                    Text("未检测到 Host")
                        .font(.caption2.weight(.medium))
                        .foregroundColor(.orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.12))
                        .clipShape(Capsule())
                }
            }

            Text("授权指定扩展 ID 后，主窗口解锁状态下可自动填充严格匹配域名的账密与 2FA 动态码。")
                .font(.caption)
                .foregroundColor(.secondary)

            // 插件一键准备与安装指引
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("安装/更新浏览器插件")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("插件还没发布到商店，所以需要手动安装，简单说，就是将插件目录，拖拽进浏览器")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer()

                    Button {
                        browserHostManager.prepareAndRevealBrowserExtension()
                    } label: {
                        if browserHostManager.isPreparingExtension {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 72)
                        } else {
                            Label("安装插件", systemImage: "folder.badge.plus")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(browserHostManager.isPreparingExtension)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("安装步骤：")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.secondary)
                    Text("1.点击「安装插件」，Keypulse 会自动准备好插件并在访达中显示 BrowserExtension 文件夹。")
                    Text("2.在浏览器打开扩展管理页面(chrome://extensions/)并开启「开发者模式」。")
                    Text("3.将 BrowserExtension 拖入扩展页面即可自动连接使用（已自动授权内置扩展 ID）。")
                }
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .background(Color.accentColor.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            // 已授权的扩展 ID 列表
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text("已授权的扩展 ID（\(browserHostManager.extensionIDs.count)）")
                        .font(.caption.weight(.medium))
                        .foregroundColor(.secondary)
                    Spacer()
                    if !browserHostManager.extensionIDs.isEmpty {
                        Button("重新同步") {
                            browserHostManager.applyConfiguration()
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                    Button(showAddExtensionInput ? "收起" : "添加授权") {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showAddExtensionInput.toggle()
                        }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }

                if browserHostManager.extensionIDs.isEmpty {
                    Text("暂未配置任何扩展 ID。点击上方「安装插件」可自动授权，或点击右上角「添加授权」手动添加。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(browserHostManager.extensionIDs.enumerated()), id: \.element) { index, extID in
                            HStack(spacing: 8) {
                                Text(extID)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .textSelection(.enabled)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button {
                                    browserHostManager.removeExtensionID(extID)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11.5))
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("移除该扩展 ID")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)

                            if index < browserHostManager.extensionIDs.count - 1 {
                                Divider().opacity(0.5)
                            }
                        }
                    }
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                }
            }

            // 按需展开添加新扩展 ID 输入框
            if showAddExtensionInput {
                HStack(spacing: 8) {
                    TextField("粘贴 32 位浏览器扩展 ID...", text: $newExtensionID)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .onSubmit {
                            addExtensionID()
                        }

                    Button("添加") {
                        addExtensionID()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(newExtensionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            if let message = browserHostManager.feedbackMessage {
                HStack(spacing: 6) {
                    Image(systemName: browserHostManager.feedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundColor(browserHostManager.feedbackIsError ? .orange : .green)
                    Text(message)
                        .font(.caption)
                        .foregroundColor(browserHostManager.feedbackIsError ? .orange : .secondary)
                }
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - 软件更新区

    private var updateSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("软件更新", systemImage: "icloud.and.arrow.down")
                .font(.subheadline.weight(.semibold))

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("当前版本 \(updateManager.currentVersion)")
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()

                    if let release = updateManager.availableRelease {
                        Text("发现新版本 \(release.version)，点击右侧查看并安装")
                            .font(.caption)
                            .foregroundColor(.blue)
                    } else if updateManager.isChecking {
                        Text("正在检查更新...")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else if let feedback = updateManager.checkFeedbackMessage {
                        Text(feedback)
                            .font(.caption)
                            .foregroundColor(updateManager.checkFeedbackIsError ? .orange : .green)
                    } else {
                        Text("点击检查 GitHub Releases 最新版本")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                if updateManager.availableRelease != nil {
                    Button("查看并安装") {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            updateManager.downloadErrorMessage = nil
                            updateManager.showUpdateSheet = true
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }

                Button {
                    updateManager.checkForUpdatesManually(fromSettings: true)
                } label: {
                    if updateManager.isChecking {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 56)
                    } else {
                        Text("检查更新")
                    }
                }
                .disabled(updateManager.isChecking || updateManager.isDownloading)
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - 交互逻辑

    private func confirmEnableTouchID() {
        passwordFeedback = nil
        do {
            // 通过尝试验证旧密码（不修改）确保输入正确
            try store.changeMasterPassword(oldPassword: touchIDConfirmPassword, newPassword: touchIDConfirmPassword)
            biometricManager.setTouchIDEnabled(true, masterPassword: touchIDConfirmPassword)
            touchIDConfirmPassword = ""
            showEnableTouchIDPrompt = false
            passwordFeedback = "已启用 Touch ID 快捷解锁"
            passwordFeedbackIsError = false
        } catch {
            passwordFeedback = error.localizedDescription
            passwordFeedbackIsError = true
        }
    }

    private func validateNewPasswords() -> Bool {
        guard newPassword.count >= 4 else {
            passwordFeedback = "新主密码长度不能少于 4 位"
            passwordFeedbackIsError = true
            return false
        }
        guard newPassword == confirmNewPassword else {
            passwordFeedback = "两次输入的新主密码不一致"
            passwordFeedbackIsError = true
            return false
        }
        return true
    }

    private func changePasswordWithOldPassword() {
        passwordFeedback = nil
        guard validateNewPasswords() else { return }

        isChangingPassword = true
        defer { isChangingPassword = false }

        do {
            try store.changeMasterPassword(oldPassword: oldPassword, newPassword: newPassword)
            biometricManager.syncPasswordIfEnabled(newPassword)
            oldPassword = ""
            newPassword = ""
            confirmNewPassword = ""
            showChangePasswordForm = false
            passwordFeedback = "主密码修改成功"
            passwordFeedbackIsError = false
        } catch {
            passwordFeedback = error.localizedDescription
            passwordFeedbackIsError = true
        }
    }

    private func changePasswordWithTouchID() {
        passwordFeedback = nil
        guard validateNewPasswords() else { return }

        isChangingPassword = true
        Task {
            do {
                try await biometricManager.authenticate(reason: "验证 Touch ID 以修改 Keypulse 主密码")
                try store.changeMasterPasswordAfterBiometricAuth(newPassword: newPassword)
                biometricManager.syncPasswordIfEnabled(newPassword)
                oldPassword = ""
                newPassword = ""
                confirmNewPassword = ""
                showChangePasswordForm = false
                passwordFeedback = "已通过 Touch ID 验证并修改主密码"
                passwordFeedbackIsError = false
            } catch {
                passwordFeedback = error.localizedDescription
                passwordFeedbackIsError = true
            }
            isChangingPassword = false
        }
    }

    private func addExtensionID() {
        let value = newExtensionID
        browserHostManager.addExtensionID(value)
        if !browserHostManager.feedbackIsError {
            newExtensionID = ""
            showAddExtensionInput = false
        }
    }
}
