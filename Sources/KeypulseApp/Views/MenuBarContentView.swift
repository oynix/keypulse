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
                        .foregroundColor(.secondary)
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
                        LazyVStack(spacing: 4) {
                            ForEach(filteredAccounts) { account in
                                let code = (try? TOTPGenerator.generateCode(for: account, at: context.date)) ?? "------"
                                let remaining = TOTPGenerator.remainingSeconds(period: account.period, at: context.date)

                                Button {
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
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(account.displayTitle)
                                                .font(.system(size: 13, weight: .medium))
                                                .lineLimit(1)
                                            if !account.displaySubtitle.isEmpty {
                                                Text(account.displaySubtitle)
                                                    .font(.system(size: 11))
                                                    .foregroundColor(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                        VStack(alignment: .trailing, spacing: 2) {
                                            Text(TOTPGenerator.formatCode(code))
                                                .font(.system(size: 15, weight: .bold, design: .monospaced))
                                                .foregroundColor(remaining <= 5 ? .red : .primary)
                                                .lineLimit(1)
                                                .fixedSize(horizontal: true, vertical: false)
                                            HStack(spacing: 5) {
                                                if copiedID == account.id {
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
                                                    .foregroundColor(remaining <= 5 ? .red : .secondary)
                                            }
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 320)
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
                .foregroundColor(.secondary)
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
