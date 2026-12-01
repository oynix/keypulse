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
                  closingWindow.canBecomeMain else {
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

    init() {
        // 启动时展示主窗口与 Dock 图标
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup("Keypulse", id: "main") {
            ContentView(store: store)
                .frame(minWidth: 520, minHeight: 520)
                .onAppear {
                    NSApplication.shared.setActivationPolicy(.regular)
                    NSApplication.shared.activate(ignoringOtherApps: true)
                }
        }
        .defaultSize(width: 580, height: 660)
        .commands {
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

        MenuBarExtra("Keypulse", systemImage: "lock.shield.fill") {
            MenuBarContentView(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}

extension Notification.Name {
    static let openAddAccountSheet = Notification.Name("Keypulse.openAddAccountSheet")
    static let triggerExportJSON = Notification.Name("Keypulse.triggerExportJSON")
    static let triggerImportJSON = Notification.Name("Keypulse.triggerImportJSON")
}
