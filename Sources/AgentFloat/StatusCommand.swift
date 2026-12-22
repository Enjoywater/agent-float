import AppKit

/// The user's status command setting.
enum StatusCommand {
    static let key = "statusCommand"

    /// Fake-session runs exist for screenshots and demos, so the user's real data must not appear in them.
    static func resolve(override: String?, saved: String?, isFake: Bool) -> String? {
        override ?? (isFake ? nil : saved)
    }

    static func save(_ command: String, to defaults: UserDefaults = .standard) {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(trimmed, forKey: key)
        }
    }
}

@MainActor
struct StatusCommandDialog {
    let alert = NSAlert()
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))

    init(current: String) {
        let strings = LanguageSettings.shared.strings.board
        alert.messageText = strings.dialogTitle
        alert.informativeText = strings.dialogHint
        alert.addButton(withTitle: strings.save)
        // AppKit gives Escape only to a button titled "Cancel" in English.
        alert.addButton(withTitle: strings.cancel).keyEquivalent = "\u{1b}"
        field.stringValue = current
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
    }

    /// Return the entered text, or nil when cancelled. Typing needs the app to be active,
    /// so hand focus back to the app the user came from afterward.
    func run() -> String? {
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate()
        let response = alert.runModal()
        if let previous, previous != .current { previous.activate() }
        return response == .alertFirstButtonReturn ? field.stringValue : nil
    }
}
