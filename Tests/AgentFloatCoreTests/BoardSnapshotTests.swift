import Foundation
import Testing
@testable import AgentFloatCore

@Suite struct BoardSnapshotTests {
    private static let readAt = Date(timeIntervalSince1970: 1_800_000_000)

    private static func parse(_ json: String) throws -> BoardSnapshot {
        try BoardSnapshot.parse(Data(json.utf8), readAt: readAt)
    }

    private static func items(_ items: String) throws -> [BoardItem] {
        try parse(#"{"version":1,"generatedAt":"2026-01-02T03:04:05.000Z","items":[\#(items)]}"#).items
    }

    @Test func readsEveryDocumentedField() throws {
        let snapshot = try Self.parse("""
        { "version": 1, "generatedAt": "2026-01-02T03:04:05.000Z", "footnote": "Review requests 5",
          "items": [ { "id": "pr:web-app#101", "level": "ready", "title": "Mergeable · Improve search input",
                       "detail": "web-app #101 · 2 approvals", "url": "https://example.com/pr/101",
                       "at": "2026-01-02T02:52:05.000Z", "count": 1 },
                     { "id": "whole-seconds", "title": "a", "at": "2026-01-02T02:52:05Z" } ] }
        """)
        let generated = try Date("2026-01-02T03:04:05Z", strategy: .iso8601)
        #expect(snapshot.generatedAt == generated)
        #expect(snapshot.footnote == "Review requests 5")
        #expect(snapshot.items.last?.at == generated.addingTimeInterval(-720))
        #expect(snapshot.items.first == BoardItem(
            id: "pr:web-app#101", level: .ready, title: "Mergeable · Improve search input",
            detail: "web-app #101 · 2 approvals", url: URL(string: "https://example.com/pr/101"),
            at: generated.addingTimeInterval(-720), count: 1
        ))
    }

    @Test func mapsLevelsAndKeepsUnrecognizedOnes() throws {
        let items = try Self.items("""
        {"id":"a","title":"a","level":"ready"},{"id":"b","title":"b","level":"failed"},
        {"id":"c","title":"c","level":"attention"},{"id":"d","title":"d","level":"later"},{"id":"e","title":"e"}
        """)
        #expect(items.map(\.level) == [.ready, .failed, .attention, .other, .other])
    }

    @Test func optionalFieldsMayBeAbsentOrMistyped() throws {
        let items = try Self.items(#"{"id":"a","title":"a","level":"ready"},{"id":"b","title":"b","detail":3,"url":4,"at":"soon","count":"many"}"#)
        #expect(items.count == 2)
        for item in items {
            #expect(item.detail == nil)
            #expect(item.url == nil)
            #expect(item.at == nil)
            #expect(item.count == 1)
        }
        #expect(try Self.parse(#"{"version":1,"items":[]}"#).footnote == nil)
    }

    @Test func missingGenerationTimeFallsBackToTheReadTime() throws {
        #expect(try Self.parse(#"{"version":1,"items":[]}"#).generatedAt == Self.readAt)
        #expect(try Self.parse(#"{"version":1,"generatedAt":"soon","items":[]}"#).generatedAt == Self.readAt)
    }

    @Test func totalSumsCountsWithinTheirLimits() throws {
        let snapshot = try Self.parse("""
        {"version":1,"items":[{"id":"a","title":"a","count":2},{"id":"b","title":"b","count":0},
        {"id":"c","title":"c","count":-7},{"id":"d","title":"d"},{"id":"e","title":"e","count":9223372036854775807},
        {"id":"f","title":"f","count":99999999999999999999}]}
        """)
        #expect(snapshot.items.map(\.count) == [2, 1, 1, 1, 9_999, 9_999])
        #expect(snapshot.total == 20_003)
    }

    @Test func keepsProducerOrderAndDropsOnlyUnusableItems() throws {
        let items = try Self.items("""
        {"id":"z","title":"last letter first"},{"id":"","title":"no id"},{"title":"missing id"},{"id":"n"},
        {"id":"blank","title":" \\n\\u0007 "},{"id":"invisible","title":"\\u200b\\ufeff \\u00ad"},{"id":"\\u200b","title":"invisible id"},"text",null,{"id":"a","title":"first letter last"}
        """)
        #expect(items.map(\.id) == ["z", "a"])
    }

    @Test func duplicateIdsKeepTheFirst() throws {
        let items = try Self.items(#"{"id":"a","title":"one"},{"id":"b","title":"two"},{"id":"a","title":"three"}"#)
        #expect(items.map(\.title) == ["one", "two"])
    }

    @Test(arguments: [
        "", "not json", "[]", "null", #"{"items":[]}"#, #"{"version":2,"items":[]}"#, #"{"version":"1","items":[]}"#,
        // Reporting "nothing left" for output without a list would hide a broken producer.
        #"{"version":1}"#, #"{"version":1,"items":{}}"#,
        // Output cut inside an escape.
        #"{"version":1,"items":[{"id":"a","title":"\"#, #"{"version":1,"items":[{"id":"a","title":"\ud8"#,
    ])
    func unusableOutputIsAFailedRead(_ output: String) {
        #expect(throws: BoardReadError.malformed) { try Self.parse(output) }
    }

    @Test func textBecomesOnePlainLine() throws {
        let json = #"{"version":1,"footnote":"Reviews\n5","items":[{"id":"a","title":"  Fix\r\n\tthe\u0000 \u001b[31mbug\u2028now ","detail":"**bold** [x](https://example.com)\u202egnp.exe"},{"id":"b","title":"👩‍💻 검색"}]}"#
        let snapshot = try Self.parse(json)
        #expect(snapshot.footnote == "Reviews 5")
        #expect(snapshot.items.first?.title == "Fix the [31mbug now")
        // Markup stays literal; only invisible direction overrides are removed.
        #expect(snapshot.items.first?.detail == "**bold** [x](https://example.com)gnp.exe")
        // Emoji keep their joiners although those are invisible too.
        #expect(snapshot.items.last?.title == "👩‍💻 검색")
    }

    /// Cutting text by UTF-16 length, as JavaScript does, can leave half an emoji.
    @Test(arguments: [
        (#"cut \ud83d"#, "cut \u{FFFD}"), (#"\uDE00 low"#, "\u{FFFD} low"), (#"\ude00\ud83d"#, "\u{FFFD}\u{FFFD}"),
        (#"\ud83d\ud83d\ude00"#, "\u{FFFD}😀"), (#"\ud83d\ude00 \ud83d"#, "😀 \u{FFFD}"), (#"\ud83d\u0041"#, "\u{FFFD}A"),
        // An escaped backslash makes the rest literal text.
        (#"\\ud83d \ud83d"#, #"\ud83d "# + "\u{FFFD}"), (#"\\\ud83d"#, #"\"# + "\u{FFFD}"),
    ])
    func halfAnEmojiCostsOnlyItself(_ escaped: String, _ title: String) throws {
        #expect(try Self.items(#"{"id":"a","title":"\#(escaped)"},{"id":"b","title":"fine"}"#).map(\.title) == [title, "fine"])
    }

    @Test func overlongTextIsCut() throws {
        let title = String(repeating: "a", count: 5_000)
        #expect(try Self.items(#"{"id":"a","title":"\#(title)"}"#).first?.title.count == BoardSnapshot.maxTextLength)
    }

    @Test(arguments: [
        ("https://example.com/pr/101", true), ("HTTPS://example.com", true),
        ("http://example.com", false), ("javascript:alert(1)", false), ("file:///etc/hosts", false),
        ("ssh://example.com", false), ("example.com", false), ("//example.com", false), ("https:", false), ("", false),
    ])
    func onlyHttpsLinksCanBeOpened(_ url: String, _ opens: Bool) throws {
        let item = try #require(try Self.items(#"{"id":"a","title":"a","url":"\#(url)"}"#).first)
        #expect((item.url != nil) == opens)
    }
}

@Suite struct BoardAgeTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func usesTheLargestUnit() {
        #expect(BoardAge(since: Self.now.addingTimeInterval(-59), now: Self.now) == .now)
        #expect(BoardAge(since: Self.now.addingTimeInterval(-60), now: Self.now) == .minutes(1))
        #expect(BoardAge(since: Self.now.addingTimeInterval(-3_599), now: Self.now) == .minutes(59))
        #expect(BoardAge(since: Self.now.addingTimeInterval(-7_200), now: Self.now) == .hours(2))
        #expect(BoardAge(since: Self.now.addingTimeInterval(-200_000), now: Self.now) == .days(2))
        // The producer's clock may run ahead.
        #expect(BoardAge(since: Self.now.addingTimeInterval(500), now: Self.now) == .now)
    }
}
