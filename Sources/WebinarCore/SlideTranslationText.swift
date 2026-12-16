import Foundation

public enum SlideTranslationText {
    public static func correctAI(_ text: String, technicalSlide: Bool) -> String {
        let explicit = text.replacingOccurrences(
            of: #"\bAl(?=\s+(?i:(?:governance|tools?|agents?|actions?|models?|systems?|usage|adoption|workflows?|assistants?|automation)\b|bypass(?:ed|es)?\b))"#,
            with: "AI", options: .regularExpression)
        guard technicalSlide else { return explicit }
        return explicit.replacingOccurrences(
            of: #"\bAl(?=\s+(?i:has\s+(?:made\s+it\s+possible|upended|transformed)|can\s+bypass)\b)"#,
            with: "AI", options: .regularExpression)
    }

    public static let terminology = [
        GlossaryTerm(source: "AI", target: "AI"),
        GlossaryTerm(source: "operationalized AI governance", target: "AIガバナンスの実運用"),
        GlossaryTerm(source: "inline redaction", target: "処理中の機密情報のマスキング"),
        GlossaryTerm(source: "graduated decisions", target: "段階に応じた判断"),
        GlossaryTerm(source: "redaction", target: "機密情報のマスキング"),
        GlossaryTerm(source: "enforcement", target: "ルールの適用"),
        GlossaryTerm(source: "parameter-level constraints", target: "パラメータごとの制約"),
        GlossaryTerm(source: "mapped to", target: "対応付ける")
    ]

    public static func context(heading: String, adjacent: [String], speech: String) -> String {
        var context = "Webinar slide. Translate the selected text in concise, natural Japanese. The surrounding text is context only. Preserve the rule, action, and subject."
        if !heading.isEmpty { context += "\nSlide heading: " + String(heading.prefix(230)) }
        if !adjacent.isEmpty { context += "\nText in the same card: " + String(adjacent.joined(separator: " ").prefix(360)) }
        if !speech.isEmpty { context += "\nSpeaker near this slide: " + String(speech.prefix(520)) }
        return context
    }
}
