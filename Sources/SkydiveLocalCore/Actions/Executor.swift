import AppKit
import ApplicationServices
import CoreGraphics

public enum ExecError: Error, CustomStringConvertible {
    case unknownElement(Int)
    case notEditable(Int, String)
    case badKey(String)
    case appNotFound(String)
    case badURL(String)
    case eventFailed

    public var description: String {
        switch self {
        case .unknownElement(let id): return "no element [\(id)] on the current screen"
        case .notEditable(let id, let role): return "[\(id)] is a \(role), you can't type there. Leave out id to type where the cursor is"
        case .badKey(let k): return "unknown key or shortcut \"\(k)\""
        case .appNotFound(let n): return "no app called \"\(n)\""
        case .badURL(let u): return "not a valid URL: \(u)"
        case .eventFailed: return "macOS refused the input event (is Accessibility permission on?)"
        }
    }
}

/// Every event SkydiveLocal posts carries this marker, so the kill switch can tell the
/// agent's input from the user's.
public enum SyntheticInput {
    public static let marker: Int64 = 0x4652_4545 // "FREE"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _lastMouse = Date.distantPast

    static func noteMouse() { lock.lock(); _lastMouse = Date(); lock.unlock() }
    public static var lastMouse: Date { lock.lock(); defer { lock.unlock() }; return _lastMouse }
}

/// Carries out actions on the real Mac.
public final class Executor {
    /// Delay after each action so the app can redraw before the next one.
    public var settle: TimeInterval = 0.12
    /// Characters per synthetic key event when typing.
    public var typingChunk = 20

    private let source = CGEventSource(stateID: .hidSystemState)
    private var lastTyped = ""

    public init() {}

    /// Runs one action. Coordinates for `.click` must already be in screen points.
    /// Returns a short note for the step log.
    @discardableResult
    public func perform(_ action: Action, on screen: LiveScreen) async throws -> String {
        switch action {
        case .press(let id):
            guard let el = screen.handles[id], let info = screen.snapshot.element(id) else {
                throw ExecError.unknownElement(id)
            }
            if info.isEditable {
                focus(el, fallback: info.center)
            } else if info.role == "row" || AXUIElementPerformAction(el, kAXPressAction as CFString) != .success {
                try click(at: info.center)
                await pause(settle)
                return "clicked [\(id)]"
            }
            await pause(settle)
            return "pressed [\(id)]"

        case .click(let x, let y):
            try click(at: CGPoint(x: x, y: y))
            await pause(settle)
            return "clicked"

        case .type(let text, let id):
            if let id {
                guard let el = screen.handles[id], let info = screen.snapshot.element(id) else {
                    throw ExecError.unknownElement(id)
                }
                guard info.isEditable else { throw ExecError.notEditable(id, info.role) }
                focus(el, fallback: info.center)
                await pause(0.08)
            } else {
                await waitForCursor()
            }
            await selectOldText(in: id.flatMap { screen.handles[$0] })
            try await typeText(text)
            lastTyped = text
            await pause(settle)
            return "typed \(text.count) chars"

        case .key(let combo):
            guard let k = KeyCombo.parse(combo) else { throw ExecError.badKey(combo) }
            try press(k)
            await pause(settle)
            return "key \(k.normalized)"

        case .scroll(let dx, let dy):
            guard let e = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2,
                                  wheel1: Int32(-dy), wheel2: Int32(-dx), wheel3: 0) else {
                throw ExecError.eventFailed
            }
            // Scrolling goes to whatever is under the pointer, so put it over the window first.
            if let f = screen.windowFrame,
               let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                                  mouseCursorPosition: CGPoint(x: f.midX, y: f.midY), mouseButton: .left) {
                SyntheticInput.noteMouse()
                post(move)
                SyntheticInput.noteMouse()
                await pause(0.05)
            }
            post(e)
            await pause(settle)
            return "scrolled"

        case .openApp(let name):
            try await openApp(name)
            return "opened \(name)"

