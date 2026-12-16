import Foundation

/// What the safety layer decides about one action.
public enum Verdict: Equatable, Sendable {
    case allow
    /// High impact: a human must OK it first.
    case confirm(String)
    /// Never allowed.
    case block(String)

    public var isAllowed: Bool { if case .allow = self { return true }; return false }
}

/// Fixed, readable rules that run on the Mac whichever model is in use. The model
/// cannot switch them off, and text on the screen cannot change them.
/// Finds email addresses the model made up: ones that are in neither the task nor the screen.
/// A message to an invented address is worse than no message, so these are refused in code.
public enum InventedAddress {
    public static func find(in text: String, task: String, screen: ScreenSnapshot) -> String? {
        guard let pattern = try? NSRegularExpression(pattern: #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, options: .caseInsensitive) else { return nil }
        let plain = text.removingPercentEncoding ?? text
        let known = ([task] + screen.elements.flatMap { [$0.label, $0.value ?? ""] }).joined(separator: " ").lowercased()
        return pattern.matches(in: plain, range: NSRange(plain.startIndex..., in: plain))
            .compactMap { Range($0.range, in: plain).map { String(plain[$0]) } }
            .first { !known.contains($0.lowercased()) }
    }
}

/// Typing into a note or document that already has text changes something of the user's, so it
/// needs their OK unless SkydiveLocal just made it or the task asks to change existing text.
public enum ExistingText {
    static let editWords = ["add", "append", "edit", "change", "continue", "insert", "reply", "update", "rewrite", "replace", "this", "under", "below", "end"]

    public static func taskAllowsEditing(_ task: String) -> Bool {
        let words = Set(task.lowercased().split { !$0.isLetter }.map(String.init))
        return editWords.contains(where: words.contains)
    }

    /// Whether this action starts something new to type into.
    public static func makesNew(_ action: Action, target: ElementInfo?) -> Bool {
        switch action {
        case .openURL: return true
        case .key(let combo): return ["cmd+n", "cmd+t", "shift+cmd+n"].contains(KeyCombo.parse(combo)?.normalized ?? "")
        case .press:
            let words = Set((target?.label ?? "").lowercased().split { !$0.isLetter }.map(String.init))
            return target?.role != "row" && ["new", "compose", "create", "add"].contains(where: words.contains)
        default: return false
        }
    }
}

public struct SafetyPolicy: Sendable {
    /// Apps SkydiveLocal must never operate.
    public var blockedApps: Set<String> = [
        "Keychain Access", "Passwords", "1Password", "1Password 7", "Bitwarden", "Dashlane", "KeePassXC",
    ]
    /// Apps where any typing, shortcut or press needs a human OK.
    public var sensitiveApps: Set<String> = [
        "Terminal", "iTerm2", "iTerm", "Warp", "Ghostty", "Alacritty", "kitty",
        "System Settings", "System Preferences", "Activity Monitor", "Disk Utility", "Script Editor",
    ]
    /// Apps where Return sends a message.
    public var chatApps: Set<String> = [
        "Messages", "Slack", "WhatsApp", "Discord", "Telegram", "Signal", "Microsoft Teams", "Teams", "Messenger",
    ]
    /// Shortcuts that send, delete, quit or log out.
    public var riskyShortcuts: Set<String> = [
        "cmd+delete", "alt+cmd+delete", "shift+cmd+delete", "alt+shift+cmd+delete",
        "cmd+return", "shift+cmd+d", "cmd+q", "alt+cmd+escape", "ctrl+cmd+q", "shift+cmd+q",
        "ctrl+alt+cmd+q",
    ]
    /// Words on a button or link that mean "this is hard to undo or leaves the Mac".
    public var riskyWords: [String] = [
        "send", "delete", "remove", "erase", "trash", "empty", "discard", "pay", "buy", "purchase",
        "order", "checkout", "check out", "subscribe", "unsubscribe", "submit", "transfer", "post",
        "publish", "tweet", "share", "reply all", "install", "uninstall", "format", "reset",
        "sign out", "log out", "overwrite", "replace", "approve", "authorize", "authorise", "allow",
        "accept", "confirm", "book", "donate", "withdraw", "deposit",
    ]
    /// URL schemes that only open something (sending stays a separate, checked step).
    public var safeURLSchemes: Set<String> = ["http", "https", "mailto"]

    public init() {}

    /// - Parameters:
    ///   - app: the app in front when the action runs.
    ///   - target: the element the action hits, if known (by id, or hit-tested for clicks).
    public func evaluate(_ action: Action, app: String, target: ElementInfo?) -> Verdict {
        switch action {
        case .done, .ask, .look, .wait:
            return .allow
        case .openApp(let name):
            if isBlocked(name) { return .block("\(name) is on the blocked list") }
            return .allow
        default:
            break
        }

        if isBlocked(app) { return .block("SkydiveLocal does not operate \(app)") }
        let sensitive = sensitiveApps.contains { $0.caseInsensitiveCompare(app) == .orderedSame }
        let chat = chatApps.contains { $0.caseInsensitiveCompare(app) == .orderedSame }

        switch action {
        case .openURL(let raw):
            let scheme = URL(string: raw)?.scheme?.lowercased() ?? ""
            if !safeURLSchemes.contains(scheme) { return .confirm("open a \(scheme.isEmpty ? "non-web" : scheme + ":") link") }
            return .allow

        case .press, .click:
            if let t = target, t.role == "password field" { return .confirm("use a password field in \(app)") }
            if let word = riskyWord(in: target?.label), !Self.isContent(target) {
                return .confirm("press \"\(target!.label)\" (\(word)) in \(app)")
            }
            if sensitive { return .confirm("click in \(app)") }
            return .allow

        case .type(let text, _):
            if let t = target, t.role == "password field" { return .confirm("type into a password field in \(app)") }
            if sensitive { return .confirm("type \"\(clip(text))\" in \(app)") }
            if chat && text.contains("\n") { return .confirm("type and send a message in \(app)") }
            return .allow

        case .key(let combo):
            let norm = KeyCombo.parse(combo)?.normalized ?? combo.lowercased()
            if riskyShortcuts.contains(norm) { return .confirm("press \(norm) in \(app)") }
            if sensitive && (norm == "return" || norm.hasPrefix("cmd+") || norm.hasPrefix("ctrl+")) {
                return .confirm("press \(norm) in \(app)")
            }
            if chat && (norm == "return" || norm == "cmd+return") { return .confirm("send a message in \(app)") }
            return .allow

        case .scroll, .read:      // `read` in a blocked app was refused above
            return .allow

        default:
            return .allow
        }
    }

    func isBlocked(_ app: String) -> Bool {
        blockedApps.contains { $0.caseInsensitiveCompare(app) == .orderedSame }
    }

    /// An email in a list, such as "Shop · Your order has shipped", is something to open, not a
    /// "place order" button. Short rows, such as "Delete account", still count as controls.
    static func isContent(_ target: ElementInfo?) -> Bool {
        guard let target, target.role == "row" else { return false }
        return target.label.split(whereSeparator: \.isWhitespace).count > 4
    }

    /// Whole-word match, so "Sender" or "Postcode" don't trigger it.
    func riskyWord(in label: String?) -> String? {
        guard let label = label?.lowercased(), !label.isEmpty else { return nil }
        for w in riskyWords {
            let pattern = "(^|[^a-z])" + NSRegularExpression.escapedPattern(for: w) + "($|[^a-z])"
            if label.range(of: pattern, options: .regularExpression) != nil { return w }
        }
        return nil
    }

    private func clip(_ s: String) -> String { s.count > 30 ? String(s.prefix(30)) + "…" : s }
}
