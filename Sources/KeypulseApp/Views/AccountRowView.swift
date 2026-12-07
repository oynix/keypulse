import SwiftUI
import AppKit
import Combine
import KeypulseCore

/// 全局共享的 1 秒时钟源与周期级验证码缓存：
/// 1. 使用 .default RunLoop mode，在高速滚动（eventTracking）期间暂停触发，避免滚动期主线程被每秒重绘打断
/// 2. 在全局内存字典中按 (账号, 周期序号) 缓存格式化验证码，LazyVStack 反复滚入滚出时 O(1) 查表、零重复算码
@MainActor
final class SharedTOTPTicker: ObservableObject {
    static let shared = SharedTOTPTicker()

    private struct CacheKey: Hashable {
        let id: UUID
        let secret: String
        let algorithm: TOTPAlgorithm
        let digits: Int
        let period: Int
        let counter: Int
    }

    @Published private(set) var currentEpochSecond: Int = Int(Date().timeIntervalSince1970)
    private var cancellable: AnyCancellable?
    private var codeCache: [CacheKey: String] = [:]
    private var lastPrunedEpoch: Int = 0

    private init() {
        cancellable = Timer.publish(every: 1.0, on: .main, in: .default)
            .autoconnect()
            .sink { [weak self] date in
                guard let self else { return }
                let epoch = Int(date.timeIntervalSince1970)
                self.currentEpochSecond = epoch
                // 每 60 秒清理一次过期周期缓存，保持字典极小
                if epoch - self.lastPrunedEpoch >= 60 {
                    self.codeCache.removeAll(keepingCapacity: true)
                    self.lastPrunedEpoch = epoch
                }
            }
    }

    func formattedCode(for account: TOTPAccount) -> String {
        let period = max(account.period, 1)
        let counter = currentEpochSecond / period
        let key = CacheKey(
            id: account.id,
            secret: account.secret,
            algorithm: account.algorithm,
            digits: account.digits,
            period: period,
            counter: counter
        )
        if let cached = codeCache[key] {
            return cached
        }
        let date = Date(timeIntervalSince1970: TimeInterval(currentEpochSecond))
        let raw = (try? TOTPGenerator.generateCode(for: account, at: date)) ?? "------"
        let formatted = TOTPGenerator.formatCode(raw)
        codeCache[key] = formatted
        return formatted
    }
}

/// 轻量按需弹窗菜单辅助类（避免 LazyVStack 滚动时每行预创建 AppKit NSPopUpButton / NSMenu）
private final class MenuActionTarget: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }
    @objc func invoke() {
        handler()
    }
}

private enum OnDemandRowMenu {
    private static var retainedTargets: [MenuActionTarget] = []

    @MainActor
    static func present(
        account: TOTPAccount,
        currentCode: @escaping () -> String,
        onCopy: @escaping (String) -> Void,
        onCopyPassword: @escaping (String) -> Void,
        onCopyNote: @escaping (String) -> Void,
        onEdit: @escaping () -> Void,
        onCopyURI: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        retainedTargets.removeAll()
        let menu = NSMenu()

        func addItem(title: String, systemImage: String, action: @escaping () -> Void) {
            let target = MenuActionTarget(action)
            retainedTargets.append(target)
            let item = NSMenuItem(title: title, action: #selector(MenuActionTarget.invoke), keyEquivalent: "")
            item.target = target
            item.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)
            menu.addItem(item)
        }

        if account.isSecureNote {
            addItem(title: "复制内容", systemImage: "doc.on.doc") { onCopyNote(account.notes) }
        }
        if account.hasTOTP {
            addItem(title: "复制验证码", systemImage: "doc.on.doc") { onCopy(currentCode()) }
        }
        if account.hasPassword {
            addItem(title: "复制密码", systemImage: "key") { onCopyPassword(account.password) }
        }
        addItem(title: account.isSecureNote ? "查看 / 修改笔记" : "修改账号", systemImage: "pencil", action: onEdit)
        if account.hasTOTP {
            addItem(title: "复制 otpauth:// 链接", systemImage: "link", action: onCopyURI)
        }

        menu.addItem(.separator())
        addItem(title: account.isSecureNote ? "删除笔记" : "删除账号", systemImage: "trash", action: onDelete)

        if let event = NSApp.currentEvent, let contentView = event.window?.contentView {
            NSMenu.popUpContextMenu(menu, with: event, for: contentView)
        } else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }
}

