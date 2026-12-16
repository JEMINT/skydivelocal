import AppKit
import ApplicationServices

/// A snapshot plus live handles to the real elements, so the executor can press
/// element 12 directly. Handles are only valid for this snapshot.
public final class LiveScreen {
    public let snapshot: ScreenSnapshot
    let handles: [Int: AXUIElement]
    let appElement: AXUIElement?
    /// False when the front app is running without any window open.
    let hasWindow: Bool
    /// Where the window that was read is on screen.
    public internal(set) var windowFrame: CGRect?

    init(snapshot: ScreenSnapshot, handles: [Int: AXUIElement], appElement: AXUIElement?, hasWindow: Bool) {
        self.hasWindow = hasWindow
        self.snapshot = snapshot
        self.handles = handles
        self.appElement = appElement
    }
}

/// Reads the front app's accessibility tree and turns it into a numbered element list.
/// This is SkydiveLocal's fast path: text instead of pixels.
public final class AXReader {
    public struct Options {
        public var maxElements = 220
        public var maxVisited = 4000
        public var maxDepth = 40
        public var includeText = true
        public var timeoutSeconds: Float = 0.4
        public init() {}
    }

    public var options: Options

    public init(options: Options = Options()) { self.options = options }

    public static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the macOS prompt that sends the user to Privacy & Security > Accessibility.
    @discardableResult
    public static func requestTrust() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// The app that has keyboard focus right now. Uses the accessibility system-wide
    /// element, which is always current (NSWorkspace can lag in a CLI without a run loop).
    public static func frontmostApp() -> NSRunningApplication? {
        let system = AXUIElementCreateSystemWide()
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &value) == .success,
           let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            var pid: pid_t = 0
            if AXUIElementGetPid(value as! AXUIElement, &pid) == .success,
               let app = NSRunningApplication(processIdentifier: pid) {
                return app
            }
        }
        return NSWorkspace.shared.frontmostApplication
    }

    /// `app` reads a running app that isn't in front (for `skydivelocal screen --app`).
    public func read(app: NSRunningApplication? = nil) -> LiveScreen {
        let screenSize = NSScreen.screens.first?.frame.size ?? .zero
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.localizedName)

        guard let front = app ?? Self.frontmostApp() else {
            return LiveScreen(snapshot: ScreenSnapshot(app: "(none)", window: "", elements: [],
                                                       runningApps: running, screenSize: screenSize),
                              handles: [:], appElement: nil, hasWindow: false)
        }
        let appEl = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, options.timeoutSeconds)
        // Chromium and Electron apps only expose their tree when asked.
        AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        var roots: [AXUIElement] = []
        var windowTitle = ""
        if let win = element(appEl, kAXFocusedWindowAttribute) {
            roots.append(win)
            windowTitle = string(win, kAXTitleAttribute) ?? ""
        } else if let wins = elements(appEl, kAXWindowsAttribute), let first = wins.first {
            roots.append(first)
            windowTitle = string(first, kAXTitleAttribute) ?? ""
        }

        var collector = Collector(options: options, screenBounds: Self.allScreensBounds())
        for root in roots { collector.walk(root, depth: 0) }
        // A long list (hundreds of notes, say) can fill the element limit before the walk
        // reaches the field being edited, so always include the field with the cursor.
        if let focused = element(appEl, kAXFocusedUIElementAttribute) { collector.includeFocused(focused) }

        let snapshot = ScreenSnapshot(app: front.localizedName ?? "?", window: windowTitle,
                                      elements: collector.infos, runningApps: running,
                                      screenSize: screenSize, isBrowser: Self.isBrowser(front))
        let live = LiveScreen(snapshot: snapshot, handles: collector.handles, appElement: appEl,
                              hasWindow: !roots.isEmpty)
        if let root = roots.first {
            let a = Collector.fetch(root)
            if let p = a.position, let s = a.size { live.windowFrame = CGRect(origin: p, size: s) }
        }
        return live
    }

    /// The element under a screen point, used to name the target of a coordinate click
    /// so the safety rules can still see "Send".
    public static func elementLabel(at point: CGPoint) -> (role: String, label: String)? {
        let system = AXUIElementCreateSystemWide()
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              let hit else { return nil }
        let attrs = Collector.fetch(hit)
        let role = Collector.shortRole(attrs.role ?? "", subrole: attrs.subrole)
        return (role ?? "element", attrs.label)
    }

    /// True for any app macOS lists as able to open web links.
    static func isBrowser(_ app: NSRunningApplication) -> Bool {
        guard let here = app.bundleURL?.standardizedFileURL, let web = URL(string: "https://example.com") else { return false }
        return NSWorkspace.shared.urlsForApplications(toOpen: web).contains { $0.standardizedFileURL == here }
    }

    /// Whether the front app has a window to read yet.
    static func frontAppHasWindow() -> Bool {
        guard let front = frontmostApp() else { return false }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.4)
        return element(app, kAXFocusedWindowAttribute) != nil || elements(app, kAXWindowsAttribute)?.isEmpty == false
    }

    /// Reads back the field with the cursor to see whether typed text is there.
    /// Password fields are never judged.
    static func checkTyped(_ text: String, target: AXUIElement? = nil, searchAllowed: Bool) -> TypingCheck {
        if let target, judge(text, in: target, searchAllowed: searchAllowed) == .present { return .present }
        guard let field = element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) else { return .unknown }
        return judge(text, in: field, searchAllowed: searchAllowed)
    }

    /// Whether the place about to be typed into is a text area that already has text in it.
    static func textAreaHasText(_ target: AXUIElement?) -> Bool {
        guard let el = target ?? element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) else { return false }
        let a = Collector.fetch(el)
        return a.role == "AXTextArea" && !(a.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// What the cursor is on, e.g. "button", for the log when typing goes astray.
    static func focusedRole() -> String {
        guard let field = element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) else { return "nothing" }
        let a = Collector.fetch(field)
        return a.role.flatMap { Collector.shortRole($0, subrole: a.subrole) } ?? a.role ?? "nothing"
    }

    private static func judge(_ text: String, in field: AXUIElement, searchAllowed: Bool) -> TypingCheck {
        let a = Collector.fetch(field)
        return TypingCheck.judge(text: text, rawRole: a.role,
                                 role: a.role.flatMap { Collector.shortRole($0, subrole: a.subrole) },
                                 value: a.value, searchAllowed: searchAllowed)
    }

    static func allScreensBounds() -> CGRect {
        // Accessibility uses top-left origin coordinates; NSScreen uses bottom-left.
        guard let main = NSScreen.screens.first else { return .infinite }
        var union = CGRect.null
        for s in NSScreen.screens {
            let f = s.frame
            union = union.union(CGRect(x: f.minX, y: main.frame.maxY - f.maxY, width: f.width, height: f.height))
        }
        return union
    }
}

