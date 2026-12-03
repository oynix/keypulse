import SwiftUI
import AppKit
import KeypulseCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowCloseObserver: NSObjectProtocol?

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

@main
struct KeypulseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = AccountStore()
    @StateObject private var updateManager = UpdateManager()
    @Environment(\.openWindow) private var openWindow

    init() {
        // 启动时展示主窗口与 Dock 图标
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        Window("Keypulse", id: "main") {
            ContentView(store: store, updateManager: updateManager)
                .frame(minWidth: 520, minHeight: 520)
                .onAppear {
                    NSApplication.shared.setActivationPolicy(.regular)
                    NSApplication.shared.activate(ignoringOtherApps: true)
                }
        }
        .defaultSize(width: 580, height: 660)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新...") {
                    updateManager.checkForUpdatesManually()
                }
                .disabled(updateManager.isChecking || updateManager.isDownloading)
            }

            CommandGroup(replacing: .newItem) {
                Button("添加账号...") {
                    NotificationCenter.default.post(name: .openAddAccountSheet, object: nil)
                }
                .keyboardShortcut("n", modifiers: .command)

                Divider()

                Button("导出 JSON...") {
                    NotificationCenter.default.post(name: .triggerExportJSON, object: nil)
                }
                .keyboardShortcut("e", modifiers: .command)

                Button("导入 JSON...") {
                    NotificationCenter.default.post(name: .triggerImportJSON, object: nil)
                }
                .keyboardShortcut("i", modifiers: .command)
            }
        }

        // 传入 .constant(true) 禁止拖拽出菜单栏时移除图标（仅允许在菜单栏内左右调整顺序）
        MenuBarExtra(isInserted: .constant(true)) {
            MenuBarContentView(store: store)
                .onReceive(NotificationCenter.default.publisher(for: .reopenMainWindow)) { _ in
                    openWindow(id: "main")
                    NSApplication.shared.activate(ignoringOtherApps: true)
                }
        } label: {
            Image(nsImage: Self.menuBarIcon())
                .accessibilityLabel("Keypulse")
        }
        .menuBarExtraStyle(.window)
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
}