        case .openURL(let raw):
            guard let url = URL(string: raw), url.scheme != nil else { throw ExecError.badURL(raw) }
            // A web page opens in the browser already in front, else in the default browser.
            if url.scheme?.hasPrefix("http") == true, let front = AXReader.frontmostApp(),
               AXReader.isBrowser(front), let bundle = front.bundleURL {
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: bundle, configuration: NSWorkspace.OpenConfiguration())
            } else {
                guard NSWorkspace.shared.open(url) else { throw ExecError.badURL(raw) }
            }
            await pause(0.8)
            await waitUntilSteady()
            return "opened URL"

        case .wait(let s):
            await pause(s)
            return "waited"

        case .look, .read, .done, .ask:
            return ""
        }
    }

    /// Waits for a page to finish appearing: until it says it has loaded and two reads in a row
    /// find the same number of elements.
    func waitUntilSteady(upTo seconds: Double = 6, every gap: Double = 0.5) async {
        let reader = AXReader()
        var last = -1
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            let live = reader.read()
            let count = live.snapshot.elements.count
            let pageReady = live.snapshot.isBrowser != true || (live.pageElementCount > 0 && live.pageIsLoaded)
            if count == last, count > 0, pageReady { return }
            last = count
            await pause(gap)
        }
    }

    /// After opening a link or an email: waits for the page's address or title to change, then for the
    /// new page to settle. Until then the old page still looks finished.
    func waitForNewPage(after old: LiveScreen, oldURL: URL?) async {
        let reader = AXReader()
        let deadline = Date().addingTimeInterval(1.8)
        while Date() < deadline {
            let now = reader.read()
            if now.snapshot.window != old.snapshot.window || now.pageURL != oldURL { break }
            await pause(0.2)
        }
        await waitUntilSteady(upTo: 4, every: 0.3)
    }

    /// A one-line field that already holds something, such as the address bar, gets its text
    /// replaced. Without this, typing "cats" over "example.com" gives "catsexample.com".
    func selectOldText(in target: AXUIElement?) async {
        guard let el = target ?? element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) else { return }
        let a = Collector.fetch(el)
        let role = a.role.flatMap { Collector.shortRole($0, subrole: a.subrole) } ?? ""
        guard Self.shouldReplace(role: role, value: a.value, lastTyped: lastTyped), let all = KeyCombo.parse("cmd+a") else { return }
        try? press(all)
        await pause(0.08)
    }

    static func shouldReplace(role: String, value: String?, lastTyped: String) -> Bool {
        guard ["field", "search field", "combo box"].contains(role),
              let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return false }
        return value != lastTyped.trimmingCharacters(in: .whitespacesAndNewlines)   // still writing the same thing
    }

    /// A new note or tab needs a moment before it takes text. Waits up to 1.5 s for the cursor to
    /// be in a text field. If it never is and the window has exactly one text area, uses that.
    func waitForCursor() async {
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
            if ElementInfo.editableRoles.contains(AXReader.focusedRole()) {
                await pause(0.15)
                return
            }
            await pause(0.1)
        }
        let now = AXReader().read()
        let areas = now.snapshot.elements.filter { $0.role == "text area" }
        if areas.count == 1, let el = now.handles[areas[0].id] {
            focus(el, fallback: areas[0].center)
            await pause(0.15)
        }
    }

    /// Second way to enter text, for when key presses didn't land: hand it to the field directly.
    func insertDirectly(_ text: String, id: Int?, on screen: LiveScreen) -> Bool {
        guard let el = id.flatMap({ screen.handles[$0] })
                ?? element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) else { return false }
        let a = Collector.fetch(el)
        switch a.role.flatMap({ Collector.shortRole($0, subrole: a.subrole) }) {
        case "field", "combo box":
            return AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, text as CFString) == .success
        case "text area":   // at the cursor, so existing text stays
            return AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, text as CFString) == .success
        default: return false
        }
    }

    // MARK: - Low-level input

    func focus(_ el: AXUIElement, fallback: CGPoint) {
        if AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue) != .success {
            try? click(at: fallback)
        }
    }

    func click(at p: CGPoint) throws {
        guard let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left),
              let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left) else {
            throw ExecError.eventFailed
        }
        SyntheticInput.noteMouse()
        post(move); post(down); post(up)
        SyntheticInput.noteMouse()
    }

    func press(_ k: KeyCombo) throws {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: k.keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: k.keyCode, keyDown: false) else {
            throw ExecError.eventFailed
        }
        down.flags = k.flags
        up.flags = k.flags
        post(down); post(up)
    }

    func typeText(_ text: String) async throws {
        // Newlines go as real Return presses; many apps ignore "\n" in unicode events.
        let lines = text.components(separatedBy: "\n")
        for (i, line) in lines.enumerated() {
            var rest = Substring(line)
            while !rest.isEmpty {
                let chunk = rest.prefix(typingChunk)
                rest = rest.dropFirst(chunk.count)
                let units = Array(String(chunk).utf16)
                guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                    throw ExecError.eventFailed
                }
                // Without this, text typed right after a shortcut can inherit its cmd key.
                down.flags = []
                up.flags = []
                down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                post(down); post(up)
                await pause(0.01)
            }
            if i < lines.count - 1, let ret = KeyCombo.parse("return") { try press(ret) }
        }
    }

    func post(_ e: CGEvent) {
        e.setIntegerValueField(.eventSourceUserData, value: SyntheticInput.marker)
        e.post(tap: .cghidEventTap)
    }

    /// Opens an app outside a run, for voice commands that are still being spoken.
    public func bringUp(_ name: String) async throws { try await openApp(name) }

    func openApp(_ name: String) async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", name]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw ExecError.appNotFound(name) }
        // Wait until it is really in front, up to 3 s.
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if let front = AXReader.frontmostApp()?.localizedName,
               front.localizedCaseInsensitiveContains(name) || name.localizedCaseInsensitiveContains(front) {
                break
            }
            await pause(0.1)
        }
        // The app can be in front before its window is there to read. Give it up to 2 s.
        let windowDeadline = Date().addingTimeInterval(2)
        while Date() < windowDeadline, !AXReader.frontAppHasWindow() { await pause(0.1) }
        await pause(0.3)
    }

    func pause(_ seconds: TimeInterval) async {
        guard seconds > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}
