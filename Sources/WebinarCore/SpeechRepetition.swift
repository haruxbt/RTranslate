import Foundation

public enum SpeechRepetition {
    private static let words = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+(?:['’][\p{L}\p{N}]+)*"#)
    private static let sentenceEnd = CharacterSet(charactersIn: ".!?。！？")
    private static let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;:!?."))

    private struct Word {
        let text: String
        let range: Range<String.Index>
    }

    private static func tokens(_ text: String) -> [Word] {
        words.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            guard let range = Range($0.range, in: text) else { return nil }
            return Word(text: text[range].lowercased().replacingOccurrences(of: "’", with: "'"), range: range)
        }
    }

    /// Strip the start of a new unit only when it repeats the end of a nearby unit.
    public static func removeBoundaryEcho(_ text: String, after previous: String) -> String {
        let previousWords = Array(tokens(previous).suffix(42).map(\.text))
        let current = tokens(text)
        let maximum = min(previousWords.count, current.count)
        guard maximum >= 5 else { return text }
        for count in stride(from: maximum, through: 5, by: -1) {
            guard previousWords.suffix(count).elementsEqual(current.prefix(count).map(\.text)) else { continue }
            // Keep visibly intentional contrasts and qualifications.
            let tail = text[current[count - 1].range.upperBound...]
            let remainder = String(tail.drop(while: { character in
                character.unicodeScalars.allSatisfy(separators.contains)
            })).trimmingCharacters(in: .whitespacesAndNewlines)
            if remainder.range(of: #"^(?:but|not|except|unless)\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
                return text
            }
            return remainder
        }
        return text
    }

    /// A recognizer can echo a complete phrase later in the same result.
    public static func removeEnglishEchoes(_ text: String) -> String {
        var result = text
        while let echo = repeatedEnglishRange(result) {
            result.removeSubrange(echo)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func repeatedEnglishRange(_ text: String) -> Range<String.Index>? {
        let tokens = tokens(text)
        guard tokens.count >= 10 else { return nil }
        for later in 5...(tokens.count - 5) {
            let priorEnd = later - 5
            for earlier in max(0, later - 48)...priorEnd where tokens[earlier].text == tokens[later].text {
                var length = 1
                while earlier + length < later, later + length < tokens.count,
                      tokens[earlier + length].text == tokens[later + length].text {
                    length += 1
                }
                guard length >= 5, later - earlier - length <= 22 else { continue }
                let end = tokens[later + length - 1].range.upperBound
                let next = later + length < tokens.count ? tokens[later + length].range.lowerBound : text.endIndex
                let ending = text[end..<next]
                guard next == text.endIndex || ending.unicodeScalars.contains(where: sentenceEnd.contains) else { continue }
                let start = tokens[later].range.lowerBound
                let before = text[tokens[later - 1].range.upperBound..<start]
                if before.unicodeScalars.contains(where: sentenceEnd.contains) || later == earlier + length {
                    return start..<next
                }
            }
        }
        return nil
    }

    public static func removeJapaneseEchoes(_ text: String) -> String {
        var recent: [String] = []
        var result = ""
        var start = text.startIndex
        func append(_ sentence: Substring) {
            let key = sentence.filter { $0.isLetter || $0.isNumber }
            if key.count >= 12 {
                guard !recent.contains(key) else { return }
                recent.append(key)
                if recent.count > 3 { recent.removeFirst() }
            }
            result += sentence
        }
        for index in text.indices where text[index].unicodeScalars.contains(where: sentenceEnd.contains) {
            let end = text.index(after: index)
            append(text[start..<end])
            start = end
        }
        append(text[start...])
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
