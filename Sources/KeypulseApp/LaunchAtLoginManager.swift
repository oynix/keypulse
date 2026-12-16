import Foundation
import ServiceManagement

/// 管理 macOS 开机自动开启（基于原生 ServiceManagement.SMAppService.mainApp）
@MainActor
final class LaunchAtLoginManager: ObservableObject {
    private static let initializedKey = "com.authenticator.keypulse.launchAtLogin.initialized"
    private static let preferredKey = "com.authenticator.keypulse.launchAtLogin.preferred"

    @Published private(set) var isEnabled: Bool = true
    @Published private(set) var requiresApproval: Bool = false
    @Published var statusMessage: String?
    @Published var isErrorMessage: Bool = false

    private var isRunningFromAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension.lowercased() == "app"
    }

    init() {
        bootstrapDefaultIfNeeded()
        refreshStatus()
    }

    /// 首次以 Keypulse.app 运行时默认开启开机自启；用户后续手动关闭后不会再强制重开
    private func bootstrapDefaultIfNeeded() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.preferredKey) == nil {
            defaults.set(true, forKey: Self.preferredKey)
        }

        guard isRunningFromAppBundle else { return }
        guard !defaults.bool(forKey: Self.initializedKey) else { return }

        defaults.set(true, forKey: Self.initializedKey)
        let currentStatus = SMAppService.mainApp.status
        if currentStatus != .enabled && currentStatus != .requiresApproval {
            do {
                try SMAppService.mainApp.register()
            } catch {
                // 首次自动注册失败时不阻塞启动，保留默认偏好供用户在设置中查看或重试
            }
        }
    }

    /// 同步系统「登录项」中的真实状态
    func refreshStatus() {
        guard isRunningFromAppBundle else {
            let defaults = UserDefaults.standard
            isEnabled = defaults.object(forKey: Self.preferredKey) as? Bool ?? true
            requiresApproval = false
            return
        }

        let status = SMAppService.mainApp.status
        switch status {
        case .enabled:
            isEnabled = true
            requiresApproval = false
        case .requiresApproval:
            isEnabled = true
            requiresApproval = true
        case .notRegistered, .notFound:
            isEnabled = false
            requiresApproval = false
        @unknown default:
            isEnabled = false
            requiresApproval = false
        }
    }

    /// 切换开机自动开启状态
    func setEnabled(_ enabled: Bool) {
        let defaults = UserDefaults.standard
        defaults.set(enabled, forKey: Self.preferredKey)
        statusMessage = nil
        isErrorMessage = false

        guard isRunningFromAppBundle else {
            isEnabled = enabled
            requiresApproval = false
            statusMessage = "当前为开发调试模式，请运行打包后的 Keypulse.app 以生效开机自启"
            isErrorMessage = false
            return
        }

        defaults.set(true, forKey: Self.initializedKey)

        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
                    try SMAppService.mainApp.unregister()
                }
            }
            refreshStatus()
            if enabled && requiresApproval {
                statusMessage = "已请求开启，请在系统设置「登录项」中允许 Keypulse"
                isErrorMessage = false
            }
        } catch {
            refreshStatus()
            statusMessage = enabled
                ? "开启开机自启失败：\(error.localizedDescription)"
                : "关闭开机自启失败：\(error.localizedDescription)"
            isErrorMessage = true
        }
    }

    /// 打开 macOS「系统设置 → 通用 → 登录项」
    func openSystemLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
