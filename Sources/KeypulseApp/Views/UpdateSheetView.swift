import SwiftUI
import KeypulseCore

/// 发现新版本时的确认下载与安装弹窗
struct UpdateSheetView: View {
    @ObservedObject var updateManager: UpdateManager
    let release: AppReleaseInfo
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor.gradient)
                        .frame(width: 44, height: 44)
                    Image(systemName: "icloud.and.arrow.down.fill")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundColor(.white)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("发现新版本 \(release.version)")
                        .font(.headline)
                    Text("当前版本 \(updateManager.currentVersion)  →  最新版本 \(release.version)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }

                Spacer()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("更新内容")
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.secondary)

                ScrollView {
                    Text(formattedReleaseNotes)
                        .font(.system(size: 12.5))
                        .foregroundColor(.primary)
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(10)
                }
                .frame(height: 150)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
            }

            if updateManager.isDownloading {
                VStack(alignment: .leading, spacing: 6) {
                    if let progress = updateManager.downloadProgress {
                        ProgressView(value: progress, total: 1.0)
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                    }

                    Text(updateManager.downloadStatusText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            } else if let errorMessage = updateManager.downloadErrorMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                Button("前往 GitHub 查看") {
                    updateManager.openReleasePage(for: release)
                }
                .buttonStyle(.link)
                .font(.caption)

                Spacer()

                Button(updateManager.isDownloading ? "取消下载" : "稍后再说") {
                    if updateManager.isDownloading {
                        updateManager.cancelDownload()
                    } else {
                        dismiss()
                    }
                }
                .keyboardShortcut(.cancelAction)

                Button(release.downloadURL != nil ? "下载并安装" : "前往下载") {
                    updateManager.downloadAndInstall(release)
                }
                .buttonStyle(.borderedProminent)
                .disabled(updateManager.isDownloading)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onDisappear {
            if updateManager.isDownloading {
                updateManager.cancelDownload()
            }
        }
    }

    private var formattedReleaseNotes: AttributedString {
        let raw = release.releaseNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            return AttributedString("包含问题修复与体验优化。")
        }

        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        let lines = raw.components(separatedBy: .newlines)
        var result = AttributedString()

        for (index, rawLine) in lines.enumerated() {
            if index > 0 {
                result.append(AttributedString("\n"))
            }

            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("### ") || trimmed.hasPrefix("## ") || trimmed.hasPrefix("# ") {
                let headingText = trimmed.drop { $0 == "#" || $0 == " " }
                var lineAttr = (try? AttributedString(markdown: String(headingText), options: options))
                    ?? AttributedString(String(headingText))
                lineAttr.font = .system(size: 13, weight: .semibold)
                result.append(lineAttr)
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                let itemText = "• " + trimmed.dropFirst(2)
                let lineAttr = (try? AttributedString(markdown: itemText, options: options))
                    ?? AttributedString(itemText)
                result.append(lineAttr)
            } else {
                let lineAttr = (try? AttributedString(markdown: rawLine, options: options))
                    ?? AttributedString(rawLine)
                result.append(lineAttr)
            }
        }

        return result
    }
}
