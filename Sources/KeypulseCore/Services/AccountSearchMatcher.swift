import Foundation

/// 账号搜索匹配器：支持原文、全拼（如 "teng" / "tengxun" 命中 "腾讯云"）以及拼音首字母（如 "txy" 命中 "腾讯云"）
public enum AccountSearchMatcher {
    private struct PinyinIndex {
        let fullPinyin: String
        let initials: String
    }

    private static let cacheLock = NSLock()
    private static var pinyinCache: [String: PinyinIndex] = [:]

    /// 判断账号是否匹配搜索关键词（支持空格分隔的多关键词，如 "ali cloud"）
    public static func matches(_ account: TOTPAccount, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        // 先尝试整串匹配（兼容 "xun yun" 这种带空格的连续拼音输入）
        if matchesText(account.issuer, query: trimmed) ||
           matchesText(account.accountName, query: trimmed) {
            return true
        }

        // 若包含空格，再尝试按词拆分，要求每个词都在 issuer 或 accountName 中命中
        let parts = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count > 1 else { return false }
        return parts.allSatisfy { part in
            matchesText(account.issuer, query: part) ||
            matchesText(account.accountName, query: part)
        }
    }

    /// 判断单个文本是否匹配关键词（原文、去空格全拼、拼音首字母）
    public static func matchesText(_ text: String, query: String) -> Bool {
        guard !text.isEmpty else { return false }

        // 1. 原文不区分大小写匹配
        if text.localizedCaseInsensitiveContains(query) {
            return true
        }

        // 2. 规范化查询词（小写、去除空格）
        let normalizedQuery = query
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
        guard !normalizedQuery.isEmpty else { return true }

        // 若查询词包含非 ASCII 字符（如中文），直接原文匹配即可
        guard normalizedQuery.unicodeScalars.allSatisfy({ $0.isASCII }) else {
            return false
        }

        // 3. 拼音全拼与首字母匹配
        let index = pinyinIndex(for: text)
        return index.fullPinyin.contains(normalizedQuery) ||
               index.initials.contains(normalizedQuery)
    }

    private static func pinyinIndex(for text: String) -> PinyinIndex {
        cacheLock.lock()
        if let cached = pinyinCache[text] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        // 仅当包含非 ASCII 字符（如中文）时执行拼音转换
        let hasNonASCII = text.unicodeScalars.contains { !$0.isASCII }
        let index: PinyinIndex

        if hasNonASCII {
            let latin = text
                .applyingTransform(.toLatin, reverse: false)?
                .applyingTransform(.stripDiacritics, reverse: false) ?? text

            let tokens = latin
                .lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }

            let fullPinyin = tokens.joined()
            let initials = String(tokens.compactMap(\.first))
            index = PinyinIndex(fullPinyin: fullPinyin, initials: initials)
        } else {
            let lowered = text.lowercased()
            let tokens = lowered
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
            let full = tokens.joined()
            let initials = String(tokens.compactMap(\.first))
            index = PinyinIndex(fullPinyin: full, initials: initials)
        }

        cacheLock.lock()
        pinyinCache[text] = index
        cacheLock.unlock()
        return index
    }
}
