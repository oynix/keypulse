import Foundation
import LocalAuthentication
import Security

public enum BiometricAuthError: LocalizedError {
    case notAvailable
    case notConfigured
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notAvailable:
            return "当前设备不支持 Touch ID"
        case .notConfigured:
            return "尚未开启 Touch ID 解锁，请先使用主密码解锁并在设置中开启"
        case .failed(let message):
            return message
        }
    }
}

/// 负责 Touch ID 生物识别验证及主密码在 macOS Keychain 中的安全托管
@MainActor
final class BiometricAuthManager: ObservableObject {
    private static let keychainService = "com.authenticator.keypulse.master"
    private static let keychainAccount = "vault-master-password"
    private static let enabledKey = "Keypulse.touchIDEnabled"

    @Published var isTouchIDEnabled: Bool

    init() {
        self.isTouchIDEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    var isBiometricsAvailable: Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    var canUnlockWithTouchID: Bool {
        isBiometricsAvailable && isTouchIDEnabled && hasSavedPasswordInKeychain()
    }

    /// 启用或关闭 Touch ID 解锁（需要传入当前已验证的主密码以写入 Keychain）
    func setTouchIDEnabled(_ enabled: Bool, masterPassword: String?) {
        isTouchIDEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        if enabled, let password = masterPassword, !password.isEmpty {
            savePasswordToKeychain(password)
        } else if !enabled {
            deletePasswordFromKeychain()
        }
    }

    /// 修改主密码后同步更新 Keychain（若已开启 Touch ID）
    func syncPasswordIfEnabled(_ newPassword: String) {
        guard isTouchIDEnabled else { return }
        savePasswordToKeychain(newPassword)
    }

    /// 仅执行 Touch ID 身份验证（用于设置中免旧密码修改主密码）
    func authenticate(reason: String) async throws {
        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError) else {
            throw BiometricAuthError.notAvailable
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { success, error in
                if success {
                    continuation.resume()
                } else {
                    let message = error?.localizedDescription ?? "Touch ID 验证未通过"
                    continuation.resume(throwing: BiometricAuthError.failed(message))
                }
            }
        }
    }

    /// 通过 Touch ID 验证后从 Keychain 取出主密码用于解锁保险库
    func retrieveMasterPasswordWithTouchID(reason: String = "使用 Touch ID 解锁 Keypulse") async throws -> String {
        guard canUnlockWithTouchID else {
            throw BiometricAuthError.notConfigured
        }
        try await authenticate(reason: reason)
        guard let password = loadPasswordFromKeychain(), !password.isEmpty else {
            throw BiometricAuthError.notConfigured
        }
        return password
    }

    // MARK: - macOS Keychain 操作

    private func savePasswordToKeychain(_ password: String) {
        let data = Data(password.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount
        ]
        SecItemDelete(query as CFDictionary)

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    private func loadPasswordFromKeychain() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func hasSavedPasswordInKeychain() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    private func deletePasswordFromKeychain() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
    }
}
