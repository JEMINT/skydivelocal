import Foundation

/// What SkydiveLocal found when it read the screen back after typing.
public enum TypingCheck: Equatable, Sendable {
    case present
    /// The cursor is somewhere the text clearly is not.
    case missing
    /// The app doesn't say (canvas apps, some web pages, password fields).
    case unknown

    static let searchWords = ["search", "find", "look for", "look up", "google", "filter", "play"]

    /// Whether the task could mean typing into a search box.
    public static func taskMentionsSearch(_ task: String) -> Bool {
        // Whole words only, so "Finder" and "display" don't count.
        let words = " " + task.lowercased().split { !$0.isLetter }.joined(separator: " ") + " "
        return searchWords.contains { words.contains(" \($0) ") }
    }

    /// `role` is the short role of the element with the cursor, nil if it has none.
    static func judge(text: String, rawRole: String?, role: String?, value: String?, searchAllowed: Bool) -> TypingCheck {
        let wanted = RepeatGuard.normalize(text)
        guard !wanted.isEmpty, role != "password field" else { return .unknown }
        if role == "search field", !searchAllowed { return .missing }
        if ElementInfo.editableRoles.contains(role ?? "") {
            guard let value else { return .unknown }
            return RepeatGuard.normalize(value).contains(wanted) ? .present : .missing
        }
        // The cursor is on something that can't hold text.
        let cannotHoldText = ["AXTable", "AXOutline", "AXList", "AXButton", "AXRow", "AXCell", "AXCheckBox", "AXPopUpButton", "AXMenuButton"]
        return cannotHoldText.contains(rawRole ?? "") ? .missing : .unknown
    }
}
