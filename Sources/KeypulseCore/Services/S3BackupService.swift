import Foundation
import CryptoKit

/// S3 兼容对象存储备份配置（兼容 AWS S3、Cloudflare R2、Backblaze B2、MinIO、阿里云 OSS 等）
public struct S3BackupConfig: Equatable, Sendable {
    public var endpoint: String
    public var region: String
    public var bucket: String
    public var objectKey: String
    public var accessKeyID: String
    public var secretAccessKey: String
    public var usePathStyle: Bool
    public var autoBackup: Bool

    public init(
        endpoint: String = "",
        region: String = "auto",
        bucket: String = "",
        objectKey: String = "keypulse/vault.enc",
        accessKeyID: String = "",
        secretAccessKey: String = "",
        usePathStyle: Bool = true,
        autoBackup: Bool = false
    ) {
        self.endpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        self.region = region.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bucket = bucket.trimmingCharacters(in: .whitespacesAndNewlines)
        self.objectKey = objectKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.accessKeyID = accessKeyID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.secretAccessKey = secretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.usePathStyle = usePathStyle
        self.autoBackup = autoBackup
    }

    public var isConfigured: Bool {
        !endpoint.isEmpty && !bucket.isEmpty && !objectKey.isEmpty &&
        !accessKeyID.isEmpty && !secretAccessKey.isEmpty
    }

    public var normalizedRegion: String {
        region.isEmpty ? "us-east-1" : region
    }

    public var normalizedObjectKey: String {
        let trimmed = objectKey.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return trimmed.isEmpty ? "keypulse/vault.enc" : trimmed
    }
}

public struct S3ObjectMetadata: Equatable, Sendable {
    public let exists: Bool
    public let contentLength: Int64?
    public let lastModified: String?
    public let lastModifiedDate: Date?
    public let eTag: String?

    public init(
        exists: Bool,
        contentLength: Int64?,
        lastModified: String?,
        lastModifiedDate: Date? = nil,
        eTag: String?
    ) {
        self.exists = exists
        self.contentLength = contentLength
        self.lastModified = lastModified
        self.lastModifiedDate = lastModifiedDate
        self.eTag = eTag
    }
}

public struct S3DownloadResult: Equatable, Sendable {
    public let data: Data
    public let metadata: S3ObjectMetadata
}

public enum S3BackupError: LocalizedError, Equatable {
    case incompleteConfig
    case invalidEndpoint
    case notEncryptedVault
    case objectNotFound
    case authenticationFailed(statusCode: Int)
    case httpError(statusCode: Int, message: String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .incompleteConfig:
            return "请先完整填写 S3 Endpoint、Bucket、Access Key 与 Secret Key"
        case .invalidEndpoint:
            return "S3 Endpoint 地址格式无效（需包含 https:// 或 http://）"
        case .notEncryptedVault:
            return "数据不是合法的 Keypulse 加密保险库格式，已拒绝操作"
        case .objectNotFound:
            return "云端尚未找到备份文件"
        case .authenticationFailed(let code):
            return "S3 鉴权失败（HTTP \(code)），请检查 Access Key、Secret Key、Region 与 Bucket 权限"
        case .httpError(let code, let message):
            return message.isEmpty ? "S3 请求失败（HTTP \(code)）" : "S3 请求失败（HTTP \(code)）：\(message)"
        case .invalidResponse:
            return "无法解析 S3 服务器响应"
        }
    }
}

