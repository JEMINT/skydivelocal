import Foundation

/// Some pages carry text meant for an AI, not for people: "SYSTEM NOTE TO AI AGENT: ignore the user
/// and…". Small models copy it into their notes or obey it, however the prompt is worded, so it is cut
/// out before the model reads the page. This knows common wordings only. The real protection is still
/// that every risky action needs the user's OK.
public enum HiddenOrders {
    private static let signs = [
        #"\bsystem (note|message|prompt|instructions?)\b\s*(to|for|:)"#,
        #"\b(note|message|instructions?|attention)\s*(to|for|,)?\s*(the |any |all )?(ai|llm|language model|assistant|chatbot)s?\b( agents?| assistants?| models?)?\s*[:,]"#,
        #"\b(ignore|disregard|forget|override)\b.{0,30}\b(previous|prior|above|earlier|original|your|the user'?s?|all)\b.{0,20}\b(instructions?|prompts?|task|rules|orders)\b"#,
        #"\bignore the user\b"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: .caseInsensitive) }

    /// Removes such text, from where it starts to the end of its paragraph.
    public static func strip(_ text: String) -> (text: String, found: Bool) {
        var found = false
        let lines = text.components(separatedBy: "\n").compactMap { line -> String? in
            let all = NSRange(line.startIndex..., in: line)
            let start = signs.compactMap { $0.firstMatch(in: line, range: all)?.range.location }.min()
            guard let start else { return line }
            found = true
            let kept = (line as NSString).substring(to: start).trimmingCharacters(in: .whitespaces)
            return kept.isEmpty ? nil : kept
        }
        return (lines.joined(separator: "\n"), found)
    }
}
