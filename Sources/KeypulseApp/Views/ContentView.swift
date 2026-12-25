import SwiftUI
import AppKit
import UniformTypeIdentifiers
import KeypulseCore

/// 主窗口界面
struct ContentView: View {
    private enum ItemCategoryFilter: String, CaseIterable, Identifiable {
        case login = "账号"
        case secureNote = "安全笔记"
        var id: String { rawValue }
    }

    @ObservedObject var store: AccountStore
    @ObservedObject var biometricManager: BiometricAuthManager
    @ObservedObject var updateManager: UpdateManager
    @ObservedObject var browserHostManager: BrowserHostManager
    @ObservedObject var cloudBackupManager: CloudBackupManager
    @ObservedObject var launchAtLoginManager: LaunchAtLoginManager

    @Environment(\.colorScheme) private var colorScheme

    @State private var searchText: String = ""
    @State private var selectedCategory: ItemCategoryFilter = .login
    @State private var showingAddSheet: Bool = false
    @State private var showingSettingsSheet: Bool = false
    @State private var editingAccount: TOTPAccount?
    @State private var deletingAccount: TOTPAccount?
    @State private var copiedAccountID: UUID?
    @State private var copiedPasswordAccountID: UUID?
    @State private var toastMessage: String?
    @State private var isErrorToast: Bool = false
    @State private var toastDismissWorkItem: DispatchWorkItem?
    @State private var copiedDismissWorkItem: DispatchWorkItem?
    @State private var copiedPasswordDismissWorkItem: DispatchWorkItem?
    @FocusState private var isSearchFocused: Bool

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var loginCount: Int {
        store.accounts.reduce(0) { $0 + ($1.isSecureNote ? 0 : 1) }
    }

    private var secureNoteCount: Int {
        store.accounts.count - loginCount
    }

    private var categoryAccounts: [TOTPAccount] {
        switch selectedCategory {
        case .login:
            return store.accounts.filter { !$0.isSecureNote }
        case .secureNote:
            return store.accounts.filter { $0.isSecureNote }
        }
    }

    private var filteredAccounts: [TOTPAccount] {
        guard isSearching else {
            return categoryAccounts
        }
        return categoryAccounts.filter {
            AccountSearchMatcher.matches($0, query: searchText)
        }
    }