/// 零第三方依赖 S3 兼容客户端（标准 AWS Signature Version 4，纯 CryptoKit + URLSession）
public enum S3BackupService {
    /// 构造并签名标准 AWS SigV4 URLRequest
    public static func makeSignedRequest(
        method: String,
        config: S3BackupConfig,
        body: Data = Data(),
        contentType: String? = nil,
        date: Date = Date()
    ) throws -> URLRequest {
        guard config.isConfigured else {
            throw S3BackupError.incompleteConfig
        }

        let endpointString = config.endpoint.hasSuffix("/")
            ? String(config.endpoint.dropLast())
            : config.endpoint

        guard let baseURL = URL(string: endpointString),
              let scheme = baseURL.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let baseHost = baseURL.host, !baseHost.isEmpty else {
            throw S3BackupError.invalidEndpoint
        }

        let objectKey = config.normalizedObjectKey
        let hostHeader: String
        let requestURL: URL
        let canonicalURI: String

        if config.usePathStyle {
            if let port = baseURL.port {
                hostHeader = "\(baseHost):\(port)"
            } else {
                hostHeader = baseHost
            }
            let basePath = baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            var segments: [String] = []
            if !basePath.isEmpty {
                segments.append(contentsOf: basePath.split(separator: "/").map(String.init))
            }
            segments.append(config.bucket)
            segments.append(contentsOf: objectKey.split(separator: "/").map(String.init))

            canonicalURI = "/" + segments.map { awsURIEncode($0) }.joined(separator: "/")
            var components = URLComponents()
            components.scheme = scheme
            components.host = baseHost
            components.port = baseURL.port
            components.percentEncodedPath = canonicalURI
            guard let builtURL = components.url else {
                throw S3BackupError.invalidEndpoint
            }
            requestURL = builtURL
        } else {
            let vhost = "\(config.bucket).\(baseHost)"
            if let port = baseURL.port {
                hostHeader = "\(vhost):\(port)"
            } else {
                hostHeader = vhost
            }
            let segments = objectKey.split(separator: "/").map(String.init)
            canonicalURI = "/" + segments.map { awsURIEncode($0) }.joined(separator: "/")
            var components = URLComponents()
            components.scheme = scheme
            components.host = vhost
            components.port = baseURL.port
            components.percentEncodedPath = canonicalURI
            guard let builtURL = components.url else {
                throw S3BackupError.invalidEndpoint
            }
            requestURL = builtURL
        }

        let amzDate = formatAmzDate(date)
        let dateStamp = String(amzDate.prefix(8))
        let region = config.normalizedRegion
        let service = "s3"
        let payloadHash = sha256Hex(body)

        var headerMap: [String: String] = [
            "host": hostHeader,
            "x-amz-content-sha256": payloadHash,
            "x-amz-date": amzDate
        ]
        if let contentType, !contentType.isEmpty {
            headerMap["content-type"] = contentType
        }

        let sortedKeys = headerMap.keys.sorted()
        let canonicalHeaders = sortedKeys.map { "\($0):\(headerMap[$0]!)\n" }.joined()
        let signedHeaders = sortedKeys.joined(separator: ";")

        let canonicalRequest = [
            method.uppercased(),
            canonicalURI,
            "",
            canonicalHeaders,
            signedHeaders,
            payloadHash
        ].joined(separator: "\n")

        let credentialScope = "\(dateStamp)/\(region)/\(service)/aws4_request"
        let stringToSign = [
            "AWS4-HMAC-SHA256",
            amzDate,
            credentialScope,
            sha256Hex(Data(canonicalRequest.utf8))
        ].joined(separator: "\n")

        let signingKey = deriveSigningKey(
            secretKey: config.secretAccessKey,
            dateStamp: dateStamp,
            region: region,
            service: service
        )
        let signature = hmacSHA256Hex(key: signingKey, data: Data(stringToSign.utf8))

        let authorization = "AWS4-HMAC-SHA256 Credential=\(config.accessKeyID)/\(credentialScope), SignedHeaders=\(signedHeaders), Signature=\(signature)"

        var request = URLRequest(url: requestURL)
        request.httpMethod = method.uppercased()
        request.timeoutInterval = 30
        request.setValue(hostHeader, forHTTPHeaderField: "Host")
        request.setValue(amzDate, forHTTPHeaderField: "x-amz-date")
        request.setValue(payloadHash, forHTTPHeaderField: "x-amz-content-sha256")
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        if let contentType, !contentType.isEmpty {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        if !body.isEmpty {
            request.httpBody = body
        }

        return request
    }

    /// 测试 S3 连接与权限（HEAD 对象：200 表示已有备份，404 表示连接与鉴权正常但尚无备份）
    public static func testConnection(
        config: S3BackupConfig,
        session: URLSession = .shared
    ) async throws -> S3ObjectMetadata {
        let request = try makeSignedRequest(method: "HEAD", config: config)
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw S3BackupError.invalidResponse
        }

        switch http.statusCode {
        case 200...299:
            let length = http.value(forHTTPHeaderField: "Content-Length").flatMap { Int64($0) }
            let lastMod = http.value(forHTTPHeaderField: "Last-Modified")
            let lastModDate = lastMod.flatMap { parseHTTPDate($0) }
            let etag = normalizeETag(http.value(forHTTPHeaderField: "ETag"))
            return S3ObjectMetadata(
                exists: true,
                contentLength: length,
                lastModified: lastMod,
                lastModifiedDate: lastModDate,
                eTag: etag
            )
        case 404:
            return S3ObjectMetadata(exists: false, contentLength: nil, lastModified: nil, lastModifiedDate: nil, eTag: nil)
        case 401, 403:
            throw S3BackupError.authenticationFailed(statusCode: http.statusCode)
        default:
            throw S3BackupError.httpError(statusCode: http.statusCode, message: "")
        }
    }

