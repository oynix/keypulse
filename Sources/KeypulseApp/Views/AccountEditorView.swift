import SwiftUI
import AppKit
import KeypulseCore

/// 添加 / 修改 TOTP 账号表单弹窗
struct AccountEditorView: View {
    enum Mode {
        case add
        case edit(TOTPAccount)

        var title: String {
            switch self {
            case .add: return "添加条目"
            case .edit(let account):
                return account.isSecureNote ? "查看 / 修改安全笔记" : "修改账号"
            }
        }

        var submitLabel: String {
            switch self {
            case .add: return "添加"
            case .edit: return "保存修改"
            }
        }
    }

    let mode: Mode
    let onSave: (TOTPAccount) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    private enum FocusField: Hashable {
        case issuer
        case noteTitle
    }

    @State private var itemType: VaultItemType = .login
    @State private var otpauthInput: String = ""
    @State private var issuer: String = ""
    @State private var accountName: String = ""
    @State private var password: String = ""
    @State private var showPassword: Bool = false
    @State private var copiedPassword: Bool = false
    @State private var secret: String = ""
    @State private var noteTitle: String = ""
    @State private var notes: String = ""
    @State private var showNotes: Bool = true
    @State private var copiedNotes: Bool = false
    @State private var domainsText: String = ""
    @State private var showSecret: Bool = false
    @State private var algorithm: TOTPAlgorithm = .sha1
    @State private var digits: Int = 6
    @State private var period: Int = 30
    @State private var showAdvanced: Bool = false
    @State private var showOTPAuthImport: Bool = false
    @State private var showPasswordGeneratorOptions: Bool = false
    @State private var validationMessage: String?
    @FocusState private var focusedField: FocusField?

    @AppStorage("Keypulse.pwdGen.length") private var pwdLength: Int = 16
    @AppStorage("Keypulse.pwdGen.includeLowercase") private var pwdIncludeLowercase: Bool = true
    @AppStorage("Keypulse.pwdGen.includeUppercase") private var pwdIncludeUppercase: Bool = true
    @AppStorage("Keypulse.pwdGen.includeDigits") private var pwdIncludeDigits: Bool = true
    @AppStorage("Keypulse.pwdGen.includeSymbols") private var pwdIncludeSymbols: Bool = false

    init(mode: Mode, defaultItemType: VaultItemType = .login, onSave: @escaping (TOTPAccount) -> Void) {
        self.mode = mode
        self.onSave = onSave
        _itemType = State(initialValue: defaultItemType)

        if case .edit(let account) = mode {
            _itemType = State(initialValue: account.itemType)
            _issuer = State(initialValue: account.isSecureNote ? "" : account.issuer)
            _noteTitle = State(initialValue: account.isSecureNote ? account.issuer : "")
            _accountName = State(initialValue: account.accountName)
            _password = State(initialValue: account.password)
            _secret = State(initialValue: account.secret)
            _notes = State(initialValue: account.notes)
            // 编辑已有安全笔记时默认隐藏正文防止肩窥
            _showNotes = State(initialValue: !account.isSecureNote)
            _domainsText = State(initialValue: account.domains.joined(separator: ", "))
            _algorithm = State(initialValue: account.algorithm)
            _digits = State(initialValue: account.digits)
            _period = State(initialValue: account.period)
            _showAdvanced = State(initialValue: account.algorithm != .sha1 || account.digits != 6 || account.period != 30)
        }
    }

