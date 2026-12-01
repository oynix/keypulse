import SwiftUI
import AppKit
import KeypulseCore

@main
struct KeypulseApp: App {
    @StateObject private var store = AccountStore()

    init() {
        // 确保无论是作为 .app 还是通过 swift run 启动，都作为常规桌面应用激活到前台
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup("Keypulse", id: "main") {
            ContentView(store: store)
                .frame(minWidth: 520, minHeight: 520)
                .onAppear {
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
