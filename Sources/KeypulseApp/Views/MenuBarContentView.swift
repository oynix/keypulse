import SwiftUI
import AppKit
import KeypulseCore

/// 顶部菜单栏快捷面板，随时一键复制验证码
struct MenuBarContentView: View {
    @ObservedObject var store: AccountStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    @State private var searchText: String = ""
    @State private var copiedID: UUID?
    @State private var menuBarWindowBox = WeakWindowBox()
    @State private var isHoveringOpenMain = false
    @State private var isHoveringQuit = false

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

                HStack(spacing: 6) {
                    Button {
                        openMainWindow()
                    } label: {
                        Text("打开主窗口")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(isHoveringOpenMain ? .primary : .primary.opacity(0.8))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isHoveringOpenMain ? Color.primary.opacity(0.08) : Color.clear)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        withAnimation(.easeInOut(duration: 0.12)) {
                            isHoveringOpenMain = hovering
                        }
                    }

                    Rectangle()
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 1, height: 12)

                    Button {
                        NSApplication.shared.terminate(nil)
                    } label: {
                        Image(systemName: "power")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(isHoveringQuit ? .red : .primary.opacity(0.6))
                            .frame(width: 24, height: 24)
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
                    Button(store.vaultState == .needsSetup ? "去设置主密码" : "打开主窗口解锁") {
                        openMainWindow()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                if !totpAccounts.isEmpty {
                    TextField("快速搜索...", text: $searchText)
                        .textFieldStyle(.roundedBorder)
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
                    TimelineView(.periodic(from: .now, by: 0.5)) { context in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(filteredAccounts.enumerated()), id: \.element.id) { index, account in
                                    let code = (try? TOTPGenerator.generateCode(for: account, at: context.date)) ?? "------"
                                    let remaining = TOTPGenerator.remainingSeconds(period: account.period, at: context.date)

                                    MenuBarAccountRow(
                                        account: account,
                                        code: code,
                                        remaining: remaining,
                                        isCopied: copiedID == account.id,
                                        rowHeight: rowHeight
                                    ) {
                                        let pb = NSPasteboard.general
                                        pb.clearContents()
                                        pb.setString(code, forType: .string)
                                        withAnimation(.easeInOut(duration: 0.15)) {
                                            copiedID = account.id
                                        }
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                            if copiedID == account.id {
                                                withAnimation(.easeInOut(duration: 0.2)) {
                                                    copiedID = nil
                                                }
                                            }
                                        }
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
        }
        .frame(width: 340)
        .background(
            MenuBarWindowAccessor { window in
                menuBarWindowBox.window = window
            }
        )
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

/// 捕获菜单栏弹窗所在的 NSWindow 引用，用于点击后可靠隐藏小弹窗
private struct MenuBarWindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            onResolve(view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            onResolve(nsView.window)
        }
    }
}

/// Apple 原生菜单栏风格行：透明融入系统毛玻璃，悬停呈现柔和圆角高亮
private struct MenuBarAccountRow: View {
    let account: TOTPAccount
    let code: String
    let remaining: Int
    let isCopied: Bool
    let rowHeight: CGFloat
    let onCopy: () -> Void

    @State private var isHovered = false

    private var accentColor: Color {
        let palette: [Color] = [
            .blue, .indigo, .purple, .teal, .mint, .orange, .pink, .cyan
        ]
        let seed = abs(account.displayTitle.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) })
        return palette[seed % palette.count]
    }

    private var avatarText: String {
        let trimmed = account.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(1)).uppercased()
    }

    var body: some View {
        Button(action: onCopy) {
            HStack(spacing: 10) {
                // 小巧彩色首字母徽章（与主窗口风格统一）
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(accentColor.gradient)
                        .frame(width: 28, height: 28)

                    Text(avatarText)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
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
                    Text(TOTPGenerator.formatCode(code))
                        .font(.system(size: 15, weight: .bold, design: .monospaced))
                        .foregroundColor(remaining <= 5 ? .red : .primary)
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
                        Text("\(remaining)s")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(remaining <= 5 ? .red : .primary.opacity(0.6))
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
