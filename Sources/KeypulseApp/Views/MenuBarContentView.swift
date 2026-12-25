import SwiftUI
import AppKit
import KeypulseCore

/// 顶部菜单栏快捷面板，随时一键复制验证码
struct MenuBarContentView: View {
    @ObservedObject var store: AccountStore
    @ObservedObject var biometricManager: BiometricAuthManager
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    @State private var searchText: String = ""
    @State private var copiedID: UUID?
    @State private var copiedDismissWorkItem: DispatchWorkItem?
    @State private var menuBarWindowBox = WeakWindowBox()
    @State private var isHoveringOpenMain = false
    @State private var isHoveringLock = false
    @State private var isHoveringQuit = false
    @State private var isUnlockingWithTouchID = false
    @State private var touchIDErrorMessage: String?

    private let maxVisibleRows = 5
    private let rowHeight: CGFloat = 48
    private let dividerHeight: CGFloat = 1
    private let listVerticalPadding: CGFloat = 6

    private var totpAccounts: [TOTPAccount] {
        store.accounts.filter { $0.hasTOTP }
    }

    private var filteredAccounts: [TOTPAccount] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return totpAccounts }
        return totpAccounts.filter {
            AccountSearchMatcher.matches($0, query: keyword)
        }
    }

    private var listHeight: CGFloat {
        let visibleCount = min(filteredAccounts.count, maxVisibleRows)
        guard visibleCount > 0 else { return 0 }
        let rowsTotal = CGFloat(visibleCount) * rowHeight
        let dividersTotal = CGFloat(max(visibleCount - 1, 0)) * dividerHeight
        return rowsTotal + dividersTotal + listVerticalPadding * 2
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "lock.shield.fill")
                    .foregroundColor(.accentColor)
                Text("Keypulse")
                    .font(.headline)
                    .foregroundColor(.primary)
                Spacer()

                HStack(spacing: 4) {
                    Button {
                        openMainWindow()
                    } label: {
                        Image(systemName: "macwindow")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(isHoveringOpenMain ? .primary : .primary.opacity(0.65))
                            .frame(width: 26, height: 26)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isHoveringOpenMain ? Color.primary.opacity(0.08) : Color.clear)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("打开主窗口")
                    .accessibilityLabel("打开主窗口")
                    .onHover { hovering in
                        withAnimation(.easeInOut(duration: 0.12)) {
                            isHoveringOpenMain = hovering
                        }
                    }

                    if store.vaultState == .unlocked {
                        Button {
                            store.lock()
                        } label: {
                            Image(systemName: "lock")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(isHoveringLock ? .primary : .primary.opacity(0.65))
                                .frame(width: 26, height: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isHoveringLock ? Color.primary.opacity(0.08) : Color.clear)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("锁定 Keypulse")
                        .accessibilityLabel("锁定 Keypulse")
                        .onHover { hovering in
                            withAnimation(.easeInOut(duration: 0.12)) {
                                isHoveringLock = hovering
                            }
                        }
                    }

                    Button {
                        NSApplication.shared.terminate(nil)
                    } label: {
                        Image(systemName: "power")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(isHoveringQuit ? .red : .primary.opacity(0.65))
                            .frame(width: 26, height: 26)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isHoveringQuit ? Color.red.opacity(0.12) : Color.clear)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("退出 Keypulse")
                    .accessibilityLabel("退出 Keypulse")
                    .onHover { hovering in
                        withAnimation(.easeInOut(duration: 0.12)) {
                            isHoveringQuit = hovering
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            if store.vaultState != .unlocked {
                Divider()
                VStack(spacing: 10) {
                    Image(systemName: store.vaultState == .needsSetup ? "lock.shield" : "lock.fill")
                        .font(.system(size: 24))
                        .foregroundColor(.accentColor)
                    Text(store.vaultState == .needsSetup ? "请先在主窗口设置主密码" : "Keypulse 已锁定")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.primary)

                    if store.vaultState == .locked && biometricManager.canUnlockWithTouchID {
                        VStack(spacing: 8) {
                            Button {
                                unlockWithTouchID()
                            } label: {
                                Label(
                                    isUnlockingWithTouchID ? "验证中..." : "使用 Touch ID 解锁",
                                    systemImage: "touchid"
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(isUnlockingWithTouchID)

                            Button("打开主窗口输入密码") {
                                openMainWindow()
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                    } else {
                        Button(store.vaultState == .needsSetup ? "去设置主密码" : "打开主窗口解锁") {
                            openMainWindow()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    if let touchIDErrorMessage {
                        Text(touchIDErrorMessage)
                            .font(.caption2)
                            .foregroundColor(.orange)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                if !totpAccounts.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                        TextField("快速搜索...", text: $searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .onExitCommand {
                                if !searchText.isEmpty {
                                    searchText = ""
                                }
                            }
                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("清空搜索（Esc）")
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                    )
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                }

                Divider()

                if filteredAccounts.isEmpty {
                    VStack(spacing: 6) {
                        Text(totpAccounts.isEmpty ? "暂无 2FA 账号" : "无匹配结果")
                            .font(.subheadline)
                            .foregroundColor(.primary.opacity(0.65))
                        if totpAccounts.isEmpty {
                            Button("去主窗口添加") {
                                openMainWindow()
                            }
                            .controlSize(.small)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(filteredAccounts.enumerated()), id: \.element.id) { index, account in
                                MenuBarAccountRow(
                                    account: account,
                                    isCopied: copiedID == account.id,
                                    rowHeight: rowHeight
                                ) { rawCode in
                                    let pb = NSPasteboard.general
                                    pb.clearContents()
                                    pb.setString(rawCode, forType: .string)
                                    copiedDismissWorkItem?.cancel()
                                    withAnimation(.easeInOut(duration: 0.15)) {
                                        copiedID = account.id
                                    }
                                    let item = DispatchWorkItem {
                                        if copiedID == account.id {
                                            withAnimation(.easeInOut(duration: 0.2)) {
                                                copiedID = nil
                                            }
                                        }
                                    }
                                    copiedDismissWorkItem = item
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: item)
                                }

                                if index < filteredAccounts.count - 1 {
                                    Divider()
                                        .frame(height: dividerHeight)
                                        .opacity(0.35)
                                        .padding(.leading, 48)
                                        .padding(.trailing, 10)
                                }
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, listVerticalPadding)
                    }
                    .frame(height: listHeight)
                }
            }
        }
        .frame(width: 340)
        .onAppear {
            searchText = ""
            touchIDErrorMessage = nil
            SharedTOTPTicker.shared.setVaultUnlocked(store.vaultState == .unlocked)
            SharedTOTPTicker.shared.setMenuBarVisible(true)
        }
        .onDisappear {
            searchText = ""
            touchIDErrorMessage = nil
            SharedTOTPTicker.shared.setMenuBarVisible(false)
        }
        .onChange(of: store.vaultState) { newState in
            SharedTOTPTicker.shared.setVaultUnlocked(newState == .unlocked)
        }
        .background(
            MenuBarWindowAccessor(
                onResolve: { window in
                    menuBarWindowBox.window = window
                },
                onVisibilityChange: { isVisible in
                    SharedTOTPTicker.shared.setMenuBarVisible(isVisible)
                }
            )
        )
    }

    private func unlockWithTouchID() {
        touchIDErrorMessage = nil
        isUnlockingWithTouchID = true
        Task {
            do {
                let savedPassword = try await biometricManager.retrieveMasterPasswordWithTouchID()
                try store.unlock(with: savedPassword)
            } catch {
                touchIDErrorMessage = error.localizedDescription
            }
            isUnlockingWithTouchID = false
        }
    }

    private func openMainWindow() {
        let popoverWindow = menuBarWindowBox.window
        let existingMainWindow = findExistingMainWindow(excluding: popoverWindow)

        // 先隐藏菜单栏小弹窗
        dismiss()
        if popoverWindow?.isVisible == true {
            popoverWindow?.close()
        }

        // 主窗口已存在（在前台、后台或最小化）：直接唤起并置前，不再创建新窗口
        if let mainWindow = existingMainWindow {
            if mainWindow.isMiniaturized {
                mainWindow.deminiaturize(nil)
            }
            if NSApplication.shared.activationPolicy() != .regular {
                NSApplication.shared.setActivationPolicy(.regular)
            }
            NSApplication.shared.activate(ignoringOtherApps: true)
            mainWindow.makeKeyAndOrderFront(nil)
            return
        }

        // 主窗口已关闭：恢复 Dock 图标并打开唯一主窗口
        NSApplication.shared.setActivationPolicy(.regular)
        openWindow(id: "main")
        DispatchQueue.main.async {
            NSApplication.shared.activate(ignoringOtherApps: true)
            if let mainWindow = findExistingMainWindow(excluding: popoverWindow) {
                mainWindow.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func findExistingMainWindow(excluding popoverWindow: NSWindow?) -> NSWindow? {
        NSApplication.shared.windows.first { window in
            window !== popoverWindow &&
            !(window is NSPanel) &&
            window.canBecomeMain &&
            (window.isVisible || window.isMiniaturized)
        }
    }
}

private final class WeakWindowBox {
    weak var window: NSWindow?
}

/// 捕获菜单栏弹窗所在的 NSWindow 引用，并监听弹窗真实显示/隐藏状态以按需启停 TOTP 定时器
private struct MenuBarWindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow?) -> Void
    let onVisibilityChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onResolve: onResolve, onVisibilityChange: onVisibilityChange)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            context.coordinator.attach(to: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onResolve = onResolve
        context.coordinator.onVisibilityChange = onVisibilityChange
        if let window = nsView.window {
            context.coordinator.attach(to: window)
        }
    }

    final class Coordinator {
        var onResolve: (NSWindow?) -> Void
        var onVisibilityChange: (Bool) -> Void
        private weak var observedWindow: NSWindow?
        private var observers: [NSObjectProtocol] = []

        init(onResolve: @escaping (NSWindow?) -> Void, onVisibilityChange: @escaping (Bool) -> Void) {
            self.onResolve = onResolve
            self.onVisibilityChange = onVisibilityChange
        }

        func attach(to window: NSWindow?) {
            onResolve(window)
            guard let window, observedWindow !== window else { return }
            detach()
            observedWindow = window

            let nc = NotificationCenter.default
            let reportState: () -> Void = { [weak self, weak window] in
                guard let self, let window else { return }
                let visible = window.isVisible && window.occlusionState.contains(.visible)
                self.onVisibilityChange(visible)
            }

            observers.append(
                nc.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                    self?.onVisibilityChange(false)
                }
            )
            observers.append(
                nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { _ in
                    reportState()
                }
            )
            observers.append(
                nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { _ in
                    reportState()
                }
            )
            observers.append(
                nc.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { _ in
                    reportState()
                }
            )

            reportState()
        }

        private func detach() {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
            observedWindow = nil
        }

        deinit {
            detach()
        }
    }
}

/// Apple 原生菜单栏风格行：透明融入系统毛玻璃，悬停呈现柔和圆角高亮，复用全局 SharedTOTPTicker
private struct MenuBarAccountRow: View {
    let account: TOTPAccount
    let isCopied: Bool
    let rowHeight: CGFloat
    let onCopy: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var ticker = SharedTOTPTicker.shared
    @State private var isHovered = false

    private var accentColor: Color {
        AccountBadgeStyle.tintColor(for: account)
    }

    private var avatarText: String {
        AccountBadgeStyle.avatarText(for: account)
    }

    var body: some View {
        let formattedCode = ticker.formattedCode(for: account)
        let period = max(account.period, 1)
        let remaining = ticker.remainingSeconds(for: account)
        let progress = Double(remaining) / Double(period)
        let isExpiringSoon = remaining <= 5

        Button {
            onCopy(ticker.rawCode(for: account))
        } label: {
            HStack(spacing: 10) {
                // Soft Tinted 柔和徽章（与主窗口视觉统一）
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(AccountBadgeStyle.backgroundColor(for: accentColor, colorScheme: colorScheme))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(AccountBadgeStyle.borderColor(for: accentColor, colorScheme: colorScheme), lineWidth: 1)
                        )
                        .frame(width: 28, height: 28)

                    Text(avatarText)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundColor(accentColor)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(account.displayTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if !account.displaySubtitle.isEmpty {
                        Text(account.displaySubtitle)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(.primary.opacity(0.68))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 2) {
                    Text(formattedCode)
                        .font(.system(size: 15, weight: .bold, design: .monospaced))
                        .kerning(0.6)
                        .foregroundColor(isExpiringSoon ? .red : .primary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    HStack(spacing: 5) {
                        if isCopied {
                            HStack(spacing: 2) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 9))
                                Text("已复制")
                                    .font(.system(size: 10, weight: .medium))
                            }
                            .foregroundColor(.green)
                            .transition(.opacity)
                        }

                        HStack(spacing: 4) {
                            ZStack {
                                Circle()
                                    .stroke(Color.primary.opacity(0.14), lineWidth: 1.8)
                                Circle()
                                    .trim(from: 0, to: progress)
                                    .stroke(
                                        isExpiringSoon ? Color.red : Color.accentColor,
                                        style: StrokeStyle(lineWidth: 1.8, lineCap: .round)
                                    )
                                    .rotationEffect(.degrees(-90))
                            }
                            .frame(width: 11, height: 11)

                            Text("\(remaining)s")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(isExpiringSoon ? .red : .primary.opacity(0.6))
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .frame(height: rowHeight)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.08) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}