/// 轻量滚动状态追踪器：滚动期间屏蔽 onHover 引发的 @State 重绘，停止滚动后自动恢复悬停反馈
@MainActor
final class ScrollActivityTracker {
    static let shared = ScrollActivityTracker()

    private(set) var isScrolling: Bool = false
    private var endScrollWorkItem: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []
    private var wheelMonitor: Any?

    private init() {
        let nc = NotificationCenter.default
        observers.append(
            nc.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in
                    ScrollActivityTracker.shared.markScrolling()
                }
            }
        )
        observers.append(
            nc.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in
                    ScrollActivityTracker.shared.scheduleScrollEnd(delay: 0.08)
                }
            }
        )
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            Task { @MainActor in
                ScrollActivityTracker.shared.markScrolling()
                ScrollActivityTracker.shared.scheduleScrollEnd(delay: 0.14)
            }
            return event
        }
    }

    private func markScrolling() {
        endScrollWorkItem?.cancel()
        isScrolling = true
    }

    private func scheduleScrollEnd(delay: TimeInterval) {
        endScrollWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.isScrolling = false
        }
        endScrollWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
}

/// 单个保险库条目展示卡片（登录账号 / 2FA / 安全笔记）
struct AccountRowView: View {
    let account: TOTPAccount
    let isCopied: Bool
    let onCopy: (String) -> Void
    let onCopyPassword: (String) -> Void
    let onCopyNote: (String) -> Void
    let onEdit: () -> Void
    let onCopyURI: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false
    @State private var isInfoHovered = false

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

    private var hasCustomParams: Bool {
        account.algorithm != .sha1 || account.digits != 6 || account.period != 30
    }

    private func currentCode() -> String {
        (try? TOTPGenerator.generateCode(for: account, at: Date())) ?? "------"
    }

    var body: some View {
        HStack(spacing: 12) {
            // 极简视觉拖拽提示图标（无额外手势与追踪区，零开销；按住卡片空白/头像区域均可直接触发原生 List 拖拽）
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary.opacity(isHovered ? 0.65 : 0.28))
                .frame(width: 14)

            // 左侧图标（安全笔记显示文档锁图标，登录账号显示首字母徽章）
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill((account.isSecureNote ? Color.orange : accentColor).gradient)
                    .frame(width: 42, height: 42)

                if account.isSecureNote {
                    Image(systemName: "lock.doc.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(.white)
                } else {
                    Text(avatarText)
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                }
            }

            // 中间账号信息（点击服务名或账户名直接打开修改/详情弹窗）
            Button {
                onEdit()
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(account.displayTitle)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(isInfoHovered ? .accentColor : .primary)
                            .lineLimit(1)

                        if !account.isSecureNote && hasCustomParams {
                            Text("\(account.algorithm.rawValue)·\(account.digits)位·\(account.period)s")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color.secondary.opacity(0.12))
                                .clipShape(Capsule())
                        }
                    }

