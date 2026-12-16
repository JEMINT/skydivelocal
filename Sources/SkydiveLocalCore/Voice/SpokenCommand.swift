import Foundation

/// Turns what the speech recogniser heard into a command SkydiveLocal can trust.
public enum SpokenCommand {
    /// "stop", "cancel that", "never mind": said on its own, it only stops.
    public static func isStop(_ text: String) -> Bool {
        ["stop", "stop it", "stop that", "cancel", "cancel that", "never mind", "nevermind", "wait stop", "halt"].contains(plain(text))
    }

    /// The answer to "Proceed?". nil means neither, which counts as no.
    public static func yesOrNo(_ text: String) -> Bool? {
        let t = plain(text)
        if ["yes", "yes please", "yeah", "yep", "ok", "okay", "go ahead", "do it", "proceed", "sure", "yes go ahead", "yes do it"].contains(t) { return true }
        if ["no", "nope", "no thanks", "dont", "do not", "dont do it"].contains(t) || isStop(text) { return false }
        return nil
    }

    static func plain(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    /// "email Sam at example.com" → "email sam@example.com". Only in commands about email, and
    /// not after words like "look", so "look at example.com" stays as it is.
    public static func joinAddresses(_ text: String) -> String {
        let words = Set(plain(text).split(separator: " ").map(String.init))
        guard !words.isDisjoint(with: ["email", "mail", "gmail", "compose", "send"]),
              let re = try? NSRegularExpression(pattern: #"\b([A-Za-z0-9._-]+) at ((?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,})\b"#) else { return text }
        var out = text
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let all = Range(m.range, in: text), let who = Range(m.range(at: 1), in: text), let host = Range(m.range(at: 2), in: text) else { continue }
            if ["look", "looking", "meet", "page", "site", "be", "is", "up", "compose", "mail", "email"].contains(text[who].lowercased()) { continue }
            out.replaceSubrange(all, with: text[who].lowercased() + "@" + text[host].lowercased())
        }
        return out
    }

    /// While you are still talking: the app to bring up now, once "open <app>" has been followed
    /// by something else. Opening an app is harmless, so it doesn't need to wait for the rest.
    public static func earlyApp(in partial: String, apps: [String]) -> String? {
        let t = plain(partial)
        guard let start = ["open ", "open up ", "go to ", "launch "].first(where: t.hasPrefix) else { return nil }
        let rest = t.dropFirst(start.count)
        return apps.filter { rest.hasPrefix(plain($0) + " ") }.max { $0.count < $1.count }
    }

    // MARK: - Fixing misheard words

    /// True if the command opens or names an app that isn't one on this Mac.
    public static func mayHaveMisheardApp(_ text: String, apps: [String]) -> Bool {
        let t = " " + plain(text) + " "
        guard t.contains(" open ") || t.contains(" launch ") || t.contains(" switch to ") || t.contains(" in ") else { return false }
        return !apps.contains { t.contains(" " + plain($0) + " ") }
    }

    public static func fixPrompt(apps: [String]) -> String {
        """
        Fix speech recognition mistakes in a spoken command for a Mac. Change only words that were misheard, such as app names. \
        Keep everything else exactly the same. Add nothing. If nothing was misheard, repeat the command unchanged.
        Apps on this Mac: \(apps.joined(separator: ", ")).
        Reply with ONLY this JSON: {"command": "<the corrected command>"}
        """
    }

    /// Accepts a correction only if it is small and brings in nothing new that matters.
    public static func accept(_ reply: String, heard: String) -> String {
        guard let json = ActionParser.extractJSONObject(reply)?.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let fixed = (obj["command"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !fixed.isEmpty else { return heard }
        let a = plain(heard).split(separator: " ").map(String.init), b = plain(fixed).split(separator: " ").map(String.init)
        let added = b.filter { !a.contains($0) }, dropped = a.filter { !b.contains($0) }
        let limit = max(3, a.count / 4)
        guard added.count <= limit, dropped.count <= limit + 1 else { return heard }
        // Never let a correction bring in a number, an address or a risky verb you didn't say.
        let risky: Set<String> = ["send", "delete", "remove", "pay", "buy", "erase", "trash", "submit"]
        guard !added.contains(where: { $0.contains(where: \.isNumber) || risky.contains($0) }), !(fixed.contains("@") && !heard.contains("@")) else { return heard }
        return fixed
    }
}

/// Names of the apps on this Mac, for recognising them in speech.
public enum InstalledApps {
    public static func names() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", home + "/Applications"]
        var seen = Set<String>(["Finder", "Safari"])
        for f in folders {
            for item in (try? FileManager.default.contentsOfDirectory(atPath: f)) ?? [] where item.hasSuffix(".app") {
                seen.insert(String(item.dropLast(4)))
            }
        }
        return seen.sorted()
    }
}
