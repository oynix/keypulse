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
                    Image(systemName: "arrow.down.app.fill")
                        .font(.system(size: 22, weight: .semibold))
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
                    Text(release.releaseNotes.isEmpty ? "包含问题修复与体验优化。" : release.releaseNotes)
                        .font(.system(size: 12.5))
                        .foregroundColor(.primary)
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
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在下载并准备安装，完成后将自动重启 Keypulse...")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } else if let errorMessage = updateManager.downloadErrorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundColor(.orange)
                }
            }

            HStack {
                Button("前往 GitHub 查看") {
                    updateManager.openReleasePage(for: release)
                }
                .buttonStyle(.link)
                .font(.caption)

                Spacer()

                Button("稍后再说") {
                    dismiss()
                }
                .disabled(updateManager.isDownloading)

                Button(release.downloadURL != nil ? "下载并安装" : "前往下载") {
                    updateManager.downloadAndInstall(release)
                }
                .buttonStyle(.borderedProminent)
                .disabled(updateManager.isDownloading)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
