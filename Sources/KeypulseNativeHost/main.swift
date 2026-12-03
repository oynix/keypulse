import Foundation
import KeypulseCore

/// Chromium Native Messaging Host 入口：仅作为无状态安全代理，通过 Unix Domain Socket 转发给已运行的 Keypulse.app
private func readExactBytes(_ count: Int, from handle: FileHandle) -> Data? {
    var buffer = Data()
    buffer.reserveCapacity(count)
    while buffer.count < count {
        let remaining = count - buffer.count
        guard let chunk = try? handle.read(upToCount: remaining), !chunk.isEmpty else {
            return nil
        }
        buffer.append(chunk)
    }
    return buffer
}

private func writeResponse(_ response: NativeHostResponse, to handle: FileHandle) {
    let encoder = JSONEncoder()
    guard let jsonData = try? encoder.encode(response) else { return }
    let frame = NativeHostService.encodeFrame(jsonData)
    try? handle.write(contentsOf: frame)
}

private func launchKeypulseApp() {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    process.arguments = ["-b", "com.authenticator.keypulse"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try? process.run()
}

let stdinHandle = FileHandle.standardInput
let stdoutHandle = FileHandle.standardOutput

while true {
    guard let lengthData = readExactBytes(4, from: stdinHandle) else {
        break
    }

    let messageLength = lengthData.withUnsafeBytes { raw -> UInt32 in
        UInt32(littleEndian: raw.load(as: UInt32.self))
    }

    guard messageLength > 0, messageLength <= 1_048_576 else {
        writeResponse(NativeHostResponse(ok: false, error: "Invalid message length"), to: stdoutHandle)
        break
    }

    guard let payloadData = readExactBytes(Int(messageLength), from: stdinHandle) else {
        break
    }

    do {
        let request = try JSONDecoder().decode(NativeHostRequest.self, from: payloadData)

        if let response = VaultIPCClient.send(request) {
            writeResponse(response, to: stdoutHandle)
        } else if request.action == "unlock" {
            // 主应用未运行时，直接拉起 Keypulse.app 让用户解锁
            launchKeypulseApp()
            writeResponse(NativeHostResponse(ok: true, state: "locked"), to: stdoutHandle)
        } else {
            // 主应用未运行：根据本地是否存在 vault.enc 判断是“未设置密码”还是“已锁定”
            let hasVault = FileManager.default.fileExists(atPath: AccountStore.defaultVaultURL().path)
            let state = hasVault ? "locked" : "needs_setup"
            let message = hasVault ? "Keypulse 未运行或已锁定，请打开并解锁" : "请先打开 Keypulse 设置主密码"
            writeResponse(NativeHostResponse(ok: false, state: state, error: message), to: stdoutHandle)
        }
    } catch {
        writeResponse(NativeHostResponse(ok: false, error: error.localizedDescription), to: stdoutHandle)
    }
}
