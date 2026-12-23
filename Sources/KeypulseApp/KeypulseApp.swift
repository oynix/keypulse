import SwiftUI
import AppKit
import KeypulseCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowCloseObserver: NSObjectProtocol?
    var onWillTerminate: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 监听窗口关闭：当所有主窗口都关闭后，切换为 .accessory 隐藏 Dock 图标，仅保留顶部菜单栏图标
        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let closingWindow = notification.object as? NSWindow,
                  closingWindow.canBecomeMain,
                  !(closingWindow is NSPanel) else {
                return
            }
            DispatchQueue.main.async {
                self?.updateDockVisibilityAfterWindowClose(closingWindow: closingWindow)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 关闭主窗口不退出应用，保持菜单栏常驻
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // 当用户重新从 Spotlight / 应用程序打开 Keypulse 时，恢复 Dock 图标并唤出主窗口
        if !flag {
            NSApplication.shared.setActivationPolicy(.regular)
            NotificationCenter.default.post(name: .reopenMainWindow, object: nil)
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        return true
    }

    private func updateDockVisibilityAfterWindowClose(closingWindow: NSWindow) {
        let hasOtherVisibleMainWindow = NSApplication.shared.windows.contains { window in
            window !== closingWindow &&
            window.isVisible &&
            window.canBecomeMain &&
            !(window is NSPanel)
        }
        if !hasOtherVisibleMainWindow {
            NSApplication.shared.setActivationPolicy(.accessory)
        }
    }

    deinit {
        if let observer = windowCloseObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}

/// 持有本地 Unix Domain Socket 服务端，向 KeypulseNativeHost 安全提供已解锁状态下的凭据与 2FA 服务
@MainActor
final class VaultIPCCoordinator: ObservableObject {
    private var server: VaultIPCServer?

    func startIfNeeded(store: AccountStore, onRequestUnlockWindow: @escaping () -> Void) {
        guard server == nil else { return }

        let ipcServer = VaultIPCServer { request in
            if request.action == "unlock" {
                DispatchQueue.main.async {
                    onRequestUnlockWindow()
                }
                return NativeHostResponse(ok: true, state: "locked")
            }

            // 同步切回主线程读取当前锁定状态与内存账号（微秒级）
            var response = NativeHostResponse(ok: false, state: "locked", error: "内部状态异常")
            let semaphore = DispatchSemaphore(value: 0)
            DispatchQueue.main.async {
                response = NativeHostService.handle(
                    request: request,
                    vaultState: store.vaultState,
                    accounts: store.accounts
                )
                semaphore.signal()
            }
            _ = semaphore.wait(timeout: .now() + 2)
            return response
        }

        ipcServer.start()
        self.server = ipcServer
    }

    func stop() {
        server?.stop()
        server = nil
    }
}

@main
struct KeypulseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = AccountStore(encrypted: true)
    @StateObject private var biometricManager = BiometricAuthManager()
    @StateObject private var updateManager = UpdateManager()
    @StateObject private var browserHostManager = BrowserHostManager()
    @StateObject private var cloudBackupManager = CloudBackupManager()
    @StateObject private var launchAtLoginManager = LaunchAtLoginManager()
    @StateObject private var ipcCoordinator = VaultIPCCoordinator()
    @Environment(\.openWindow) private var openWindow

    init() {
        // 启动时展示主窗口与 Dock 图标
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        Window("Keypulse", id: "main") {
            ContentView(
                store: store,
                biometricManager: biometricManager,
                updateManager: updateManager,
                browserHostManager: browserHostManager,
                cloudBackupManager: cloudBackupManager,
                launchAtLoginManager: launchAtLoginManager
            )
            .frame(minWidth: 520, minHeight: 520)
            .onAppear {
                NSApplication.shared.setActivationPolicy(.regular)
                NSApplication.shared.activate(ignoringOtherApps: true)
                startIPCServer()
                store.onEncryptedVaultSaved = { [weak cloudBackupManager] encryptedData in
                    cloudBackupManager?.scheduleAutoBackupIfNeeded(encryptedData: encryptedData)
                }
            }
        }
        .defaultSize(width: 580, height: 660)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新...") {
                    updateManager.checkForUpdatesManually(fromSettings: false)
                }
                .disabled(updateManager.isChecking || updateManager.isDownloading)
            }

            CommandGroup(replacing: .appSettings) {
                Button("设置...") {
                    NotificationCenter.default.post(name: .openSettingsSheet, object: nil)
                }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(store.vaultState != .unlocked)
            }

            CommandGroup(replacing: .newItem) {
                Button("添加账号...") {
                    NotificationCenter.default.post(name: .openAddAccountSheet, object: nil)
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(store.vaultState != .unlocked)

                Button("搜索...") {
                    NotificationCenter.default.post(name: .focusMainSearch, object: nil)
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(store.vaultState != .unlocked)

                Divider()

                Button("锁定保险库") {
                    store.lock()
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(store.vaultState != .unlocked)

                Divider()

                Button("导出 JSON...") {
                    NotificationCenter.default.post(name: .triggerExportJSON, object: nil)
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(store.vaultState != .unlocked || store.accounts.isEmpty)

                Button("导入 JSON...") {
                    NotificationCenter.default.post(name: .triggerImportJSON, object: nil)
                }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(store.vaultState != .unlocked)
            }
        }

        // 传入 .constant(true) 禁止拖拽出菜单栏时移除图标（仅允许在菜单栏内左右调整顺序）
        MenuBarExtra(isInserted: .constant(true)) {
            MenuBarContentView(store: store, biometricManager: biometricManager)
                .onAppear {
                    startIPCServer()
                }
                .onReceive(NotificationCenter.default.publisher(for: .reopenMainWindow)) { _ in
                    bringMainWindowToFront()
                }
        } label: {
            Image(nsImage: Self.menuBarIcon())
                .accessibilityLabel("Keypulse")
        }
        .menuBarExtraStyle(.window)
    }

    private func startIPCServer() {
        ipcCoordinator.startIfNeeded(store: store) {
            bringMainWindowToFront()
        }
        appDelegate.onWillTerminate = { [weak ipcCoordinator] in
            Task { @MainActor in
                ipcCoordinator?.stop()
            }
        }
    }

    private func bringMainWindowToFront() {
        NSApplication.shared.setActivationPolicy(.regular)
        if let existing = NSApplication.shared.windows.first(where: {
            !($0 is NSPanel) && $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized)
        }) {
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            NSApplication.shared.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
            DispatchQueue.main.async {
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
        }
    }

    private static func menuBarIcon() -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        let baseImage = NSImage(systemSymbolName: "lock.shield.fill", accessibilityDescription: "Keypulse")
        let configured = baseImage?.withSymbolConfiguration(config) ?? baseImage ?? NSImage()
        configured.isTemplate = true
        return configured
    }
}

extension Notification.Name {
    static let openAddAccountSheet = Notification.Name("Keypulse.openAddAccountSheet")
    static let triggerExportJSON = Notification.Name("Keypulse.triggerExportJSON")
    static let triggerImportJSON = Notification.Name("Keypulse.triggerImportJSON")
    static let reopenMainWindow = Notification.Name("Keypulse.reopenMainWindow")
    static let openSettingsSheet = Notification.Name("Keypulse.openSettingsSheet")
    static let focusMainSearch = Notification.Name("Keypulse.focusMainSearch")
}
