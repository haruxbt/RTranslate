import Foundation
import NaturalLanguage

/// Preserve each translation in history while preparing shorter passages for video and voice.
public enum CaptionPages {
    public static func split(_ text: String) -> [String] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        let tokens = tokenizer.tokens(for: text.startIndex..<text.endIndex)
        let before = Dictionary(uniqueKeysWithValues: tokens.map { ($0.upperBound, text[$0]) })
        let after = Dictionary(uniqueKeysWithValues: tokens.map { ($0.lowerBound, text[$0]) })
        let particles: Set<Substring> = ["は", "が", "を", "に", "へ", "の", "で", "と", "も", "から", "まで", "より", "など", "だけ"]
        let boundWords: Set<Substring> = ["て", "た", "っ", "いる", "い", "おり", "ます", "です", "でした", "ない", "なく",
                                          "する", "し", "さ", "れ", "られ", "なっ", "なる", "こと", "もの", "はず", "べき", "よう", "わけ"]
        let boundPrefixes: Set<Substring> = ["その", "この", "あの", "どの", "再", "非", "未", "各"]
        let hardLimit = 106 // A full-width character counts as two columns.
        let minimum = 38
        let characterLimit = 60
        let sentences = "。！？!?"
        let clauses = "；;、，：:"
        let closing = "」』）”)】"
        let opening = "「『（“(【"
        let indices = Array(text.indices) + [text.endIndex]
        var prefix = [0]
        for character in text { prefix.append(prefix.last! + (character.isASCII ? 1 : 2)) }
        var pages: [String] = []
        var start = 0
        while start < indices.count - 1 {
            let remaining = prefix.last! - prefix[start]
            if remaining <= hardLimit && indices.count - 1 - start <= characterLimit {
                pages.append(String(text[indices[start]...]))
                break
            }
            // Avoid a tiny last page by balancing the last two when possible.
            let limit = min(hardLimit, max(minimum, remaining - minimum))
            var end = start + 1
            while end + 1 < indices.count && end - start < characterLimit
                    && prefix[end + 1] - prefix[start] <= limit { end += 1 }
            var sentenceEnd: Int?, clauseEnd: Int?, phraseEnd: Int?, wordEnd: Int?
            for boundary in (start + 1)...end {
                let width = prefix[boundary] - prefix[start]
                guard width >= minimum else { continue }
                let previous = text[indices[boundary - 1]]
                let next = text[indices[boundary]]
                guard !(sentences + clauses + closing + "・,.").contains(next), !opening.contains(previous) else { continue }
                var terminal = boundary - 1
                while terminal > start && closing.contains(text[indices[terminal]]) { terminal -= 1 }
                let mark = text[indices[terminal]]
                let latinPunctuation = terminal + 1 < indices.count - 1 && text[indices[terminal + 1]].isWhitespace
                if sentences.contains(mark) || (mark == "." && latinPunctuation) {
                    sentenceEnd = boundary
                } else if clauses.contains(mark) || (mark == "," && latinPunctuation) {
                    clauseEnd = boundary
                } else if previous.isWhitespace {
                    phraseEnd = boundary
                } else if let left = before[indices[boundary]], let right = after[indices[boundary]],
                          !particles.contains(right), !boundWords.contains(right), !boundPrefixes.contains(left) {
                    if particles.contains(left) { phraseEnd = boundary }
                    wordEnd = boundary
                }
            }
            let cut = sentenceEnd ?? clauseEnd ?? phraseEnd ?? wordEnd ?? end
            let page = String(text[indices[start]..<indices[cut]]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !page.isEmpty { pages.append(page) }
            start = cut
            while start < indices.count - 1 && text[indices[start]].isWhitespace { start += 1 }
        }
        return pages
    }
}
