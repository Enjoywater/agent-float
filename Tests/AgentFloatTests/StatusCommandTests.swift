import AgentFloatCore
import AppKit
import Testing
@testable import AgentFloat

struct StatusCommandTests {
    @Test func fakeSessionsNeverRunTheSavedCommand() {
        #expect(StatusCommand.resolve(override: nil, saved: "status", isFake: false) == "status")
        #expect(StatusCommand.resolve(override: nil, saved: "status", isFake: true) == nil)
        #expect(StatusCommand.resolve(override: "fake", saved: "status", isFake: true) == "fake")
        #expect(StatusCommand.resolve(override: "fake", saved: "status", isFake: false) == "fake")
        #expect(StatusCommand.resolve(override: nil, saved: nil, isFake: false) == nil)
    }

    @Test func savingBlankTextRemovesTheSetting() throws {
        // A fixed name: removing a domain leaves an empty file behind, and unique names would pile up.
        let name = "agent-float-test-status-command"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(defaults.string(forKey: StatusCommand.key) == nil)
        StatusCommand.save(" status --json\n", to: defaults)
        #expect(defaults.string(forKey: StatusCommand.key) == "status --json")
        StatusCommand.save("  ", to: defaults)
        #expect(defaults.object(forKey: StatusCommand.key) == nil)
    }

    @MainActor @Test func dialogOffersOneFieldWithSaveAndCancel() {
        _ = NSApplication.shared
        let dialog = StatusCommandDialog(current: "status --json")
        let strings = LanguageSettings.shared.strings.board
        #expect(dialog.field.stringValue == "status --json")
        #expect(dialog.alert.accessoryView === dialog.field)
        #expect(dialog.alert.buttons.map(\.title) == [strings.save, strings.cancel])
        #expect(dialog.alert.buttons.map(\.keyEquivalent) == ["\r", "\u{1b}"])
    }

    /// The pill shows only a mark and a number, so this label is all VoiceOver has to go on.
    @Test func spokenToDoCountInBothLanguages() {
        #expect([1, 7].map(Strings.ko.board.todo) == ["할 일 1", "할 일 7"])
        #expect([1, 7].map(Strings.en.board.todo) == ["1 to-do", "7 to-dos"])
    }

    @Test func boardAgeInBothLanguages() {
        let ages: [BoardAge] = [.now, .minutes(3), .hours(2), .days(1), .days(4)]
        #expect(ages.map(Strings.ko.board.asOf) == ["방금 기준", "3분 전 기준", "2시간 전 기준", "1일 전 기준", "4일 전 기준"])
        #expect(ages.map(Strings.en.board.asOf) == ["As of just now", "As of 3 min ago", "As of 2 hr ago", "As of 1 day ago", "As of 4 days ago"])
    }
}
