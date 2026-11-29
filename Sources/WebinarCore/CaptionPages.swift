import Foundation
import NaturalLanguage

/// Preserve each translation in history while preparing shorter passages for video and voice.
public enum CaptionPages {
    public static func split(_ text: String) -> [String] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var wordEnds = Set<String.Index>()
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            wordEnds.insert(range.upperBound)
            return true
        }
        let hardLimit = 106 // A full-width character counts as two columns.
        let minimum = 38
        let breaks = "。！？!?；;、，,：:」』）”"
        let sentences = "。！？!?"
        let indices = Array(text.indices) + [text.endIndex]
        var prefix = [0]
        for character in text { prefix.append(prefix.last! + (character.isASCII ? 1 : 2)) }
        var pages: [String] = []
        var start = 0
        while start < indices.count - 1 {
            let remaining = prefix.last! - prefix[start]
            if remaining <= hardLimit {
                pages.append(String(text[indices[start]...]))
                break
            }
            // Avoid a tiny last page by balancing the last two when possible.
            let limit = remaining - hardLimit < minimum ? (remaining + minimum) / 2 : hardLimit
            var end = start + 1
            while end + 1 < indices.count && prefix[end + 1] - prefix[start] <= limit { end += 1 }
            var preferred: Int?
            var best = Int.min
            for boundary in (start + 1)...end {
                let width = prefix[boundary] - prefix[start]
                guard width >= minimum else { continue }
                let previous = text[indices[boundary - 1]]
                let next = text[indices[boundary]]
                guard !breaks.contains(next) else { continue }
                let quality = sentences.contains(previous) ? 42 : breaks.contains(previous) ? 31
                    : previous.isWhitespace ? 20 : wordEnds.contains(indices[boundary]) ? 12 : 0
                let score = width + quality
                if score >= best { preferred = boundary; best = score }
            }
            let cut = preferred ?? end
            let page = String(text[indices[start]..<indices[cut]]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !page.isEmpty { pages.append(page) }
            start = cut
            while start < indices.count - 1 && text[indices[start]].isWhitespace { start += 1 }
        }
        return pages
    }
}
