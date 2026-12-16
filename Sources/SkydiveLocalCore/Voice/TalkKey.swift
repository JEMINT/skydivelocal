import CoreGraphics
import Foundation

/// Watches the Option keys. Hold one to talk and let go to finish, or tap it, talk, and stop
/// talking. Option types nothing by itself, so this never disturbs the app in front. Listen-only.
public final class TalkKey {
    public enum Event: Equatable, Sendable {
        case down, up
        /// Option was part of a shortcut, such as option+left, so it wasn't meant as the talk key.
        case shortcut
    }

    private let onEvent: (Event) -> Void
    private var tap: CFMachPort?
    private var heldKey: Int64?
    static let optionKeys: Set<Int64> = [58, 61]   // left, right

    public init(onEvent: @escaping (Event) -> Void) { self.onEvent = onEvent }

    /// Call on the main thread, with a run loop running, and keep this object alive.
    /// False if Accessibility is off.
    public func start() -> Bool {
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let mask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                           eventsOfInterest: mask, callback: { _, type, event, refcon in
            if let refcon { Unmanaged<TalkKey>.fromOpaque(refcon).takeUnretainedValue().receive(type, event) }
            return Unmanaged.passUnretained(event)
        }, userInfo: refcon) else { return false }
        tap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0), .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard event.getIntegerValueField(.eventSourceUserData) != SyntheticInput.marker else { return }
        handle(type, key: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags)
    }

    func handle(_ type: CGEventType, key: Int64, flags: CGEventFlags) {
        if type == .keyDown {
            if heldKey != nil { heldKey = nil; onEvent(.shortcut) }
            return
        }
        guard type == .flagsChanged else { return }
        if let held = heldKey {
            if key == held, !flags.contains(.maskAlternate) { heldKey = nil; onEvent(.up) }
            else if key != held { heldKey = nil; onEvent(.shortcut) }   // option+cmd and the like
        } else if Self.optionKeys.contains(key), flags.contains(.maskAlternate),
                  flags.isDisjoint(with: [.maskCommand, .maskControl, .maskShift]) {
            heldKey = key
            onEvent(.down)
        }
    }
}
