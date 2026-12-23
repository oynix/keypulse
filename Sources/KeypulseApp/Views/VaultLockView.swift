import SwiftUI
import AppKit
import KeypulseCore

/// 密码错误时的经典左右抖动效果
private struct ShakeEffect: GeometryEffect {
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        let translation = 8 * sin(animatableData * .pi * 4)
        return ProjectionTransform(CGAffineTransform(translationX: translation, y: 0))
    }
}

/// 主窗口锁定与首次设置主密码界面
struct VaultLockView: View {
    private enum FocusField: Hashable {
        case setupPassword
        case unlockPassword
    }

    @ObservedObject var store: AccountStore
    @ObservedObject var biometricManager: BiometricAuthManager
    @Environment(\.colorScheme) private var colorScheme

    @State private var password: String = ""
    @State private var confirmPassword: String = ""
    @State private var showSetupPassword: Bool = false
    @State private var enableTouchIDOnSetup: Bool = true
    @State private var errorMessage: String?
    @State private var isBusy: Bool = false
    @State private var shakeTrigger: CGFloat = 0
    @FocusState private var focusedField: FocusField?

    var body: some View {
        VStack(spacing: 22) {
            Spacer()

            // 图标与标题
            VStack(spacing: 12) {
                Group {
                    if let appIcon = NSApplication.shared.applicationIconImage {
                        Image(nsImage: appIcon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 72, height: 72)
                            .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 10, y: 4)
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Color.accentColor.gradient)
                                .frame(width: 64, height: 64)
                            Image(systemName: store.vaultState == .needsSetup ? "lock.shield.fill" : "lock.fill")
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundColor(.white)
                        }
                    }
                }

                if store.vaultState == .needsSetup {
                    Text("设置 Keypulse 主密码")
                        .font(.title2.weight(.semibold))
                    Text("所有账号密码与 2FA 密钥将使用 AES-256-GCM 加密保存在本地，设置主密码后方可使用应用与浏览器扩展。")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                } else {
                    Text("Keypulse 已锁定")
                        .font(.title2.weight(.semibold))
                    Text("请输入主密码或使用 Touch ID 解锁保险库")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }

            // 表单卡片
            VStack(alignment: .leading, spacing: 12) {
                if store.vaultState == .needsSetup {
                    if store.hasLegacyPlaintextAccounts {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle.fill")
                                .foregroundColor(.blue)
                            Text("检测到旧版明文账号数据，设置主密码后将自动加密迁移。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.blue.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }

                    HStack(spacing: 6) {
                        Group {
                            if showSetupPassword {
                                TextField("设置主密码（至少 4 位）", text: $password)
                            } else {
                                SecureField("设置主密码（至少 4 位）", text: $password)
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedField, equals: .setupPassword)
                        .onSubmit { submitSetup() }

                        Button {
                            showSetupPassword.toggle()
                        } label: {
                            Image(systemName: showSetupPassword ? "eye.slash" : "eye")
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help(showSetupPassword ? "隐藏主密码" : "显示主密码")
                    }

                    Group {
                        if showSetupPassword {
                            TextField("再次确认主密码", text: $confirmPassword)
                        } else {
                            SecureField("再次确认主密码", text: $confirmPassword)
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { submitSetup() }

                    if biometricManager.isBiometricsAvailable {
                        Toggle("启用 Touch ID 快捷解锁", isOn: $enableTouchIDOnSetup)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                    }

                    Button {
                        submitSetup()
                    } label: {
                        Text("创建加密保险库并开始使用")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(password.isEmpty || confirmPassword.isEmpty || isBusy)
                } else {
                    SecureField("输入主密码...", text: $password)
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedField, equals: .unlockPassword)
                        .modifier(ShakeEffect(animatableData: shakeTrigger))
                        .onSubmit { submitUnlock() }

                    Button {
                        submitUnlock()
                    } label: {
                        Text("解锁")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(password.isEmpty || isBusy)

                    if biometricManager.canUnlockWithTouchID {
                        Button {
                            unlockWithTouchID()
                        } label: {
                            Label("使用 Touch ID 解锁", systemImage: "touchid")
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.large)
                        .disabled(isBusy)
                    }
                }

                if let errorMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                }
            }
            .padding(20)
            .frame(width: 340)
            .background(colorScheme == .dark ? Color.white.opacity(0.055) : Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.10) : Color.primary.opacity(0.08),
                        lineWidth: 1
                    )
            )
            .shadow(color: colorScheme == .dark ? .clear : .black.opacity(0.06), radius: 12, y: 4)

            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            ZStack {
                (colorScheme == .dark
                    ? Color(nsColor: .windowBackgroundColor)
                    : Color(red: 0.962, green: 0.966, blue: 0.974))
                RadialGradient(
                    colors: [
                        Color.accentColor.opacity(colorScheme == .dark ? 0.10 : 0.06),
                        Color.clear
                    ],
                    center: .top,
                    startRadius: 20,
                    endRadius: 340
                )
            }
            .ignoresSafeArea()
        )
        .onAppear {
            focusInitialField()
        }
        .onChange(of: store.vaultState) { _ in
            focusInitialField()
        }
    }

    private func focusInitialField() {
        DispatchQueue.main.async {
            focusedField = store.vaultState == .needsSetup ? .setupPassword : .unlockPassword
        }
    }

    private func submitSetup() {
        errorMessage = nil
        guard password.count >= 4 else {
            errorMessage = "主密码长度不能少于 4 位"
            return
        }
        guard password == confirmPassword else {
            errorMessage = "两次输入的主密码不一致"
            return
        }

        isBusy = true
        defer { isBusy = false }

        do {
            try store.setupMasterPassword(password)
            if biometricManager.isBiometricsAvailable {
                biometricManager.setTouchIDEnabled(enableTouchIDOnSetup, masterPassword: password)
            }
            password = ""
            confirmPassword = ""
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func submitUnlock() {
        errorMessage = nil
        guard !password.isEmpty else { return }

        isBusy = true
        defer { isBusy = false }

        do {
            try store.unlock(with: password)
            biometricManager.syncPasswordIfEnabled(password)
            password = ""
        } catch {
            errorMessage = error.localizedDescription
            password = ""
            withAnimation(.easeInOut(duration: 0.36)) {
                shakeTrigger += 1
            }
            focusInitialField()
        }
    }

    private func unlockWithTouchID() {
        errorMessage = nil
        isBusy = true

        Task {
            do {
                let savedPassword = try await biometricManager.retrieveMasterPasswordWithTouchID()
                try store.unlock(with: savedPassword)
                password = ""
            } catch {
                errorMessage = error.localizedDescription
            }
            isBusy = false
        }
    }
}