// MARK: - Tree walk

struct FetchedAttributes {
    var role: String?
    var subrole: String?
    var title: String?
    var desc: String?
    var value: String?
    var placeholder: String?
    var help: String?
    var enabled: Bool = true
    var focused: Bool = false
    var position: CGPoint?
    var size: CGSize?
    var children: [AXUIElement] = []

    var label: String {
        for s in [title, desc, placeholder, help] {
            if let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return s }
        }
        return ""
    }
}

struct Collector {
    let options: AXReader.Options
    let screenBounds: CGRect
    var infos: [ElementInfo] = []
    var handles: [Int: AXUIElement] = [:]
    var visited = 0

    init(options: AXReader.Options, screenBounds: CGRect) {
        self.options = options
        self.screenBounds = screenBounds
    }

    static let attributeNames: [String] = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        kAXValueAttribute, "AXPlaceholderValue", kAXHelpAttribute, kAXEnabledAttribute,
        kAXFocusedAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
    ]

    /// One IPC round trip for all attributes of an element, instead of one per attribute.
    static func fetch(_ el: AXUIElement) -> FetchedAttributes {
        var out = FetchedAttributes()
        var raw: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(el, attributeNames as CFArray,
                                                         AXCopyMultipleAttributeOptions(rawValue: 0), &raw)
        guard err == .success, let values = raw as? [AnyObject], values.count == attributeNames.count else {
            return out
        }
        func str(_ i: Int) -> String? {
            let v = values[i]
            if let s = v as? String { return s }
            if let n = v as? NSNumber, i == 4 { return n.stringValue }
            return nil
        }
        out.role = str(0)
        out.subrole = str(1)
        out.title = str(2)
        out.desc = str(3)
        out.value = str(4)
        out.placeholder = str(5)
        out.help = str(6)
        if let b = values[7] as? Bool { out.enabled = b }
        if let b = values[8] as? Bool { out.focused = b }
        out.position = axPoint(values[9])
        out.size = axSize(values[10])
        if let kids = values[11] as? [AnyObject] {
            out.children = kids.compactMap { k in
                CFGetTypeID(k) == AXUIElementGetTypeID() ? (k as! AXUIElement) : nil
            }
        }
        return out
    }

    static func axPoint(_ obj: AnyObject) -> CGPoint? {
        guard CFGetTypeID(obj) == AXValueGetTypeID() else { return nil }
        let v = obj as! AXValue
        var p = CGPoint.zero
        return AXValueGetType(v) == .cgPoint && AXValueGetValue(v, .cgPoint, &p) ? p : nil
    }

    static func axSize(_ obj: AnyObject) -> CGSize? {
        guard CFGetTypeID(obj) == AXValueGetTypeID() else { return nil }
        let v = obj as! AXValue
        var s = CGSize.zero
        return AXValueGetType(v) == .cgSize && AXValueGetValue(v, .cgSize, &s) ? s : nil
    }

    /// Maps macOS roles to the short names the model sees. nil = structural, skip it
    /// but keep walking its children.
    static func shortRole(_ role: String, subrole: String?) -> String? {
        switch role {
        case "AXButton", "AXDisclosureTriangle": return "button"
        case "AXTextField":
            if subrole == "AXSecureTextField" { return "password field" }
            if subrole == "AXSearchField" { return "search field" }
            return "field"
        case "AXTextArea": return "text area"
        case "AXCheckBox": return subrole == "AXSwitch" ? "switch" : "checkbox"
        case "AXRadioButton": return subrole == "AXTabButton" ? "tab" : "radio"
        case "AXPopUpButton": return "popup"
        case "AXComboBox": return "combo box"
        case "AXMenuButton": return "menu button"
        case "AXMenuItem": return "menu item"
        case "AXMenuBarItem": return "menu"
        case "AXLink": return "link"
        case "AXSlider": return "slider"
        case "AXIncrementor": return "stepper"
        case "AXStaticText": return "text"
        case "AXHeading": return "heading"
        case "AXImage": return "image"
        case "AXCell", "AXRow": return "row"
        default: return nil
        }
    }

    /// Inside a table or list row, the row's own line already carries its text, so only
    /// controls are listed. This cuts a notes or mail list to a third of its length.
    mutating func walk(_ el: AXUIElement, depth: Int, inRow: Bool = false) {
        guard depth <= options.maxDepth, visited < options.maxVisited,
              infos.count < options.maxElements else { return }
        visited += 1
        let a = Self.fetch(el)

        if let role = a.role, let short = Self.shortRole(role, subrole: a.subrole),
           let pos = a.position, let size = a.size, size.width > 1, size.height > 1 {
            let frame = CGRect(origin: pos, size: size)
            if frame.intersects(screenBounds) {
                var label = a.label
                var value: String? = (short == "password field") ? nil : a.value
                if short == "text" || short == "heading" {
                    // Static text keeps its words in the value; show them as the label.
                    if label.isEmpty { label = a.value ?? "" }
                    value = nil
                }
                if label.isEmpty, short == "row", !inRow {
                    label = Self.rowText(a.children)
                } else if label.isEmpty, ["button", "menu button", "popup", "link"].contains(short) {
                    label = Self.firstChildText(a.children)
                }
                let keep: Bool
                switch short {
                case "text", "heading": keep = options.includeText && !label.isEmpty && !inRow
                case "image", "row": keep = !label.isEmpty && !inRow
                default: keep = true
                }
                if keep {
                    let id = infos.count + 1
                    infos.append(ElementInfo(id: id, role: short, label: label, value: value,
                                             frame: frame, enabled: a.enabled, focused: a.focused))
                    handles[id] = el
                }
            }
        }
        let nowInRow = inRow || a.role == "AXRow" || a.role == "AXCell"
        for child in a.children { walk(child, depth: depth + 1, inRow: nowInRow) }
    }

    /// Adds the focused element if the walk missed it, or marks it focused if it didn't.
    mutating func includeFocused(_ el: AXUIElement) {
        if let id = handles.first(where: { CFEqual($0.value, el) })?.key {
            if let i = infos.firstIndex(where: { $0.id == id }) { infos[i].focused = true }
            return
        }
        let a = Self.fetch(el)
        guard let role = a.role, let short = Self.shortRole(role, subrole: a.subrole),
              let pos = a.position, let size = a.size else { return }
        let id = infos.count + 1
        infos.append(ElementInfo(id: id, role: short, label: a.label,
                                 value: short == "password field" ? nil : a.value,
                                 frame: CGRect(origin: pos, size: size), enabled: a.enabled, focused: true))
        handles[id] = el
    }

    /// The first few pieces of text anywhere inside a row, e.g. "Shopping · Tuesday".
    static func rowText(_ children: [AXUIElement]) -> String {
        var found: [String] = []
        var queue = children
        var looked = 0
        while !queue.isEmpty, found.count < 2, looked < 12 {
            let a = fetch(queue.removeFirst())
            looked += 1
            let text = a.role == "AXStaticText" ? (a.value ?? a.title ?? "") : (a.role == "AXTextField" ? a.value ?? "" : "")
            if !text.isEmpty, !found.contains(text) { found.append(text) }
            queue.insert(contentsOf: a.children, at: 0)
        }
        return found.joined(separator: " · ")
    }

    static func firstChildText(_ children: [AXUIElement]) -> String {
        for c in children.prefix(4) {
            let a = fetch(c)
            if a.role == "AXStaticText", let v = a.value ?? a.title, !v.isEmpty { return v }
            if !a.label.isEmpty { return a.label }
        }
        return ""
    }
}

// MARK: - Small attribute helpers

func element(_ el: AXUIElement, _ name: String) -> AXUIElement? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success, let v,
          CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
}

func elements(_ el: AXUIElement, _ name: String) -> [AXUIElement]? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success,
          let list = v as? [AnyObject] else { return nil }
    return list.compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
}

func string(_ el: AXUIElement, _ name: String) -> String? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
    return v as? String
}
