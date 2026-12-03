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
            case .add: return "添加验证器账号"
            case .edit: return "修改验证器账号"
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

    @State private var otpauthInput: String = ""
    @State private var issuer: String = ""
    @State private var accountName: String = ""
    @State private var password: String = ""
    @State private var showPassword: Bool = false
    @State private var secret: String = ""
    @State private var domainsText: String = ""
    @State private var showSecret: Bool = false
    @State private var algorithm: TOTPAlgorithm = .sha1
    @State private var digits: Int = 6
    @State private var period: Int = 30
    @State private var showAdvanced: Bool = false
    @State private var validationMessage: String?

    init(mode: Mode, onSave: @escaping (TOTPAccount) -> Void) {
        self.mode = mode
        self.onSave = onSave

        if case .edit(let account) = mode {
            _issuer = State(initialValue: account.issuer)
            _accountName = State(initialValue: account.accountName)
            _password = State(initialValue: account.password)
            _secret = State(initialValue: account.secret)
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
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                        .font(.title3)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // 快速解析 otpauth:// 链接（添加模式优先展示）
                    if case .add = mode {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label("快速导入 otpauth:// 链接（可选）", systemImage: "link.badge.plus")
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
                        .padding(12)
                        .background(Color.accentColor.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    // 基本信息
                    VStack(alignment: .leading, spacing: 12) {
                        fieldRow(title: "服务名称（Issuer）") {
                            TextField("例如：GitHub、Google、AWS", text: $issuer)
                                .textFieldStyle(.roundedBorder)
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

                                Button {
                                    showPassword.toggle()
                                } label: {
                                    Image(systemName: showPassword ? "eye.slash" : "eye")
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .help(showPassword ? "隐藏密码" : "显示密码")

                                Button {
                                    password = Self.generateStrongPassword()
                                    showPassword = true
                                } label: {
                                    Image(systemName: "wand.and.stars")
                                        .foregroundColor(.accentColor)
                                }
                                .buttonStyle(.borderless)
                                .help("随机生成 20 位强密码")
                            }
                        }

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

                        fieldRow(title: "匹配域名（浏览器插件自动匹配，多个用逗号或空格分隔，可选）") {
                            TextField("例如：github.com, sso.company.com", text: $domainsText)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12.5))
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
                                    .foregroundColor(.accentColor)
                            }
                            .padding(12)
                            .background(Color(nsColor: .controlBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                            )
                        }
                    }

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
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 440, height: 520)
    }

    @ViewBuilder
    private func fieldRow<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)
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
            issuer: issuer,
            accountName: accountName,
            password: password,
            secret: secret,
            algorithm: algorithm,
            digits: digits,
            period: period,
            domains: TOTPAccount.parseDomains(from: domainsText),
            createdAt: createdAt,
            updatedAt: Date()
        )
        onSave(account)
        dismiss()
    }

    private static func generateStrongPassword(length: Int = 20) -> String {
        let chars = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#$%^&*_-+=")
        var result = ""
        result.reserveCapacity(length)
        for _ in 0..<length {
            if let ch = chars.randomElement() {
                result.append(ch)
            }
        }
        return result
    }
}
