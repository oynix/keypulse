import Foundation
import Darwin

/// 主应用与 KeypulseNativeHost 之间的 Unix Domain Socket 本地通信（权限 0600，无网络端口暴露）
public enum VaultIPC {
    public static var defaultSocketPath: String {
        AccountStore.defaultDataDirectory()
            .appendingPathComponent("keypulse.sock")
            .path
    }
}

/// 运行在 Keypulse.app 内部的 Unix Domain Socket 服务端
public final class VaultIPCServer {
    public typealias RequestHandler = (NativeHostRequest) -> NativeHostResponse

    private let socketPath: String
    private let handler: RequestHandler
    private var serverFD: Int32 = -1
    private var isRunning = false
    private let queue = DispatchQueue(label: "com.authenticator.keypulse.ipc.server", qos: .userInitiated)

    public init(socketPath: String = VaultIPC.defaultSocketPath, handler: @escaping RequestHandler) {
        self.socketPath = socketPath
        self.handler = handler
    }

    public func start() {
        guard !isRunning else { return }

        let dirURL = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        unlink(socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxLen else {
            close(fd)
            return
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { cPtr in
                for i in 0..<pathBytes.count {
                    cPtr[i] = CChar(bitPattern: pathBytes[i])
                }
                cPtr[pathBytes.count] = 0
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            close(fd)
            return
        }

        // 限制仅当前用户可连接该本地套接字
        chmod(socketPath, 0o600)

        guard listen(fd, 16) == 0 else {
            close(fd)
            unlink(socketPath)
            return
        }

        self.serverFD = fd
        self.isRunning = true

        queue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    public func stop() {
        isRunning = false
        if serverFD >= 0 {
            close(serverFD)
            serverFD = -1
        }
        unlink(socketPath)
    }

    deinit {
        stop()
    }

    private func acceptLoop() {
        while isRunning && serverFD >= 0 {
            let clientFD = accept(serverFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }
            handleClient(clientFD)
        }
    }

    private func handleClient(_ clientFD: Int32) {
        defer { close(clientFD) }

        guard let lengthData = readExact(4, from: clientFD) else { return }
        let payloadLength = lengthData.withUnsafeBytes { raw -> UInt32 in
            UInt32(littleEndian: raw.load(as: UInt32.self))
        }
        guard payloadLength > 0, payloadLength <= 1_048_576 else { return }
        guard let payloadData = readExact(Int(payloadLength), from: clientFD) else { return }

        let response: NativeHostResponse
        if let request = try? JSONDecoder().decode(NativeHostRequest.self, from: payloadData) {
            response = handler(request)
        } else {
            response = NativeHostResponse(ok: false, error: "Invalid request payload")
        }

        if let responseData = try? JSONEncoder().encode(response) {
            let frame = NativeHostService.encodeFrame(responseData)
            writeAll(frame, to: clientFD)
        }
    }

    private func readExact(_ count: Int, from fd: Int32) -> Data? {
        var data = Data(count: count)
        var offset = 0
        while offset < count {
            let n = data.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: offset), count - offset)
            }
            if n <= 0 { return nil }
            offset += n
        }
        return data
    }

    private func writeAll(_ data: Data, to fd: Int32) {
        var offset = 0
        while offset < data.count {
            let n = data.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.write(fd, base.advanced(by: offset), data.count - offset)
            }
            if n <= 0 { return }
            offset += n
        }
    }
}

/// 运行在 KeypulseNativeHost 内部的 Unix Domain Socket 客户端
public enum VaultIPCClient {
    public static func send(
        _ request: NativeHostRequest,
        socketPath: String = VaultIPC.defaultSocketPath
    ) -> NativeHostResponse? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxLen else { return nil }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { cPtr in
                for i in 0..<pathBytes.count {
                    cPtr[i] = CChar(bitPattern: pathBytes[i])
                }
                cPtr[pathBytes.count] = 0
            }
        }

        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else { return nil }

        guard let requestData = try? JSONEncoder().encode(request) else { return nil }
        let frame = NativeHostService.encodeFrame(requestData)

        var offset = 0
        while offset < frame.count {
            let n = frame.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.write(fd, base.advanced(by: offset), frame.count - offset)
            }
            if n <= 0 { return nil }
            offset += n
        }

        guard let lengthData = readExact(4, from: fd) else { return nil }
        let payloadLength = lengthData.withUnsafeBytes { raw -> UInt32 in
            UInt32(littleEndian: raw.load(as: UInt32.self))
        }
        guard payloadLength > 0, payloadLength <= 1_048_576 else { return nil }
        guard let payloadData = readExact(Int(payloadLength), from: fd) else { return nil }

        return try? JSONDecoder().decode(NativeHostResponse.self, from: payloadData)
    }

    private static func readExact(_ count: Int, from fd: Int32) -> Data? {
        var data = Data(count: count)
        var offset = 0
        while offset < count {
            let n = data.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: offset), count - offset)
            }
            if n <= 0 { return nil }
            offset += n
        }
        return data
    }
}
