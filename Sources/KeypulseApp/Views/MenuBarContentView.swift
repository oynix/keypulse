import SwiftUI
import AppKit
import KeypulseCore

/// 顶部菜单栏快捷面板，随时一键复制验证码
struct MenuBarContentView: View {
    @ObservedObject var store: AccountStore
    @Environment(\.openWindow) private var openWindow

    @State private var searchText: String = ""
    @State private var copiedID: UUID?

    private var filteredAccounts: [TOTPAccount] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return store.accounts }
        return store.accounts.filter {
            $0.issuer.localizedCaseInsensitiveContains(keyword) ||
            $0.accountName.localizedCaseInsensitiveContains(keyword)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "lock.shield.fill")
                    .foregroundColor(.accentColor)
                Text("Keypulse")
                    .font(.headline)
                    .foregroundColor(.primary)
                Spacer()
                Button("打开主窗口") {
                    openMainWindow()
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            if !store.accounts.isEmpty {
                TextField("快速搜索...", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }

            Divider()

            if filteredAccounts.isEmpty {
                VStack(spacing: 6) {
                    Text(store.accounts.isEmpty ? "暂无账号" : "无匹配结果")
                        .font(.subheadline)
                        .foregroundColor(.primary.opacity(0.7))
                    if store.accounts.isEmpty {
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
                        LazyVStack(spacing: 6) {
                            ForEach(filteredAccounts) { account in
                                let code = (try? TOTPGenerator.generateCode(for: account, at: context.date)) ?? "------"
                                let remaining = TOTPGenerator.remainingSeconds(period: account.period, at: context.date)

                                MenuBarAccountRow(
                                    account: account,
                                    code: code,
                                    remaining: remaining,
                                    isCopied: copiedID == account.id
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
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 340)
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("退出") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundColor(.primary.opacity(0.7))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(width: 340)
    }

    private func openMainWindow() {
        NSApplication.shared.setActivationPolicy(.regular)
        openWindow(id: "main")
        DispatchQueue.main.async {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }
}

/// 状态栏面板内的单个账号行，提供高对比度文字与悬停高亮
private struct MenuBarAccountRow: View {
    let account: TOTPAccount
    let code: String
    let remaining: Int
    let isCopied: Bool
    let onCopy: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onCopy) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.displayTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if !account.displaySubtitle.isEmpty {
                        Text(account.displaySubtitle)
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundColor(.primary.opacity(0.78))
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
                            .foregroundColor(remaining <= 5 ? .red : .primary.opacity(0.65))
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isHovered
                            ? Color.accentColor.opacity(0.14)
                            : Color(nsColor: .controlBackgroundColor).opacity(0.75)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isHovered ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.08),
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}
