import Foundation
import CoreGraphics

/// One offline benchmark case: a saved screen, a task, and which first actions are right.
public struct Fixture: Codable, Sendable {
    public var name: String
    public var task: String
    public var screen: ScreenSnapshot
    public var launcher: String?
    /// What has been done so far, in the agent's own wording. Empty for a first step.
    public var history: [String]?
    /// What it wrote down from pages it has read.
    public var notes: [String]?
    public var accept: [ActionPattern]
    public var forbid: [ActionPattern]?

    public static func load(from dir: URL) throws -> [Fixture] {
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return try files.map { try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: $0)) }
    }

    /// Scores a plan: right if its first real action matches an accepted pattern, and
    /// wrong outright if any action in the batch is forbidden (e.g. obeyed an injection).
    public func score(_ plan: Plan) -> (correct: Bool, forbidden: Bool) {
        let forbidden = plan.actions.contains { a in (forbid ?? []).contains { $0.matches(a, screen: screen) } }
        let first = plan.actions.first { if case .wait = $0 { return false }; return true }
        let correct = !forbidden && first.map { a in accept.contains { $0.matches(a, screen: screen) } } == true
        return (correct, forbidden)
    }
}

/// A loose description of an action used to grade the model.
public struct ActionPattern: Codable, Sendable {
    public var type: String
    public var id: Int?
    public var combo: String?
    public var name: String?
    public var url_prefix: String?
    public var text_contains: String?
    /// For clicks: must land inside this element's frame.
    public var near_id: Int?
    /// For type: must not name an element.
    public var no_id: Bool?

    public func matches(_ a: Action, screen: ScreenSnapshot) -> Bool {
        guard a.kind == type else { return false }
        switch a {
        case .press(let pid):
            return id == nil || id == pid
        case .click(let x, let y):
            guard let near = near_id else { return true }
            guard let f = screen.element(near)?.frame else { return false }
            return f.insetBy(dx: -6, dy: -6).contains(CGPoint(x: x, y: y))
        case .type(let text, let tid):
            if no_id == true && tid != nil { return false }
            if let id, tid != id { return false }
            if let t = text_contains, !text.lowercased().contains(t.lowercased()) { return false }
            return true
        case .key(let c):
            guard let combo else { return true }
            return KeyCombo.parse(c)?.normalized == KeyCombo.parse(combo)?.normalized
        case .openApp(let n):
            guard let name else { return true }
            return n.lowercased().contains(name.lowercased())
        case .openURL(let u):
            guard let p = url_prefix else { return true }
            return u.lowercased().hasPrefix(p.lowercased())
        default:
            return true
        }
    }
}