    var body: some View {
        Group {
            if store.vaultState != .unlocked {
                VaultLockView(store: store, biometricManager: biometricManager)
            } else {
                unlockedContentView
            }
        }
        .navigationTitle("")
        .toolbar {
            if store.vaultState == .unlocked {
                ToolbarItem(placement: .principal) {
                    Picker("分类标签", selection: $selectedCategory) {
                        Text("账号 (\(loginCount))").tag(ItemCategoryFilter.login)
                        Text("安全笔记 (\(secureNoteCount))").tag(ItemCategoryFilter.secureNote)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .monospacedDigit()
                    .fixedSize()
                }

                ToolbarItem(placement: .automatic) {
                    Spacer()
                }

                ToolbarItem(placement: .primaryAction) {
                    HStack(spacing: 4) {
                        ToolbarIconButton(
                            systemName: "lock",
                            accessibilityLabel: "锁定",
                            helpText: "锁定 Keypulse（⌘L）"
                        ) {
                            lockVault()
                        }

                        ToolbarIconButton(
                            systemName: "gearshape",
                            accessibilityLabel: "设置",
                            helpText: updateManager.availableRelease.map { "设置（发现新版本 \($0.version)）" }
                                ?? "设置（⌘,）",
                            showBadge: updateManager.hasAvailableUpdate
                        ) {
                            showingSettingsSheet = true
                        }

                        ToolbarIconButton(
                            systemName: "plus",
                            accessibilityLabel: selectedCategory == .secureNote ? "添加安全笔记" : "添加账号",
                            helpText: selectedCategory == .secureNote ? "添加新的安全笔记（⌘N）" : "添加新的账号（⌘N）"
                        ) {
                            showingAddSheet = true
                        }
                    }
                    .padding(.trailing, 2)
                }
            }
        }
        .sheet(isPresented: $showingAddSheet) {
            AccountEditorView(
                mode: .add,
                defaultItemType: selectedCategory == .secureNote ? .secureNote : .login
            ) { newAccount in
                do {
                    try store.add(newAccount)
                    showToast("已添加 \(newAccount.displayTitle)")
                } catch {
                    showToast("添加失败：\(error.localizedDescription)", isError: true)
                }
            }
        }
        .sheet(item: $editingAccount) { account in
            AccountEditorView(mode: .edit(account)) { updatedAccount in
                do {
                    try store.update(updatedAccount)
                    showToast("已保存 \(updatedAccount.displayTitle) 的修改")
                } catch {
                    showToast("保存失败：\(error.localizedDescription)", isError: true)
                }
            }
        }
        .confirmationDialog(
            "确定要删除「\(deletingAccount?.displayTitle ?? "")」吗？",
            isPresented: Binding(
                get: { deletingAccount != nil },
                set: { if !$0 { deletingAccount = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let account = deletingAccount {
                    store.delete(account)
                    showToast("已删除 \(account.displayTitle)")
                }
                deletingAccount = nil
            }
            Button("取消", role: .cancel) {
                deletingAccount = nil
            }
        } message: {
            Text("删除后将无法恢复该账号数据，建议先在设置中导出 JSON 备份。")
        }
        .sheet(isPresented: $showingSettingsSheet) {
            SettingsView(
                store: store,
                biometricManager: biometricManager,
                updateManager: updateManager,
                browserHostManager: browserHostManager,
                cloudBackupManager: cloudBackupManager,
                launchAtLoginManager: launchAtLoginManager,
                onImportJSON: { importJSON() },
                onExportJSON: { exportJSON() }
            )
        }
        .sheet(isPresented: $updateManager.showUpdateSheet) {
            if let release = updateManager.availableRelease {
                UpdateSheetView(updateManager: updateManager, release: release)
            }
        }
        .onChange(of: updateManager.showUpdateSheet) { isShowing in
            if isShowing && showingSettingsSheet {
                showingSettingsSheet = false
            }
        }
        .onChange(of: store.vaultState) { newState in
            SharedTOTPTicker.shared.setVaultUnlocked(newState == .unlocked)
            if newState != .unlocked {
                showingAddSheet = false
                showingSettingsSheet = false
                editingAccount = nil
                deletingAccount = nil
            }
        }
        .onAppear {
            SharedTOTPTicker.shared.setVaultUnlocked(store.vaultState == .unlocked)
            SharedTOTPTicker.shared.setMainWindowVisible(true)
            updateManager.onToast = { message, isError in
                showToast(message, isError: isError)
            }
            updateManager.checkOnLaunchIfNeeded()
        }
        .onDisappear {
            SharedTOTPTicker.shared.setMainWindowVisible(false)
        }
        .background(
            MainWindowVisibilityObserver { isVisible in
                SharedTOTPTicker.shared.setMainWindowVisible(isVisible)
            }
        )
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsSheet)) { _ in
            guard store.vaultState == .unlocked else { return }
            showingSettingsSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .openAddAccountSheet)) { _ in
            guard store.vaultState == .unlocked else { return }
            showingAddSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .triggerExportJSON)) { _ in
            guard store.vaultState == .unlocked, !store.accounts.isEmpty else { return }
            exportJSON()
        }
        .onReceive(NotificationCenter.default.publisher(for: .triggerImportJSON)) { _ in
            guard store.vaultState == .unlocked else { return }
            importJSON()
        }
        .onReceive(NotificationCenter.default.publisher(for: .focusMainSearch)) { _ in
            guard store.vaultState == .unlocked else { return }
            isSearchFocused = true
        }
    }

    private func lockVault() {
        showingAddSheet = false
        showingSettingsSheet = false
        editingAccount = nil
        deletingAccount = nil
        store.lock()
    }

    private var canvasBackgroundColor: Color {
        colorScheme == .dark
            ? Color(nsColor: .windowBackgroundColor)
            : Color(red: 0.962, green: 0.966, blue: 0.974)
    }

    private var unlockedContentView: some View {
        VStack(spacing: 0) {
            // 顶部紧凑搜索栏（分类切换已融入窗口标题栏）
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
                TextField(
                    selectedCategory == .secureNote ? "搜索安全笔记标题（⌘F）..." : "搜索服务或账号（⌘F）...",
                    text: $searchText
                )
                .textFieldStyle(.plain)
                .focused($isSearchFocused)
                .onExitCommand {
                    if !searchText.isEmpty {
                        searchText = ""
                    }
                    isSearchFocused = false
                }

                if isSearching {
                    Text("\(filteredAccounts.count) 项")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                        .padding(.trailing, 2)
                }

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("清空搜索（Esc）")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                colorScheme == .dark
                    ? Color.white.opacity(0.06)
                    : Color.white
            )
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        isSearchFocused
                            ? Color.accentColor.opacity(0.65)
                            : (colorScheme == .dark ? Color.white.opacity(0.12) : Color.primary.opacity(0.09)),
                        lineWidth: 1
                    )
            )
            .shadow(color: colorScheme == .dark ? .clear : Color.black.opacity(0.03), radius: 2, y: 1)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 6)

            // 主体内容
            ZStack(alignment: .bottom) {
                if categoryAccounts.isEmpty {
                    emptyStateView
                } else if filteredAccounts.isEmpty {
                    noSearchResultView
                } else {
                    let canReorder = !isSearching && categoryAccounts.count > 1
                    List {
                        ForEach(filteredAccounts) { account in
                            AccountRowView(
                                account: account,
                                canReorder: canReorder,
                                isCopied: copiedAccountID == account.id,
                                isPasswordCopied: copiedPasswordAccountID == account.id,
                                onCopy: { code in
                                    copyToClipboard(code)
                                    markCopied(account.id)
                                    showToast("已复制 \(account.displayTitle) 的验证码")
                                },
                                onCopyPassword: { pwd in
                                    copyToClipboard(pwd)
                                    if account.hasTOTP {
                                        markPasswordCopied(account.id)
                                    } else {
                                        markCopied(account.id)
                                    }
                                    showToast("已复制 \(account.displayTitle) 的密码")
                                },
                                onCopyNote: { content in
                                    copyToClipboard(content)
                                    markCopied(account.id)
                                    showToast("已复制 \(account.displayTitle) 的保密内容")
                                },
                                onEdit: {
                                    editingAccount = account
                                },
                                onCopyURI: {
                                    let uri = OTPAuthURIParser.makeURI(for: account)
                                    copyToClipboard(uri)
                                    showToast("已复制 otpauth:// 链接")
                                },
                                onDelete: {
                                    deletingAccount = account
                                }
                            )
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                        }
                        .onMove(perform: canReorder ? handleNativeMove : nil)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .padding(.vertical, 8)
                }

                // 底部 Toast 提示
                if let toastMessage {
                    HStack(spacing: 8) {
                        Image(systemName: isErrorToast ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundColor(isErrorToast ? .orange : .green)
                        Text(toastMessage)
                            .font(.system(size: 12, weight: .medium))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.14), radius: 8, y: 4)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .background(canvasBackgroundColor)
    }

    // MARK: - 空状态视图

    private var emptyStateView: some View {
        VStack(spacing: 16) {
            Image(systemName: selectedCategory == .secureNote ? "lock.doc.fill" : "lock.shield.fill")
                .font(.system(size: 52))
                .foregroundStyle(selectedCategory == .secureNote ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.tint))

            VStack(spacing: 6) {
                Text(selectedCategory == .secureNote ? "还没有安全笔记" : "还没有账号")
                    .font(.title3.weight(.semibold))
                Text(
                    selectedCategory == .secureNote
                        ? "使用 AES-256-GCM 加密保存恢复码（Recovery Codes）、密钥片段等保密纯文本"
                        : "添加登录账密、Base32 密钥或粘贴 otpauth:// 链接，也可在设置中导入 JSON 备份"
                )
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }

            HStack(spacing: 12) {
                Button {
                    showingAddSheet = true
                } label: {
                    Label(
                        selectedCategory == .secureNote ? "添加第一条安全笔记" : "添加第一个账号",
                        systemImage: "plus"
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    importJSON()
                } label: {
                    Label("导入 JSON", systemImage: "square.and.arrow.down")
                }
                .controlSize(.large)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var noSearchResultView: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 36))
                .foregroundColor(.secondary)
            Text("未找到匹配「\(searchText)」的\(selectedCategory == .secureNote ? "安全笔记" : "账号")")
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 剪贴板与 JSON 导出/导入

    private func copyToClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func markCopied(_ id: UUID) {
        copiedDismissWorkItem?.cancel()
        withAnimation {
            copiedAccountID = id
        }
        let item = DispatchWorkItem {
            if copiedAccountID == id {
                withAnimation {
                    copiedAccountID = nil
                }
            }
        }
        copiedDismissWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: item)
    }

    private func markPasswordCopied(_ id: UUID) {
        copiedPasswordDismissWorkItem?.cancel()
        withAnimation {
            copiedPasswordAccountID = id
        }
        let item = DispatchWorkItem {
            if copiedPasswordAccountID == id {
                withAnimation {
                    copiedPasswordAccountID = nil
                }
            }
        }
        copiedPasswordDismissWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: item)
    }

    private func showToast(_ message: String, isError: Bool = false) {
        toastDismissWorkItem?.cancel()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            toastMessage = message
            isErrorToast = isError
        }
        let item = DispatchWorkItem {
            withAnimation {
                toastMessage = nil
            }
        }
        toastDismissWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: item)
    }

    private func exportJSON() {
        let panel = NSSavePanel()
        panel.title = "导出 TOTP 账号为 JSON"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        panel.nameFieldStringValue = "keypulse-\(formatter.string(from: Date())).json"

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        do {
            try store.exportJSON(to: url)
            showToast("已成功导出 \(store.accounts.count) 个账号到 \(url.lastPathComponent)")
        } catch {
            showToast("导出失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func importJSON() {
        let panel = NSOpenPanel()
        panel.title = "选择要导入的 JSON 文件"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        do {
            let result = try store.importJSON(from: url)
            if result.skippedCount > 0 {
                showToast("已导入 \(result.importedCount) 个账号，跳过 \(result.skippedCount) 个重复或无效项")
            } else {
                showToast("已成功导入 \(result.importedCount) 个账号")
            }
        } catch {
            showToast("导入失败：\(error.localizedDescription)", isError: true)
        }
    }

    // MARK: - 原生 List 拖拽排序

    private func handleNativeMove(from source: IndexSet, to destination: Int) {
        let items = categoryAccounts
        guard let sourceIndex = source.first, items.indices.contains(sourceIndex) else {
            return
        }
        let targetIndex = destination > sourceIndex ? destination - 1 : destination
        guard items.indices.contains(targetIndex), sourceIndex != targetIndex else {
            return
        }
        store.move(accountID: items[sourceIndex].id, toTargetID: items[targetIndex].id)
    }
}

/// 顶部工具栏独立图标按钮（固定间距与柔和悬停热区，避免系统工具栏挤压成团）
private struct ToolbarIconButton: View {
    let systemName: String
    let accessibilityLabel: String
    let helpText: String
    var showBadge: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: systemName)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(isHovered ? .primary : .primary.opacity(0.75))
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isHovered ? Color.primary.opacity(0.08) : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                if showBadge {
                    Circle()
                        .fill(Color.blue)
                        .frame(width: 7, height: 7)
                        .offset(x: -4, y: 4)
                }
            }
            .accessibilityLabel(accessibilityLabel)
        }
        .buttonStyle(.plain)
        .help(helpText)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}

