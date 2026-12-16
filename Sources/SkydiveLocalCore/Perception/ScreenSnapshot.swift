import Foundation
import CoreGraphics

/// One element on screen, as SkydiveLocal shows it to the model.
public struct ElementInfo: Codable, Equatable, Sendable {
    public var id: Int
    public var role: String          // short role: button, field, text, link, checkbox, …
    public var label: String         // title / description / placeholder, whichever is set
    public var value: String?        // current value for fields, checkboxes, sliders
    public var frame: CGRect         // screen points, top-left origin
    public var enabled: Bool
    public var focused: Bool

    public init(id: Int, role: String, label: String, value: String? = nil,
                frame: CGRect, enabled: Bool = true, focused: Bool = false) {
        self.id = id; self.role = role; self.label = label; self.value = value
        self.frame = frame; self.enabled = enabled; self.focused = focused
    }

    public var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    /// Roles that can hold typed text.
    public static let editableRoles: Set<String> = ["field", "text area", "search field", "password field", "combo box"]
    public var isEditable: Bool { Self.editableRoles.contains(role) }

    /// True for elements the user can act on (as opposed to plain text for context).
    public var isActionable: Bool { role != "text" && role != "image" && role != "heading" }
}

/// What SkydiveLocal knows about the screen at one moment: the front app, its window and
/// a numbered list of elements. This is the "structure first" view sent to the model.
public struct ScreenSnapshot: Codable, Equatable, Sendable {
    public var app: String
    public var window: String
    public var elements: [ElementInfo]
    public var runningApps: [String]
    public var screenSize: CGSize
    /// Whether the front app opens web pages. Optional so older saved screens still load.
    public var isBrowser: Bool?

    public init(app: String, window: String, elements: [ElementInfo],
                runningApps: [String] = [], screenSize: CGSize = .zero, isBrowser: Bool? = nil) {
        self.isBrowser = isBrowser
        self.app = app; self.window = window; self.elements = elements
        self.runningApps = runningApps; self.screenSize = screenSize
    }

    public func element(_ id: Int) -> ElementInfo? { elements.first { $0.id == id } }

    public var actionableCount: Int { elements.filter(\.isActionable).count }

    /// Whether some typed text is visible in a field or a label (not counting search boxes).
    public func shows(_ text: String) -> Bool {
        let wanted = RepeatGuard.normalize(text)
        return elements.contains {
            $0.role != "search field" && RepeatGuard.normalize($0.label + " " + ($0.value ?? "")).contains(wanted)
        }
    }

    /// A copy that keeps the layout and control names but hides personal content: the text of
    /// notes, messages, rows and fields. For sharing a screen in a bug report.
    public func redacted() -> ScreenSnapshot {
        var s = self
        func hide(_ t: String) -> String { t.isEmpty ? "" : "(\(t.count) chars hidden)" }
        s.window = hide(window)
        s.runningApps = []
        let keepLabel: Set<String> = ["button", "menu button", "popup", "search field", "checkbox", "switch", "radio", "tab", "slider", "stepper"]
        for i in s.elements.indices {
            if !keepLabel.contains(s.elements[i].role) { s.elements[i].label = hide(s.elements[i].label) }
            s.elements[i].value = s.elements[i].value.map(hide)
        }
        return s
    }

    /// Compact text the model reads. One line per element:
    /// `[12] button "Send"`. Positions are left out: the model picks by number, and
    /// SkydiveLocal knows where each element is.
    public func render(maxValueLength: Int = 60, maxLength: Int = 14_000) -> String {
        var lines: [String] = []
        var plainText: [Int] = []      // lines that are only there for context
        lines.append("App: \(app)")
        if !window.isEmpty { lines.append("Window: \(Self.clip(window, 120))") }
        if !runningApps.isEmpty { lines.append("Running apps: \(runningApps.joined(separator: ", "))") }
        lines.append("Elements:")
        for e in elements {
            var line = "[\(e.id)] \(e.role)"
            if !e.label.isEmpty { line += " \"\(Self.clip(e.label, 80))\"" }
            if let v = e.value, !v.isEmpty { line += " = \"\(Self.clip(v, maxValueLength))\"" }
            if e.focused { line += " (focused)" }
            if !e.enabled { line += " (disabled)" }
            if !e.isActionable { plainText.append(lines.count) }
            lines.append(line)
        }
        // A busy web page can be longer than a local model can read. Plain text goes first, from
        // the bottom up, then whatever is lowest on the page.
        var size = lines.reduce(0) { $0 + $1.count + 1 }
        if size > maxLength {
            while size > maxLength, let i = plainText.popLast() { size -= lines[i].count + 1; lines.remove(at: i) }
            while size > maxLength, lines.count > 4 { size -= lines.removeLast().count + 1 }
            lines.append("(the screen has more than this: scroll to see the rest)")
        }
        if elements.isEmpty { lines.append("(no readable elements: this app may need a screenshot; use {\"type\":\"look\"})") }
        return lines.joined(separator: "\n")
    }

    static func clip(_ s: String, _ n: Int) -> String {
        let flat = Secrets.mask(s).replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\"", with: "'")
        return flat.count > n ? String(flat.prefix(n)) + "…" : flat
    }
}
