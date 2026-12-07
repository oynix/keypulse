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

    @State private var searchText: String = ""
    @State private var selectedCategory: ItemCategoryFilter = .login
    @State private var showingAddSheet: Bool = false
    @State private var showingSettingsSheet: Bool = false
    @State private var editingAccount: TOTPAccount?
    @State private var deletingAccount: TOTPAccount?
    @State private var copiedAccountID: UUID?
    @State private var draggingAccountID: UUID?
    @State private var draggingOriginIndex: Int?
    @State private var draggingTargetIndex: Int?
    @State private var dragTranslationY: CGFloat = 0
    @State private var isSettlingDrag: Bool = false
    @State private var toastMessage: String?
    @State private var isErrorToast: Bool = false

    private let rowHeight: CGFloat = 70
    private let rowSpacing: CGFloat = 10

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
        .toolbar {
            if store.vaultState == .unlocked {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        lockVault()
                    } label: {
                        Label("锁定", systemImage: "lock")
                    }
                    .help("锁定 Keypulse（⌘L）")

                    Button {
                        showingSettingsSheet = true
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "gearshape")
                            if updateManager.hasAvailableUpdate {
                                Circle()
                                    .fill(Color.blue)
                                    .frame(width: 7, height: 7)
                                    .offset(x: 2, y: -2)
                            }
                        }
                        .accessibilityLabel("设置")
                    }
                    .help(
                        updateManager.availableRelease.map { "设置（发现新版本 \($0.version)）" }
                            ?? "设置（⌘,）"
                    )

                    Button {
                        showingAddSheet = true
                    } label: {
                        Label("添加账号", systemImage: "plus")
                    }
                    .help("添加新的账号（⌘N）")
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
            if newState != .unlocked {
                showingAddSheet = false
                showingSettingsSheet = false
                editingAccount = nil
                deletingAccount = nil
            }
        }
        .onAppear {
            updateManager.onToast = { message, isError in
                showToast(message, isError: isError)
            }
            updateManager.checkOnLaunchIfNeeded()
        }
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
    }

    private func lockVault() {
        showingAddSheet = false
        showingSettingsSheet = false
        editingAccount = nil
        deletingAccount = nil
        store.lock()
    }

    private var unlockedContentView: some View {
        VStack(spacing: 0) {
            // 顶部搜索、分类筛选与统计栏
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.secondary)
                        TextField(
                            selectedCategory == .secureNote ? "搜索安全笔记标题..." : "搜索服务或账号...",
                            text: $searchText
                        )
                            .textFieldStyle(.plain)
                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                    )

                    Text("\(filteredAccounts.count) \(selectedCategory == .secureNote ? "条笔记" : "个账号")")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }

                Picker("分类标签", selection: $selectedCategory) {
                    ForEach(ItemCategoryFilter.allCases) { category in
                        Text(category.rawValue).tag(category)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            // 主体内容
            ZStack(alignment: .bottom) {
                if categoryAccounts.isEmpty {
                    emptyStateView
                } else if filteredAccounts.isEmpty {
                    noSearchResultView
                } else {
                    ScrollView {
                        LazyVStack(spacing: rowSpacing) {
                            ForEach(Array(filteredAccounts.enumerated()), id: \.element.id) { index, account in
                                let isDragging = draggingAccountID == account.id
                                let rowOffset = offsetForRow(at: index, isDragging: isDragging)

                                AccountRowView(
                                    account: account,
                                    isCopied: copiedAccountID == account.id,
                                    canReorder: !isSearching && categoryAccounts.count > 1,
                                    isDragging: isDragging,
                                    onCopy: { code in
                                        copyToClipboard(code)
                                        markCopied(account.id)
                                        showToast("已复制 \(account.displayTitle) 的验证码")
                                    },
                                    onCopyPassword: { pwd in
                                        copyToClipboard(pwd)
                                        markCopied(account.id)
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
                                    },
                                    onDragChanged: { value in
                                        handleDragChanged(for: account.id, value: value)
                                    },
                                    onDragEnded: {
                                        handleDragEnded()
                                    }
                                )
                                .frame(height: rowHeight)
                                .offset(y: rowOffset)
                                .zIndex(isDragging ? 100 : 0)
                            }
                        }
                        .padding(16)
                        .coordinateSpace(name: "accountList")
                    }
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
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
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
            }

            HStack(spacing: 12) {
                Button {
                    showingAddSheet = true
                } label: {
                    Label("添加第一个账号", systemImage: "plus")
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
            Text("未找到匹配「\(searchText)」的账号")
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
        withAnimation {
            copiedAccountID = id
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if copiedAccountID == id {
                withAnimation {
                    copiedAccountID = nil
                }
            }
        }
    }

    private func showToast(_ message: String, isError: Bool = false) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            toastMessage = message
            isErrorToast = isError
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
            if toastMessage == message {
                withAnimation {
                    toastMessage = nil
                }
            }
        }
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

    // MARK: - 丝滑拖拽排序逻辑（零跳动）

    private var stepHeight: CGFloat {
        rowHeight + rowSpacing
    }

    private func offsetForRow(at index: Int, isDragging: Bool) -> CGFloat {
        if isDragging {
            return dragTranslationY
        }
        guard let origin = draggingOriginIndex,
              let target = draggingTargetIndex else {
            return 0
        }
        // 向下拖拽时，origin 与 target 之间的卡片向上平滑让位
        if target > origin && index > origin && index <= target {
            return -stepHeight
        }
        // 向上拖拽时，target 与 origin 之间的卡片向下平滑让位
        if target < origin && index >= target && index < origin {
            return stepHeight
        }
        return 0
    }

    private func handleDragChanged(for accountID: UUID, value: DragGesture.Value) {
        guard !isSearching, !isSettlingDrag else { return }
        let items = categoryAccounts

        if draggingAccountID != accountID {
            guard let originIndex = items.firstIndex(where: { $0.id == accountID }) else {
                return
            }
            draggingAccountID = accountID
            draggingOriginIndex = originIndex
            draggingTargetIndex = originIndex
        }

        // 被拖拽卡片直接跟手，无动画延迟、无布局突变，彻底杜绝上下跳动
        dragTranslationY = value.translation.height

        guard let origin = draggingOriginIndex, !items.isEmpty else { return }
        let deltaSlots = Int((dragTranslationY / stepHeight).rounded())
        let clampedTarget = max(0, min(items.count - 1, origin + deltaSlots))

        if clampedTarget != draggingTargetIndex {
            withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.86)) {
                draggingTargetIndex = clampedTarget
            }
        }
    }

    private func handleDragEnded() {
        let items = categoryAccounts
        guard let origin = draggingOriginIndex,
              let target = draggingTargetIndex,
              items.indices.contains(origin),
              items.indices.contains(target) else {
            resetDragStateWithoutAnimation()
            return
        }

        let movedID = items[origin].id
        let targetID = items[target].id
        isSettlingDrag = true
        let finalOffset = CGFloat(target - origin) * stepHeight

        // 先让被拖拽卡片平滑吸合到目标空位
        withAnimation(.interactiveSpring(response: 0.18, dampingFraction: 0.9)) {
            dragTranslationY = finalOffset
        }

        // 吸合完成后在无动画事务中按条目 ID 提交顺序并归零偏移，实现零闪烁落位
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.19) {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                if origin != target {
                    store.move(accountID: movedID, toTargetID: targetID)
                }
                resetDragStateWithoutAnimation()
            }
        }
    }

    private func resetDragStateWithoutAnimation() {
        draggingAccountID = nil
        draggingOriginIndex = nil
        draggingTargetIndex = nil
        dragTranslationY = 0
        isSettlingDrag = false
    }
}
