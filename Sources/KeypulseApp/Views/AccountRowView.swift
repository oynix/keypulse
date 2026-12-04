import SwiftUI
import AppKit
import Combine
import KeypulseCore

/// 全局共享的 1 秒时钟源：所有可见卡片共用一个定时器，避免每个卡片独立开启高频 TimelineView 导致大列表卡顿
@MainActor
final class SharedTOTPTicker: ObservableObject {
    static let shared = SharedTOTPTicker()

    @Published private(set) var currentEpochSecond: Int = Int(Date().timeIntervalSince1970)
    private var cancellable: AnyCancellable?

    private init() {
        cancellable = Timer.publish(every: 1.0, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] date in
                self?.currentEpochSecond = Int(date.timeIntervalSince1970)
            }
    }
}

/// 单个 TOTP 账号展示卡片
struct AccountRowView: View {
    let account: TOTPAccount
    let isCopied: Bool
    let canReorder: Bool
    let isDragging: Bool
    let onCopy: (String) -> Void
    let onCopyPassword: (String) -> Void
    let onCopyNote: (String) -> Void
    let onEdit: () -> Void
    let onCopyURI: () -> Void
    let onDelete: () -> Void
    let onDragChanged: (DragGesture.Value) -> Void
    let onDragEnded: () -> Void

    @State private var isHovered = false
    @State private var isHandleHovered = false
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
            // 仅左侧三条短线手柄可拖拽排序
            if canReorder {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(
                        isDragging || isHandleHovered
                            ? .accentColor
                            : .secondary.opacity(isHovered ? 0.8 : 0.4)
                    )
                    .frame(width: 24, height: 42)
                    .contentShape(Rectangle())
                    .help("按住此处上下拖动排序")
                    .onHover { hovering in
                        isHandleHovered = hovering
                        if hovering {
                            NSCursor.openHand.set()
                        } else if !isDragging {
                            NSCursor.arrow.set()
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .named("accountList"))
                            .onChanged { value in
                                NSCursor.closedHand.set()
                                onDragChanged(value)
                            }
                            .onEnded { _ in
                                if isHandleHovered {
                                    NSCursor.openHand.set()
                                } else {
                                    NSCursor.arrow.set()
                                }
                                onDragEnded()
                            }
                    )
            }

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
                guard !isDragging else { return }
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
                isInfoHovered = hovering
            }

            Spacer(minLength: 8)

            // 右侧独立刷新的验证码与倒计时（安全笔记仅显示保密标识不露出正文；纯密码账号显示快捷复制密码）
            HStack(spacing: 12) {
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
                            } else if isHovered && !isDragging && !isInfoHovered {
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
                        isHovered: isHovered && !isDragging && !isInfoHovered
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
                            } else if isHovered && !isDragging && !isInfoHovered {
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

                // 操作菜单按钮
                Menu {
                    if account.isSecureNote {
                        Button {
                            onCopyNote(account.notes)
                        } label: {
                            Label("复制内容", systemImage: "doc.on.doc")
                        }
                    }

                    if account.hasTOTP {
                        Button {
                            onCopy(currentCode())
                        } label: {
                            Label("复制验证码", systemImage: "doc.on.doc")
                        }
                    }

                    if account.hasPassword {
                        Button {
                            onCopyPassword(account.password)
                        } label: {
                            Label("复制密码", systemImage: "key")
                        }
                    }

                    Button {
                        onEdit()
                    } label: {
                        Label(account.isSecureNote ? "查看 / 修改笔记" : "修改账号", systemImage: "pencil")
                    }

                    if account.hasTOTP {
                        Button {
                            onCopyURI()
                        } label: {
                            Label("复制 otpauth:// 链接", systemImage: "link")
                        }
                    }

                    Divider()

                    Button(role: .destructive) {
                        onDelete()
                    } label: {
                        Label(account.isSecureNote ? "删除笔记" : "删除账号", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 16))
                        .foregroundColor(.secondary)
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 24)
            }
        }
        .padding(.leading, canReorder ? 8 : 14)
        .padding(.trailing, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isDragging ? Color.accentColor : (isHovered ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08)),
                    lineWidth: isDragging ? 1.5 : 1
                )
        )
        .shadow(
            color: isDragging ? Color.black.opacity(0.18) : Color.clear,
            radius: isDragging ? 10 : 0,
            y: isDragging ? 4 : 0
        )
        .scaleEffect(isDragging ? 1.015 : 1.0)
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture {
            guard !isDragging else { return }
            if account.isSecureNote {
                onCopyNote(account.notes)
            } else if account.hasTOTP {
                onCopy(currentCode())
            } else if account.hasPassword {
                onCopyPassword(account.password)
            }
        }
        .onHover { hovering in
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

/// 共享 1 秒时钟 + 周期级缓存的验证码与倒计时圆环子视图
private struct LiveTOTPCodeView: View {
    let account: TOTPAccount
    let isCopied: Bool
    let isHovered: Bool

    @ObservedObject private var ticker = SharedTOTPTicker.shared
    @State private var cachedCounter: Int = -1
    @State private var cachedFormattedCode: String = "------"

    private var period: Int {
        max(account.period, 1)
    }

    private var currentCounter: Int {
        ticker.currentEpochSecond / period
    }

    private var remainingSeconds: Int {
        let elapsed = ticker.currentEpochSecond % period
        return period - elapsed
    }

    private var progress: Double {
        Double(remainingSeconds) / Double(period)
    }

    private var displayedCode: String {
        if cachedCounter == currentCounter {
            return cachedFormattedCode
        }
        let date = Date(timeIntervalSince1970: TimeInterval(ticker.currentEpochSecond))
        let code = (try? TOTPGenerator.generateCode(for: account, at: date)) ?? "------"
        return TOTPGenerator.formatCode(code)
    }

    private func refreshCacheIfNeeded() {
        let counter = currentCounter
        guard cachedCounter != counter else { return }
        let date = Date(timeIntervalSince1970: TimeInterval(ticker.currentEpochSecond))
        let code = (try? TOTPGenerator.generateCode(for: account, at: date)) ?? "------"
        cachedFormattedCode = TOTPGenerator.formatCode(code)
        cachedCounter = counter
    }

    var body: some View {
        let rem = remainingSeconds
        let prog = progress
        let isExpiringSoon = rem <= 5

        HStack(spacing: 12) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(displayedCode)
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
        .onAppear {
            refreshCacheIfNeeded()
        }
        .onChange(of: currentCounter) { _ in
            refreshCacheIfNeeded()
        }
        .onChange(of: account.secret) { _ in
            cachedCounter = -1
            refreshCacheIfNeeded()
        }
    }
}
