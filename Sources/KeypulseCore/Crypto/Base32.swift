import Foundation

/// RFC 4648 Base32 解码工具
public enum Base32 {
    public enum DecodingError: LocalizedError, Equatable {
        case emptyInput
        case invalidCharacter(Character)
        case invalidLength

        public var errorDescription: String? {
            switch self {
            case .emptyInput:
                return "密钥不能为空"
            case .invalidCharacter(let ch):
                return "密钥包含无效的 Base32 字符：\(ch)"
            case .invalidLength:
                return "密钥长度无效，无法解码为有效的字节序列"
            }
        }
    }

    /// 规范化密钥字符串：移除空格、连字符并转为大写
    public static func normalize(_ input: String) -> String {
        input
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\t", with: "")
            .uppercased()
    }

    /// 将 Base32 字符串解码为原始字节 Data
    public static func decode(_ input: String) throws -> Data {
        let cleaned = normalize(input).replacingOccurrences(of: "=", with: "")
        guard !cleaned.isEmpty else {
            throw DecodingError.emptyInput
        }

        var buffer: UInt32 = 0
        var bitsLeft = 0
        var bytes = [UInt8]()
        bytes.reserveCapacity(cleaned.count * 5 / 8)

        for char in cleaned {
            let value: UInt32
            switch char {
            case "A"..."Z":
                value = UInt32(char.asciiValue! - Character("A").asciiValue!)
            case "2"..."7":
                value = UInt32(char.asciiValue! - Character("2").asciiValue! + 26)
            default:
                throw DecodingError.invalidCharacter(char)
            }

            buffer = (buffer << 5) | value
            bitsLeft += 5

            if bitsLeft >= 8 {
                bitsLeft -= 8
                let byte = UInt8((buffer >> bitsLeft) & 0xFF)
                bytes.append(byte)
            }
        }

        guard !bytes.isEmpty else {
            throw DecodingError.invalidLength
        }

        return Data(bytes)
    }

    /// 校验字符串是否是合法的 Base32 密钥
    public static func isValid(_ input: String) -> Bool {
        (try? decode(input)) != nil
    }
}
