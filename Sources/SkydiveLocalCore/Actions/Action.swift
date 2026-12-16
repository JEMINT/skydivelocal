import Foundation

/// One thing SkydiveLocal can do to the Mac. The model writes these as JSON objects
/// with a `type` field; see `ActionParser` and the action list in `Prompts`.
public enum Action: Equatable, Sendable {
    /// Press an on-screen element by its number in the screen list (no cursor move).
    case press(id: Int)
    /// Click a point. Coordinates are in screenshot pixels when a screenshot was sent,
    /// otherwise in screen points.
    case click(x: Double, y: Double)
    /// Type text, optionally into element `id` (focused first).
    case type(text: String, id: Int?)
    /// A key or shortcut, e.g. "return", "cmd+n", "cmd+shift+t".
    case key(combo: String)
    /// Scroll by lines; positive dy scrolls down.
    case scroll(dx: Int, dy: Int)
    /// Open or bring an app to the front by name.
    case openApp(name: String)
    /// Open a URL: web pages, or `mailto:` to start an email in one step.
    case openURL(url: String)
    /// Wait for the app to catch up.
    case wait(seconds: Double)
    /// Ask for a screenshot on the next step (vision fallback).
    case look
    /// Read the words of the whole page or document, to answer a question about it.
    case read
    /// The task is finished.
    case done(summary: String)
    /// SkydiveLocal needs the user to answer something before it can go on.
    case ask(question: String)

    public var kind: String {
        switch self {
        case .press: return "press"
        case .click: return "click"
        case .type: return "type"
        case .key: return "key"
        case .scroll: return "scroll"
        case .openApp: return "open_app"
        case .openURL: return "open_url"
        case .wait: return "wait"
        case .look: return "look"
        case .read: return "read"
        case .done: return "done"
        case .ask: return "ask"
        }
    }

    /// Actions after which old element numbers are likely stale, so the batch stops
    /// and SkydiveLocal looks at the screen again.
    public var changesScreenALot: Bool {
        switch self {
        case .openApp, .openURL, .look, .read: return true
        default: return false
        }
    }

    /// Short human-readable form for the live log.
    public var summary: String {
        switch self {
        case .press(let id): return "press [\(id)]"
        case .click(let x, let y): return "click (\(Int(x)),\(Int(y)))"
        case .type(let text, let id):
            // One line: a list typed over several lines must not break up the history or the log.
            let flat = text.split(whereSeparator: \.isNewline).joined(separator: " / ")
            let shown = flat.count > 40 ? String(flat.prefix(40)) + "…" : flat
            return id.map { "type \"\(shown)\" into [\($0)]" } ?? "type \"\(shown)\""
        case .key(let combo): return "key \(combo)"
        case .scroll(let dx, let dy): return "scroll \(dx),\(dy)"
        case .openApp(let name): return "open app \(name)"
        case .openURL(let url): return "open \(url)"
        case .wait(let s): return "wait \(s)s"
        case .look: return "look at screen"
        case .read: return "read the page"
        case .done(let s): return "done: \(s)"
        case .ask(let q): return "ask: \(q)"
        }
    }
}

public extension Action {
    /// The summary with the element's name instead of its number. Numbers change every turn, so
    /// "press [16]" means nothing to the model one step later; "press button "Compose"" does.
    func summary(naming target: ElementInfo?) -> String {
        guard let target, target.id != 0 else { return summary }
        let name = target.label.isEmpty ? "the \(target.role)" : "\(target.role) \"\(ScreenSnapshot.clip(target.label, 40))\""
        switch self {
        case .press: return "press \(name)"
        case .type(let text, .some): return Action.type(text: text, id: nil).summary + " into \(name)"
        default: return summary
        }
    }
}

/// What the model returns for one step: a short reason and a batch of actions.
public struct Plan: Equatable, Sendable {
    public var thought: String
    public var actions: [Action]

    public init(thought: String, actions: [Action]) {
        self.thought = thought
        self.actions = actions
    }
}
