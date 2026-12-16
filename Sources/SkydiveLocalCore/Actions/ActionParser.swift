import Foundation

public enum ParseError: Error, Equatable, CustomStringConvertible {
    case noJSON
    case badJSON(String)
    case noActions
    case badAction(String)

    public var description: String {
        switch self {
        case .noJSON: return "no JSON object found in the reply"
        case .badJSON(let m): return "reply is not valid JSON: \(m)"
        case .noActions: return "reply has no \"actions\" list"
        case .badAction(let m): return "bad action: \(m)"
        }
    }
}

/// Turns a model reply into a `Plan`. Small local models often wrap JSON in prose or
/// code fences, so this finds the first balanced JSON object and reads it leniently.
public enum ActionParser {
    public static let maxActionsPerStep = 8

    public static func parse(_ reply: String) throws -> Plan {
        guard let json = extractJSONObject(reply) else { throw ParseError.noJSON }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: Data(json.utf8))
        } catch {
            throw ParseError.badJSON(error.localizedDescription)
        }
        guard let dict = object as? [String: Any] else { throw ParseError.badJSON("top level is not an object") }

        let thought = (dict["thought"] as? String) ?? (dict["reason"] as? String) ?? ""
        var rawActions: [[String: Any]] = []
        if let list = dict["actions"] as? [[String: Any]] {
            rawActions = list
        } else if let single = dict["action"] as? [String: Any] {
            rawActions = [single]
        } else if dict["type"] is String {
            rawActions = [dict]
        }
        guard !rawActions.isEmpty else { throw ParseError.noActions }

        var actions: [Action] = []
        for raw in rawActions.prefix(maxActionsPerStep) {
            actions.append(try parseAction(raw))
        }
        return Plan(thought: thought, actions: actions)
    }

    static func parseAction(_ d: [String: Any]) throws -> Action {
        guard let type = (d["type"] as? String)?.lowercased() else {
            throw ParseError.badAction("missing \"type\"")
        }
        switch type {
        case "press", "press_element", "tap":
            guard let id = int(d["id"]) else { throw ParseError.badAction("press needs \"id\"") }
            return .press(id: id)
        case "click", "left_click":
            if let id = int(d["id"]), d["x"] == nil { return .press(id: id) }
            guard let x = double(d["x"]), let y = double(d["y"]) else {
                throw ParseError.badAction("click needs \"x\" and \"y\" (or use press with \"id\")")
            }
            return .click(x: x, y: y)
        case "type", "type_text", "write":
            guard let text = d["text"] as? String else { throw ParseError.badAction("type needs \"text\"") }
            return .type(text: text, id: int(d["id"]))
        case "key", "hotkey", "keypress", "press_key":
            guard let combo = (d["combo"] as? String) ?? (d["key"] as? String) ?? (d["keys"] as? String) else {
                throw ParseError.badAction("key needs \"combo\"")
            }
            return .key(combo: combo)
        case "scroll":
            let dy = int(d["dy"]) ?? scrollAmount(d["direction"] as? String, d["amount"])
            return .scroll(dx: int(d["dx"]) ?? 0, dy: dy)
        case "open_app", "open_application", "launch":
            guard let name = (d["name"] as? String) ?? (d["app"] as? String) else {
                throw ParseError.badAction("open_app needs \"name\"")
            }
            return .openApp(name: name)
        case "open_url", "open", "navigate":
            guard let url = d["url"] as? String else { throw ParseError.badAction("open_url needs \"url\"") }
            return .openURL(url: url)
        case "wait":
            return .wait(seconds: min(max(double(d["seconds"]) ?? 1, 0), 10))
        case "look", "screenshot":
            return .look
        case "read", "read_page", "read_text":
            return .read
        case "done", "finish", "finished":
            return .done(summary: (d["summary"] as? String) ?? (d["text"] as? String) ?? "")
        case "ask", "ask_user":
            return .ask(question: (d["question"] as? String) ?? (d["text"] as? String) ?? "")
        default:
            // {"type":"cmd+n"}: the shortcut written as the type.
            if type.contains("+"), KeyCombo.parse(type) != nil { return .key(combo: type) }
            throw ParseError.badAction("unknown type \"\(type)\"")
        }
    }

    /// Finds the first balanced `{ ... }` block, ignoring braces inside strings.
    public static func extractJSONObject(_ text: String) -> String? {
        let chars = Array(text)
        var start: Int? = nil
        var depth = 0
        var inString = false
        var escaped = false
        for (i, c) in chars.enumerated() {
            if inString {
                if escaped { escaped = false }
                else if c == "\\" { escaped = true }
                else if c == "\"" { inString = false }
                continue
            }
            if c == "\"" && start != nil { inString = true; continue }
            if c == "{" {
                if start == nil { start = i }
                depth += 1
            } else if c == "}" && start != nil {
                depth -= 1
                if depth == 0 { return String(chars[start!...i]) }
            }
        }
        return nil
    }

    private static func int(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        if let s = v as? String { return Int(s.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))) }
        return nil
    }

    private static func double(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String { return Double(s) }
        return nil
    }

    private static func scrollAmount(_ direction: String?, _ amount: Any?) -> Int {
        let n = int(amount) ?? 5
        switch direction?.lowercased() {
        case "up": return -n
        default: return n
        }
    }
}