/// 监听主窗口真实可见状态（关闭、最小化、被其他窗口完全遮挡时暂停 TOTP 定时刷新）
private struct MainWindowVisibilityObserver: NSViewRepresentable {
    let onVisibilityChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onVisibilityChange: onVisibilityChange)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            context.coordinator.attach(to: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onVisibilityChange = onVisibilityChange
        if let window = nsView.window {
            context.coordinator.attach(to: window)
        }
    }

    final class Coordinator {
        var onVisibilityChange: (Bool) -> Void
        private weak var observedWindow: NSWindow?
        private var observers: [NSObjectProtocol] = []

        init(onVisibilityChange: @escaping (Bool) -> Void) {
            self.onVisibilityChange = onVisibilityChange
        }

        func attach(to window: NSWindow?) {
            guard let window, observedWindow !== window else { return }
            detach()
            observedWindow = window

            let nc = NotificationCenter.default
            let reportCurrentState: () -> Void = { [weak self, weak window] in
                guard let self, let window else { return }
                let visible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
                self.onVisibilityChange(visible)
            }

            observers.append(
                nc.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                    self?.onVisibilityChange(false)
                }
            )
            observers.append(
                nc.addObserver(forName: NSWindow.didMiniaturizeNotification, object: window, queue: .main) { [weak self] _ in
                    self?.onVisibilityChange(false)
                }
            )
            observers.append(
                nc.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main) { _ in
                    reportCurrentState()
                }
            )
            observers.append(
                nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { _ in
                    reportCurrentState()
                }
            )

            reportCurrentState()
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
