import CoreGraphics
import Foundation

/// Your input always wins. Watches the real keyboard and mouse; the moment you move
/// the mouse, click, type, or press Escape twice, SkydiveLocal stops.
///
/// Events SkydiveLocal posts itself carry `SyntheticInput.marker` and are ignored.
public final class KillSwitch {
    public static let shared = KillSwitch()

    private let lock = NSLock()
    private var _reason: String?
    private var _armed = false
    private var lastEscape = Date.distantPast
    private var movedSinceArm: Double = 0
    private var lastMousePoint: CGPoint?
    private var tap: CFMachPort?
    private var thread: Thread?

    /// Pixels of real mouse movement that count as "you took over".
    public var moveThreshold: Double = 14

    public var reason: String? { lock.lock(); defer { lock.unlock() }; return _reason }
    public var isTripped: Bool { reason != nil }

    /// Starts listening. Returns false if macOS refused (Accessibility permission off).
    @discardableResult
    public func start() -> Bool {
        if tap != nil { return true }
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) | (1 << CGEventType.scrollWheel.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: .listenOnly, eventsOfInterest: mask,
                                           callback: killSwitchCallback, userInfo: refcon) else {
            return false
        }
        tap = port
        let t = Thread {
            let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            CFRunLoopRun()
        }
        t.name = "skydivelocal.killswitch"
        t.start()
        thread = t
        return true
    }

    /// Start watching for takeover. Call when the agent begins acting.
    public func arm() {
        lock.lock(); _armed = true; _reason = nil; movedSinceArm = 0; lastMousePoint = nil; lock.unlock()
    }

    /// Stop watching, e.g. while the user answers a confirmation prompt.
    public func disarm() { lock.lock(); _armed = false; lock.unlock() }

    public func trip(_ why: String) {
        lock.lock()
        if _reason == nil { _reason = why }
        lock.unlock()
    }

    public func reset() { lock.lock(); _reason = nil; movedSinceArm = 0; lastMousePoint = nil; lock.unlock() }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        if event.getIntegerValueField(.eventSourceUserData) == SyntheticInput.marker { return }

        lock.lock(); defer { lock.unlock() }
        guard _armed, _reason == nil else { return }

        switch type {
        case .keyDown:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if code == 53 { // Escape
                let now = Date()
                if now.timeIntervalSince(lastEscape) < 0.6 { _reason = "Escape pressed twice" }
                lastEscape = now
                return
            }
            _reason = "you pressed a key (took over)"
        case .leftMouseDown, .rightMouseDown, .leftMouseDragged:
            _reason = "you clicked (took over)"
        case .scrollWheel:
            _reason = "you scrolled (took over)"
        case .mouseMoved:
            // Ignore the cursor jump right after one of our own clicks.
            if Date().timeIntervalSince(SyntheticInput.lastMouse) < 0.3 { lastMousePoint = event.location; return }
            let p = event.location
            if let last = lastMousePoint { movedSinceArm += hypot(p.x - last.x, p.y - last.y) }
            lastMousePoint = p
            if movedSinceArm > moveThreshold { _reason = "you moved the mouse (took over)" }
        default:
            break
        }
    }
}

private func killSwitchCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let refcon {
        Unmanaged<KillSwitch>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
    }
    return Unmanaged.passUnretained(event)
}
