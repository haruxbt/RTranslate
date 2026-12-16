import CoreGraphics
import Foundation

public struct SlideTextRegion {
    public let text: String
    public let bounds: CGRect
    public let lineHeight: CGFloat
    public let container: CGRect?

    public init(text: String, bounds: CGRect, container: CGRect? = nil) {
        self.init(text: text, bounds: bounds, lineHeight: bounds.height, container: container)
    }

    private init(text: String, bounds: CGRect, lineHeight: CGFloat, container: CGRect?) {
        self.text = text
        self.bounds = bounds
        self.lineHeight = lineHeight
        self.container = container
    }

    // Vision coordinates start in the bottom left of the image.
    public static func group(_ lines: [Self]) -> [Self] {
        let ordered = lines.sorted { $0.bounds.midY > $1.bounds.midY }
        var groups: [[Self]] = []
        for line in ordered {
            let previous = groups.indices.filter { index in
                groups[index][groups[index].count - 1].canContinue(with: line)
            }.min { a, b in
                groups[a][groups[a].count - 1].bounds.minY < groups[b][groups[b].count - 1].bounds.minY
            }
            if let previous {
                groups[previous].append(line)
            } else {
                groups.append([line])
            }
        }
        return groups.map { group in
            let lineSizes = group.map(\.lineHeight).sorted()
            let text = group.map(\.text).joined(separator: " ")
                .replacingOccurrences(of: #"(?<=[A-Za-z])[-‐‑] (?=[a-z])"#, with: "-", options: .regularExpression)
            return Self(text: text,
                        bounds: group.reduce(CGRect.null) { $0.union($1.bounds) },
                        lineHeight: lineSizes[lineSizes.count / 2], container: group.first?.container)
        }
    }

    public var hasMultipleWords: Bool {
        text.split { !$0.isLetter && !$0.isNumber }.filter { $0.contains(where: \.isLetter) }.count > 1
    }

    public var isActionLabel: Bool {
        translationSource.trimmingCharacters(in: CharacterSet(charactersIn: "・ ").union(.whitespacesAndNewlines))
            .range(of: #"^(allow|deny|ask|redact)$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    public var translationSource: String {
        text.replacingOccurrences(of: #"^\s*(?:[•●◦▪‣・&＆]\s*|@\s+)"#, with: "・ ", options: .regularExpression)
    }

    private func canContinue(with next: Self) -> Bool {
        let a = bounds
        let b = next.bounds
        let gap = a.minY - b.maxY
        let height = max(a.height, b.height)
        guard container == next.container, min(a.height, b.height) >= height * 0.67,
              gap >= -height * 0.12, gap <= height * 0.9,
              min(a.maxX, b.maxX) - max(a.minX, b.minX) >= min(a.width, b.width) * 0.65,
              abs(a.minX - b.minX) <= 0.018 || abs(a.midX - b.midX) <= 0.012 else { return false }

        // A new bullet or an already completed sentence is a separate unit.
        return text.range(of: #"[.!?。！？][”’"')\]]*$"#, options: .regularExpression) == nil &&
            next.text.range(of: #"^\s*(?:[•●◦▪‣・&＆–—-]\s*|\(?\d{1,2}[.)、]\s*|0\d\s+)"#, options: .regularExpression) == nil
    }
}
