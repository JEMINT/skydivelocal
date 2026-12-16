import Foundation
import CoreGraphics

/// Hides access tokens and keys that happen to be on screen. The model never needs them to
/// pick a button, and in cloud mode they would leave the Mac.
public enum Secrets {
    private static let tokens = try! NSRegularExpression(pattern: [
        #"xox[a-z]-[A-Za-z0-9-]{8,}"#,                         // Slack
        #"\bsk-[A-Za-z0-9_-]{16,}"#,                           // OpenAI, Anthropic
        #"\bgh[pousr]_[A-Za-z0-9]{20,}"#, #"github_pat_[A-Za-z0-9_]{20,}"#,
        #"\bAKIA[0-9A-Z]{16}\b"#,                              // AWS
        #"\bAIza[0-9A-Za-z_-]{30,}"#,                          // Google
        #"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"#,       // JWT
        #"hooks\.slack\.com/services/\S+"#,
        #"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*"#,
    ].joined(separator: "|"))
    private static let emails = try! NSRegularExpression(pattern: #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, options: .caseInsensitive)

    public static func mask(_ s: String) -> String {
        guard s.count >= 12 else { return s }
        return tokens.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "(secret hidden)")
    }
    static func hasToken(_ s: String) -> Bool { tokens.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    static func hasEmail(_ s: String) -> Bool { emails.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

    /// What on this screen shouldn't be in a public recording, and where it is. Never repeats the
    /// text itself. `window` leaves out items scrolled out of sight.
    public static func problemsForRecording(_ screen: ScreenSnapshot, window: CGRect? = nil) -> [String] {
        let visible = screen.elements.filter { window == nil || $0.frame.intersects(window!) }
        let rows = visible.filter { $0.role == "row" }
        return visible.compactMap { e in
            let text = e.label + " " + (e.value ?? "")
            let what = hasToken(text) ? "an access token or key" : (hasEmail(text) ? "an email address" : nil)
            guard let what else { return nil }
            let place: String
            if let i = rows.firstIndex(where: { $0.id == e.id }) { place = "item \(i + 1) in the list on the left" }
            else if e.role == "text area" { place = "the note or document that is open" }
            else { place = "a \(e.role)" }
            return "Looks like \(what): \(place)"
        }
    }
}