    private var secretValidationError: String? {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return nil
        }
        do {
            _ = try Base32.decode(trimmed)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private var canSubmit: Bool {
        if itemType == .secureNote {
            let hasTitle = !noteTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let hasNotes = !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return hasTitle && hasNotes
        }
        let hasName = !issuer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                      !accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let trimmedSecret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSecret = !trimmedSecret.isEmpty
        let hasPassword = !password.isEmpty
        let secretValid = !hasSecret || Base32.isValid(trimmedSecret)
        return hasName && (hasSecret || hasPassword) && secretValid && (6...8).contains(digits) && period > 0
    }

    var body: some View {
        VStack(spacing: 0) {
            // 标题栏
            HStack {
                Text(mode.title)
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if case .add = mode {
                        Picker("条目类型", selection: $itemType) {
                            ForEach(VaultItemType.allCases) { type in
                                Text(type.displayName).tag(type)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }

                    if itemType == .secureNote {
                        secureNoteFormSection
                    } else {
                        // 分组 1：基本信息
                        formGroupCard(title: "基本信息", systemImage: "person.text.rectangle") {
                            VStack(alignment: .leading, spacing: 12) {
                                fieldRow(title: "服务名称（Issuer）") {
                                    TextField("例如：GitHub、Google、AWS", text: $issuer)
                                        .textFieldStyle(.roundedBorder)
                                        .focused($focusedField, equals: .issuer)
                                }

                                fieldRow(title: "账户名 / 邮箱") {
                                    TextField("例如：alice@example.com", text: $accountName)
                                        .textFieldStyle(.roundedBorder)
                                }

                                fieldRow(title: "登录密码（可选）") {
                                    HStack(spacing: 6) {
                                        Group {
                                            if showPassword {
                                                TextField("输入或生成登录密码", text: $password)
                                            } else {
                                                SecureField("输入或生成登录密码", text: $password)
                                            }
                                        }
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 13, design: .monospaced))

                                        if !password.isEmpty {
                                            Button {
                                                let pb = NSPasteboard.general
                                                pb.clearContents()
                                                pb.setString(password, forType: .string)
                                                copiedPassword = true
                                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                                    copiedPassword = false
                                                }
                                            } label: {
                                                Image(systemName: copiedPassword ? "checkmark.circle.fill" : "doc.on.doc")
                                                    .foregroundColor(copiedPassword ? .green : .secondary)
                                            }
                                            .buttonStyle(.borderless)
                                            .help(copiedPassword ? "已复制密码" : "复制密码")
                                        }

                                        Button {
                                            showPassword.toggle()
                                        } label: {
                                            Image(systemName: showPassword ? "eye.slash" : "eye")
                                                .foregroundColor(.secondary)
                                        }
                                        .buttonStyle(.borderless)
                                        .help(showPassword ? "隐藏密码" : "显示密码")

                                        Button {
                                            generateAndApplyPassword()
                                        } label: {
                                            Image(systemName: "wand.and.stars")
                                                .foregroundColor(.accentColor)
                                        }
                                        .buttonStyle(.borderless)
                                        .help("按当前规则随机生成 \(pwdLength) 位密码")

                                        Button {
                                            showPasswordGeneratorOptions.toggle()
                                        } label: {
                                            Image(systemName: "slider.horizontal.3")
                                                .foregroundColor(.secondary)
                                        }
                                        .buttonStyle(.borderless)
                                        .help("自定义密码生成规则（字符集与长度）")
                                        .popover(isPresented: $showPasswordGeneratorOptions, arrowEdge: .bottom) {
                                            passwordGeneratorOptionsPopover
                                        }
                                    }
                                }
                            }
                        }

                        // 分组 2：两步验证（2FA）
                        formGroupCard(title: "两步验证（2FA）", systemImage: "lock.shield") {
                            VStack(alignment: .leading, spacing: 12) {
                                fieldRow(title: "2FA 密钥（Base32 Secret，可选）") {
                                    HStack(spacing: 6) {
                                        Group {
                                            if showSecret {
                                                TextField("例如：JBSWY3DPEHPK3PXP", text: $secret)
                                            } else {
                                                SecureField("输入 Base32 密钥", text: $secret)
                                            }
                                        }
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 13, design: .monospaced))

                                        Button {
                                            showSecret.toggle()
                                        } label: {
                                            Image(systemName: showSecret ? "eye.slash" : "eye")
                                                .foregroundColor(.secondary)
                                        }
                                        .buttonStyle(.borderless)
                                        .help(showSecret ? "隐藏密钥" : "显示密钥")
                                    }

                                    if let err = secretValidationError {
                                        Text(err)
                                            .font(.caption)
                                            .foregroundColor(.red)
                                    }
                                }

                                // 高级参数
                                DisclosureGroup("高级参数（算法 / 位数 / 周期）", isExpanded: $showAdvanced) {
                                    VStack(alignment: .leading, spacing: 12) {
                                        HStack {
                                            Text("哈希算法")
                                                .frame(width: 80, alignment: .leading)
                                            Picker("", selection: $algorithm) {
                                                ForEach(TOTPAlgorithm.allCases) { algo in
                                                    Text(algo.displayName).tag(algo)
                                                }
                                            }
                                            .labelsHidden()
                                            .pickerStyle(.segmented)
                                        }

                                        HStack {
                                            Text("验证码位数")
                                                .frame(width: 80, alignment: .leading)
                                            Picker("", selection: $digits) {
                                                Text("6 位").tag(6)
                                                Text("7 位").tag(7)
                                                Text("8 位").tag(8)
                                            }
                                            .labelsHidden()
                                            .pickerStyle(.segmented)
                                        }

                                        HStack {
                                            Text("刷新周期")
                                                .frame(width: 80, alignment: .leading)
                                            Stepper(value: $period, in: 10...120, step: 5) {
                                                Text("\(period) 秒")
                                                    .font(.system(.body, design: .monospaced))
                                            }
                                        }
                                    }
                                    .padding(.top, 8)
                                }
                                .font(.subheadline)

                                // 按需展开 otpauth:// 链接导入（添加模式）
                                if case .add = mode {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Button {
                                            withAnimation(.easeInOut(duration: 0.15)) {
                                                showOTPAuthImport.toggle()
                                            }
                                        } label: {
                                            Label(
                                                showOTPAuthImport ? "收起 otpauth:// 导入" : "通过 otpauth:// 链接导入",
                                                systemImage: "link.badge.plus"
                                            )
                                            .font(.caption)
                                        }
                                        .buttonStyle(.link)

                                        if showOTPAuthImport {
                                            VStack(alignment: .leading, spacing: 6) {
                                                HStack {
                                                    Text("粘贴 otpauth:// 链接自动填充字段")
                                                        .font(.caption)
                                                        .foregroundColor(.secondary)
                                                    Spacer()
                                                    Button("从剪贴板解析") {
                                                        if let clipboard = NSPasteboard.general.string(forType: .string) {
                                                            otpauthInput = clipboard
                                                            parseOTPAuthURI()
                                                        }
                                                    }
                                                    .font(.caption)
                                                    .buttonStyle(.link)
                                                }

                                                HStack(spacing: 8) {
                                                    TextField("otpauth://totp/GitHub:user@example.com?secret=...", text: $otpauthInput)
                                                        .textFieldStyle(.roundedBorder)
                                                        .font(.system(size: 12, design: .monospaced))

                                                    Button("解析") {
                                                        parseOTPAuthURI()
                                                    }
                                                    .disabled(otpauthInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                                }
                                            }
                                            .padding(10)
                                            .background(Color.accentColor.opacity(0.06))
                                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        }
                                    }
                                }

                                // 实时验证码预览
                                if Base32.isValid(secret) {
                                    TimelineView(.periodic(from: .now, by: 0.5)) { context in
                                        let previewCode = (try? TOTPGenerator.generateCode(
                                            secretBase32: secret,
                                            algorithm: algorithm,
                                            digits: digits,
                                            period: period,
                                            at: context.date
                                        )) ?? "------"
                                        let remaining = TOTPGenerator.remainingSeconds(period: period, at: context.date)

                                        HStack {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text("实时验证码预览")
                                                    .font(.caption)
                                                    .foregroundColor(.secondary)
                                                Text("剩余 \(remaining) 秒刷新")
                                                    .font(.caption2)
                                                    .foregroundColor(.secondary)
                                            }
                                            Spacer()
                                            Text(TOTPGenerator.formatCode(previewCode))
                                                .font(.system(size: 22, weight: .bold, design: .monospaced))
                                                .kerning(1.2)
                                                .foregroundColor(.accentColor)
                                        }
                                        .padding(10)
                                        .background(Color.accentColor.opacity(colorScheme == .dark ? 0.12 : 0.06))
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    }
                                }
                            }
                        }

                        // 分组 3：浏览器自动填充
                        formGroupCard(title: "浏览器自动填充", systemImage: "globe") {
                            fieldRow(title: "关联域名（可选）") {
                                VStack(alignment: .leading, spacing: 4) {
                                    TextField("例如：github.com, sso.company.com", text: $domainsText)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12.5))
                                    Text("用于浏览器插件自动匹配，多个域名用逗号或空格分隔")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    } // end else (.login)

                    if let validationMessage {
                        Text(validationMessage)
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }
                .padding(20)
            }