                    if !account.displaySubtitle.isEmpty {
                        Text(account.displaySubtitle)
                            .font(.system(size: 12))
                            .foregroundColor(isInfoHovered ? .accentColor.opacity(0.85) : .secondary)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点击查看或修改账号详情")
            .onHover { hovering in
                if ScrollActivityTracker.shared.isScrolling {
                    if !hovering && isInfoHovered { isInfoHovered = false }
                    return
                }
                isInfoHovered = hovering
            }

            Spacer(minLength: 8)

            // 右侧独立刷新的验证码与倒计时（点击右侧区域复制；避免整行 onTapGesture 拦截 List 原生拖拽）
            HStack(spacing: 12) {
                Button {
                    if account.isSecureNote {
                        onCopyNote(account.notes)
                    } else if account.hasTOTP {
                        onCopy(currentCode())
                    } else if account.hasPassword {
                        onCopyPassword(account.password)
                    }
                } label: {
                    Group {
                        if account.isSecureNote {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("安全笔记")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(.orange)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.orange.opacity(0.12))
                                    .clipShape(Capsule())

                                HStack(spacing: 4) {
                                    if isCopied {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 10))
                                            .foregroundColor(.green)
                                        Text("已复制内容")
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundColor(.green)
                                            .lineLimit(1)
                                            .fixedSize()
                                    } else if isHovered && !isInfoHovered {
                                        Image(systemName: "doc.on.doc")
                                            .font(.system(size: 10))
                                            .foregroundColor(.secondary)
                                        Text("点击复制内容")
                                            .font(.system(size: 10))
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                            .fixedSize()
                                    }
                                }
                                .frame(height: 16)
                            }
                        } else if account.hasTOTP {
                            LiveTOTPCodeView(
                                account: account,
                                isCopied: isCopied,
                                isHovered: isHovered && !isInfoHovered
                            )
                        } else if account.hasPassword {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("••••••••")
                                    .font(.system(size: 18, weight: .semibold, design: .monospaced))
                                    .foregroundColor(.secondary)
                                HStack(spacing: 4) {
                                    if isCopied {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 10))
                                            .foregroundColor(.green)
                                        Text("已复制密码")
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundColor(.green)
                                            .lineLimit(1)
                                            .fixedSize()
                                    } else if isHovered && !isInfoHovered {
                                        Image(systemName: "key.fill")
                                            .font(.system(size: 10))
                                            .foregroundColor(.secondary)
                                        Text("点击复制密码")
                                            .font(.system(size: 10))
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                            .fixedSize()
                                    }
                                }
                                .frame(height: 16)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                // 轻量操作菜单按钮（点击时按需构建原生 NSMenu，避免滚动时每行创建 NSPopUpButton）
                Button {
                    OnDemandRowMenu.present(
                        account: account,
                        currentCode: currentCode,
                        onCopy: onCopy,
                        onCopyPassword: onCopyPassword,
                        onCopyNote: onCopyNote,
                        onEdit: onEdit,
                        onCopyURI: onCopyURI,
                        onDelete: onDelete
                    )
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 16))
                        .foregroundColor(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(width: 24)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(height: 70)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isHovered ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08),
                    lineWidth: 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { hovering in
            if ScrollActivityTracker.shared.isScrolling {
                if !hovering && isHovered { isHovered = false }
                return
            }
            isHovered = hovering
        }
        .contextMenu {
            if account.isSecureNote {
                Button("复制内容") { onCopyNote(account.notes) }
            }
            if account.hasTOTP {
                Button("复制验证码") { onCopy(currentCode()) }
            }
            if account.hasPassword {
                Button("复制密码") { onCopyPassword(account.password) }
            }
            Button(account.isSecureNote ? "查看 / 修改笔记" : "修改账号") { onEdit() }
            if account.hasTOTP {
                Button("复制 otpauth:// 链接") { onCopyURI() }
            }
            Divider()
            Button(account.isSecureNote ? "删除笔记" : "删除账号", role: .destructive) { onDelete() }
        }
    }
}

/// 共享 1 秒时钟 + 全局周期级缓存的验证码与倒计时圆环子视图
private struct LiveTOTPCodeView: View {
    let account: TOTPAccount
    let isCopied: Bool
    let isHovered: Bool

    @ObservedObject private var ticker = SharedTOTPTicker.shared

    private var period: Int {
        max(account.period, 1)
    }

    private var remainingSeconds: Int {
        let elapsed = ticker.currentEpochSecond % period
        return period - elapsed
    }

    private var progress: Double {
        Double(remainingSeconds) / Double(period)
    }

    var body: some View {
        let rem = remainingSeconds
        let prog = progress
        let isExpiringSoon = rem <= 5
        let formattedCode = ticker.formattedCode(for: account)

        HStack(spacing: 12) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(formattedCode)
                    .font(.system(size: 24, weight: .bold, design: .monospaced))
                    .foregroundColor(isExpiringSoon ? .red : .primary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                HStack(spacing: 4) {
                    if isCopied {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.green)
                        Text("已复制")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.green)
                            .lineLimit(1)
                            .fixedSize()
                    } else if isHovered {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                        Text("点击复制")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .frame(height: 16)
            }

            // 圆形倒计时进度环
            ZStack {
                Circle()
                    .stroke(Color.secondary.opacity(0.18), lineWidth: 3)

                Circle()
                    .trim(from: 0, to: prog)
                    .stroke(
                        isExpiringSoon ? Color.red : Color.accentColor,
                        style: StrokeStyle(lineWidth: 3, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))

                Text("\(rem)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(isExpiringSoon ? .red : .secondary)
            }
            .frame(width: 32, height: 32)
        }
    }
}
