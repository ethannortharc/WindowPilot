import Foundation

// MARK: - AppName

/// A name in the forms people type it: as written, spelled in Latin letters
/// (微信 → "weixin"), and by initials ("wx", "gc" for Google Chrome).
/// Worked out once, because spelling is too slow for every keystroke.
public struct AppName: Equatable {

    let written: String
    let spelled: String
    let initials: String

    public init(_ name: String) {
        func words(_ text: String) -> [Substring] {
            TabSearch.fold(text).split { !$0.isLetter && !$0.isNumber }
        }
        // Character by character: right for initials, wrong for some words.
        let syllables = words(name.applyingTransform(.toLatin, reverse: false) ?? name)
        written = TabSearch.fold(name)
        spelled = (Self.pinyin(name).map(words) ?? syllables).joined()
        initials = syllables.count > 1 ? String(syllables.compactMap(\.first)) : ""
    }

    /// Word by word, so that 音乐 becomes "yinyue" and not "yinle".
    private static func pinyin(_ name: String) -> String? {
        guard name.range(of: "\\p{Han}", options: .regularExpression) != nil,
              let tokens = CFStringTokenizerCreate(
                nil, name as CFString, CFRange(location: 0, length: name.utf16.count),
                kCFStringTokenizerUnitWord, Locale(identifier: "zh_CN") as CFLocale
              ) else { return nil }
        var words: [String] = []
        while !CFStringTokenizerAdvanceToNextToken(tokens).isEmpty {
            let word = CFStringTokenizerCopyCurrentTokenAttribute(tokens, kCFStringTokenizerAttributeLatinTranscription)
            if let word = word as? String { words.append(word) }
        }
        return words.joined(separator: " ")
    }

    /// 0 when `word` (already folded) is not in the name.
    func score(_ word: String) -> Int {
        if written == word { return 120 }
        let asWritten = TabSearch.titleScore(written, word)
        if asWritten >= 80 { return asWritten }
        if spelled.hasPrefix(word) { return 90 }
        if word.count > 1, initials.hasPrefix(word) { return 70 }
        return asWritten
    }
}
