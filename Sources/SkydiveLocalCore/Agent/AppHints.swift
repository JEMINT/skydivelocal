import Foundation

/// Typing "gmail.com" into a browser's address bar is the slow, fragile way to open a page.
public enum WebAddress {
    /// The page to open if this typing is really an address going into the address bar, else nil.
    public static func url(typed text: String, into target: ElementInfo?, in screen: ScreenSnapshot) -> String? {
        guard screen.isBrowser == true else { return nil }
        if let target, !target.label.lowercased().contains("address") { return nil }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.range(of: #"^(https?://)?([a-z0-9-]+\.)+[a-z]{2,}(/\S*)?$"#, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        return t.lowercased().hasPrefix("http") ? t : "https://" + t
    }

    /// Whether the browser is still on the site a page opened. Not knowing counts as yes.
    static func stillThere(now: String?, landed: String?) -> Bool {
        guard let now, let landed else { return true }
        return now.lowercased() == landed.lowercased()
    }
}

/// Standard shortcuts for common Mac apps. Giving the model the shortcut is faster and more
/// reliable than having a small model find the right button in a long list.
/// Adding an app is a good first contribution: one line, and only well-known shortcuts.
public enum AppHints {
    static let shortcuts: [String: String] = [
        "Notes": "cmd+n makes a new note and puts the cursor in it",
        "Mail": "cmd+n starts a new email with the cursor in To; tab moves to the next field",
        "Reminders": "cmd+n adds a reminder and puts the cursor in it",
        "Calendar": "cmd+n adds an event and puts the cursor in it",
        "Finder": "cmd+shift+n makes a new folder; cmd+n opens a new window",
        "TextEdit": "cmd+n makes a new document and puts the cursor in it",
    ]

    /// `isBrowser` is worked out from what the app can open, so every browser gets this line.
    public static func line(for app: String, isBrowser: Bool = false) -> String? {
        if isBrowser {
            return "\(app) is a web browser. To go to a website, use open_url with its full https:// address; it opens here. Do not type addresses. To search inside a website, type into the search box of the page, not the address bar, then key return. To summarise or answer from a page, use read."
        }
        return shortcuts[app].map { "Shortcuts in \(app): \($0). After a shortcut that places the cursor, type without an id." }
    }
}