            Divider()

            // 底部按钮
            HStack {
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(mode.submitLabel) {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSubmit)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 460, height: 560)
        .onAppear {
            if case .add = mode {
                focusFirstFieldForCurrentType()
            }
        }
        .onChange(of: itemType) { _ in
            if case .add = mode {
                focusFirstFieldForCurrentType()
            }
        }
    }

    private func focusFirstFieldForCurrentType() {
        DispatchQueue.main.async {
            focusedField = itemType == .secureNote ? .noteTitle : .issuer
        }
    }

    private var secureNoteFormSection: some View {
        formGroupCard(title: "安全笔记", systemImage: "lock.doc") {
            VStack(alignment: .leading, spacing: 14) {
                fieldRow(title: "标题") {
                    TextField("例如：GitHub Recovery Codes、SSH 密钥备忘", text: $noteTitle)
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedField, equals: .noteTitle)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("保密纯文本内容（AES-256-GCM 加密存储）")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.primary.opacity(0.85))
                        Spacer()

                        if !notes.isEmpty {
                            Button(copiedNotes ? "已复制" : "复制内容") {
                                let pb = NSPasteboard.general
                                pb.clearContents()
                                pb.setString(notes, forType: .string)
                                copiedNotes = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                    copiedNotes = false
                                }
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }

                        Button {
                            showNotes.toggle()
                        } label: {
                            Label(showNotes ? "隐藏" : "显示", systemImage: showNotes ? "eye.slash" : "eye")
                                .font(.caption)
                        }
                        .buttonStyle(.link)
                    }

                    if showNotes {
                        TextEditor(text: $notes)
                            .font(.system(size: 12.5, design: .monospaced))
                            .frame(minHeight: 240)
                            .padding(6)
                            .background(Color(nsColor: .textBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                            )
                    } else {
                        VStack(spacing: 10) {
                            Image(systemName: "lock.doc.fill")
                                .font(.system(size: 28))
                                .foregroundColor(.secondary)
                            Text("保密内容已隐藏")
                                .font(.subheadline.weight(.medium))
                            Text("点击右上角「显示」查看或编辑，或直接点击「复制内容」")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Button("显示保密内容") {
                                showNotes = true
                            }
                            .controlSize(.small)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 240)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func formGroupCard<Content: View>(
        title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(.primary)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            colorScheme == .dark
                ? Color.white.opacity(0.05)
                : Color.white
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.10) : Color.primary.opacity(0.08),
                    lineWidth: 1
                )
        )
        .shadow(color: colorScheme == .dark ? .clear : .black.opacity(0.035), radius: 3, y: 1)
    }

    @ViewBuilder
    private func fieldRow<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.primary.opacity(0.85))
            content()
        }
    }

    private func parseOTPAuthURI() {
        do {
            let parsed = try OTPAuthURIParser.parse(otpauthInput)
            issuer = parsed.issuer
            accountName = parsed.accountName
            secret = parsed.secret
            algorithm = parsed.algorithm
            digits = parsed.digits
            period = parsed.period
            if parsed.algorithm != .sha1 || parsed.digits != 6 || parsed.period != 30 {
                showAdvanced = true
            }
            validationMessage = nil
        } catch {
            validationMessage = error.localizedDescription
        }
    }

    private func submit() {
        let baseID: UUID
        let createdAt: Date
        switch mode {
        case .add:
            baseID = UUID()
            createdAt = Date()
        case .edit(let existing):
            baseID = existing.id
            createdAt = existing.createdAt
        }

        let account = TOTPAccount(
            id: baseID,
            itemType: itemType,
            issuer: itemType == .secureNote ? noteTitle : issuer,
            accountName: itemType == .secureNote ? "" : accountName,
            password: itemType == .secureNote ? "" : password,
            secret: itemType == .secureNote ? "" : secret,
            notes: itemType == .secureNote ? notes : "",
            algorithm: algorithm,
            digits: digits,
            period: period,
            domains: itemType == .secureNote ? [] : TOTPAccount.parseDomains(from: domainsText),
            createdAt: createdAt,
            updatedAt: Date()
        )
        onSave(account)
        dismiss()
    }

    private var enabledCharacterCategoryCount: Int {
        [pwdIncludeLowercase, pwdIncludeUppercase, pwdIncludeDigits, pwdIncludeSymbols].filter { $0 }.count
    }

    private var passwordGeneratorOptionsPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("密码生成规则")
                .font(.subheadline.weight(.semibold))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("密码长度")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Text("\(pwdLength) 位")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                }

                HStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: { Double(pwdLength) },
                            set: { pwdLength = Int($0.rounded()) }
                        ),
                        in: 8...64,
                        step: 1
                    )
                    Stepper("", value: $pwdLength, in: 8...64)
                        .labelsHidden()
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("允许包含的字符")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Toggle("小写字母（a-z）", isOn: $pwdIncludeLowercase)
                    .toggleStyle(.checkbox)
                    .disabled(pwdIncludeLowercase && enabledCharacterCategoryCount <= 1)

                Toggle("大写字母（A-Z）", isOn: $pwdIncludeUppercase)
                    .toggleStyle(.checkbox)
                    .disabled(pwdIncludeUppercase && enabledCharacterCategoryCount <= 1)

                Toggle("数字（0-9）", isOn: $pwdIncludeDigits)
                    .toggleStyle(.checkbox)
                    .disabled(pwdIncludeDigits && enabledCharacterCategoryCount <= 1)

                Toggle("特殊符号（!@#$%^&*_-+=）", isOn: $pwdIncludeSymbols)
                    .toggleStyle(.checkbox)
                    .disabled(pwdIncludeSymbols && enabledCharacterCategoryCount <= 1)
            }
            .font(.system(size: 12))

            Button {
                generateAndApplyPassword()
                showPasswordGeneratorOptions = false
            } label: {
                Text("立即生成密码")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 250)
    }

    private func generateAndApplyPassword() {
        password = Self.generateStrongPassword(
            length: pwdLength,
            includeLowercase: pwdIncludeLowercase,
            includeUppercase: pwdIncludeUppercase,
            includeDigits: pwdIncludeDigits,
            includeSymbols: pwdIncludeSymbols
        )
        showPassword = true
    }

    private static func generateStrongPassword(
        length: Int = 16,
        includeLowercase: Bool = true,
        includeUppercase: Bool = true,
        includeDigits: Bool = true,
        includeSymbols: Bool = false
    ) -> String {
        let lower = Array("abcdefghijklmnopqrstuvwxyz")
        let upper = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        let digits = Array("0123456789")
        let symbols = Array("!@#$%^&*_-+=")

        var pools: [[Character]] = []
        if includeLowercase { pools.append(lower) }
        if includeUppercase { pools.append(upper) }
        if includeDigits { pools.append(digits) }
        if includeSymbols { pools.append(symbols) }
        if pools.isEmpty {
            pools = [lower, upper, digits]
        }

        let targetLength = max(4, min(length, 128))
        var rng = SystemRandomNumberGenerator()
        var chars: [Character] = []
        chars.reserveCapacity(targetLength)

        // 先从每个已勾选字符集中至少抽取 1 个字符，保证覆盖所有勾选类型
        for pool in pools where chars.count < targetLength {
            if let ch = pool.randomElement(using: &rng) {
                chars.append(ch)
            }
        }

        let combined = pools.flatMap { $0 }
        while chars.count < targetLength {
            if let ch = combined.randomElement(using: &rng) {
                chars.append(ch)
            }
        }

        return String(chars.shuffled(using: &rng))
    }
}