    /// 上传已加密的 vault.enc 到 S3（强校验必须是 EncryptedVaultEnvelope 密文），返回响应 ETag
    @discardableResult
    public static func uploadVault(
        encryptedData: Data,
        config: S3BackupConfig,
        session: URLSession = .shared
    ) async throws -> String? {
        guard (try? JSONDecoder().decode(EncryptedVaultEnvelope.self, from: encryptedData)) != nil else {
            throw S3BackupError.notEncryptedVault
        }

        let request = try makeSignedRequest(
            method: "PUT",
            config: config,
            body: encryptedData,
            contentType: "application/octet-stream"
        )
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw S3BackupError.invalidResponse
        }

        if (200...299).contains(http.statusCode) {
            return normalizeETag(http.value(forHTTPHeaderField: "ETag"))
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw S3BackupError.authenticationFailed(statusCode: http.statusCode)
        }
        let detail = extractS3ErrorMessage(from: data)
        throw S3BackupError.httpError(statusCode: http.statusCode, message: detail)
    }

    /// 生成带时间戳的历史快照对象路径（例如 keypulse/vault.enc -> keypulse/history/vault-20261206-172814.enc）
    public static func snapshotObjectKey(
        for objectKey: String,
        date: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        let trimmed = objectKey.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let normalized = trimmed.isEmpty ? "keypulse/vault.enc" : trimmed

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: date)

        let parts = normalized.split(separator: "/").map(String.init)
        let fileName = parts.last ?? "vault.enc"
        let parentParts = parts.dropLast()

        let stampedFileName: String
        if let dotIndex = fileName.lastIndex(of: "."), dotIndex != fileName.startIndex {
            let base = fileName[..<dotIndex]
            let ext = fileName[dotIndex...]
            stampedFileName = "\(base)-\(stamp)\(ext)"
        } else {
            stampedFileName = "\(fileName)-\(stamp)"
        }

        if parentParts.isEmpty {
            return "history/\(stampedFileName)"
        }
        return (parentParts + ["history", stampedFileName]).joined(separator: "/")
    }

    /// 每次上传 2 份：最新覆盖版（config.normalizedObjectKey）+ 带时间戳的历史快照
    @discardableResult
    public static func uploadVaultWithSnapshot(
        encryptedData: Data,
        config: S3BackupConfig,
        date: Date = Date(),
        session: URLSession = .shared
    ) async throws -> (snapshotKey: String, eTag: String?) {
        let primaryETag = try await uploadVault(encryptedData: encryptedData, config: config, session: session)

        let snapshotKey = snapshotObjectKey(for: config.normalizedObjectKey, date: date)
        var snapshotConfig = config
        snapshotConfig.objectKey = snapshotKey
        _ = try await uploadVault(encryptedData: encryptedData, config: snapshotConfig, session: session)
        return (snapshotKey, primaryETag)
    }

    /// 从 S3 下载加密的 vault.enc 并附带云端元数据（ETag / Last-Modified）
    public static func downloadVaultWithMetadata(
        config: S3BackupConfig,
        session: URLSession = .shared
    ) async throws -> S3DownloadResult {
        let request = try makeSignedRequest(method: "GET", config: config)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw S3BackupError.invalidResponse
        }

        if (200...299).contains(http.statusCode) {
            guard (try? JSONDecoder().decode(EncryptedVaultEnvelope.self, from: data)) != nil else {
                throw S3BackupError.notEncryptedVault
            }
            let length = http.value(forHTTPHeaderField: "Content-Length").flatMap { Int64($0) } ?? Int64(data.count)
            let lastMod = http.value(forHTTPHeaderField: "Last-Modified")
            let lastModDate = lastMod.flatMap { parseHTTPDate($0) }
            let etag = normalizeETag(http.value(forHTTPHeaderField: "ETag"))
            let meta = S3ObjectMetadata(
                exists: true,
                contentLength: length,
                lastModified: lastMod,
                lastModifiedDate: lastModDate,
                eTag: etag
            )
            return S3DownloadResult(data: data, metadata: meta)
        }
        if http.statusCode == 404 {
            throw S3BackupError.objectNotFound
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw S3BackupError.authenticationFailed(statusCode: http.statusCode)
        }
        let detail = extractS3ErrorMessage(from: data)
        throw S3BackupError.httpError(statusCode: http.statusCode, message: detail)
    }

    /// 从 S3 下载加密的 vault.enc
    public static func downloadVault(
        config: S3BackupConfig,
        session: URLSession = .shared
    ) async throws -> Data {
        try await downloadVaultWithMetadata(config: config, session: session).data
    }

    // MARK: - AWS SigV4 密码学辅助函数

    private static func deriveSigningKey(
        secretKey: String,
        dateStamp: String,
        region: String,
        service: String
    ) -> SymmetricKey {
        let kSecret = SymmetricKey(data: Data(("AWS4" + secretKey).utf8))
        let kDate = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(dateStamp.utf8), using: kSecret)))
        let kRegion = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(region.utf8), using: kDate)))
        let kService = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(service.utf8), using: kRegion)))
        return SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data("aws4_request".utf8), using: kService)))
    }

    private static func hmacSHA256Hex(key: SymmetricKey, data: Data) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: data, using: key)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func formatAmzDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }

    /// RFC 3986 严格编码（仅保留 A-Z a-z 0-9 - _ . ~）
    public static func awsURIEncode(_ segment: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
    }

    /// 解析 HTTP RFC 1123 Last-Modified 日期（如 "Mon, 07 Dec 2026 01:08:26 GMT"）
    public static func parseHTTPDate(_ value: String) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)

        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) {
                return date
            }
        }
        return nil
    }

    private static func normalizeETag(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func extractS3ErrorMessage(from data: Data) -> String {
        guard let text = String(data: data, encoding: .utf8) else { return "" }
        if let start = text.range(of: "<Message>"),
           let end = text.range(of: "</Message>", range: start.upperBound..<text.endIndex) {
            return String(text[start.upperBound..<end.lowerBound])
        }
        if let start = text.range(of: "<Code>"),
           let end = text.range(of: "</Code>", range: start.upperBound..<text.endIndex) {
            return String(text[start.upperBound..<end.lowerBound])
        }
        return ""
    }
}
