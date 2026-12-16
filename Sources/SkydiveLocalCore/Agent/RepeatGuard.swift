import Foundation

/// Stops the same text being typed twice. Small models sometimes type again when they
/// can't see that the first time worked, and telling them not to is not enough, so this
/// is enforced in code.
///
/// Repeats inside one batch are left alone (the model planned them together), and so are
/// very short texts (calculator digits) and the same text going into a different empty field.
public struct RepeatGuard {
    /// Repeated attempts allowed before the run ends.
    public static let maxAttempts = 2
    static let minLength = 3

    private var typed: [String: Set<String>] = [:]   // text → labels of the fields it went into
    public private(set) var attempts = 0

    public init() {}

    static func normalize(_ s: String) -> String {
        s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Call after the batch has run, once for each text typed.
    public mutating func record(_ text: String, into target: ElementInfo?) {
        typed[Self.normalize(text), default: []].insert(target?.label ?? "")
    }

    func isRepeat(_ text: String, into target: ElementInfo?) -> Bool {
        let t = Self.normalize(text)
        guard t.count >= Self.minLength, let places = typed[t] else { return false }
        if let target, ["field", "text area", "combo box"].contains(target.role),
           !target.label.isEmpty, !places.contains(target.label), !places.contains(""),
           (target.value ?? "").isEmpty {
            return false
        }
        return true
    }

    /// Removes repeated typing from a batch, with the steps that only led up to it
    /// (such as cmd+n for another new note). Returns the text that was held back, if any.
    public mutating func filter(_ actions: [Action], on screen: ScreenSnapshot) -> (actions: [Action], heldBack: String?) {
        var kept: [Action] = []
        var heldBack: String?
        for a in actions {
            guard case .type(let text, let id) = a, isRepeat(text, into: id.flatMap(screen.element)) else {
                kept.append(a)
                continue
            }
            heldBack = text
            while let last = kept.last, Self.isSetup(last) { kept.removeLast() }
        }
        if heldBack != nil { attempts += 1 }
        return (kept, heldBack)
    }

    private static func isSetup(_ a: Action) -> Bool {
        switch a {
        case .press, .click, .key, .wait, .openApp, .scroll: return true
        default: return false
        }
    }
}
