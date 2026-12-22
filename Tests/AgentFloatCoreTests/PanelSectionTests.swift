import Foundation
import Testing
@testable import AgentFloatCore

@Suite struct PanelSectionTests {
    private static func session(_ id: String, _ status: AgentStatus) -> AgentSession {
        AgentSession(
            key: SessionKey(providerId: "claude", sessionId: id), agentName: "claude", title: id, cwd: "/Users/me/work",
            status: status, waitReason: nil, statusSince: Date(timeIntervalSince1970: 1_800_000_000), isStale: false,
            lastActivityAt: nil, terminalApp: .unknown, locator: .none
        )
    }

    private static func item(_ id: String, count: Int = 1) -> BoardItem {
        BoardItem(id: id, level: .ready, title: id, detail: nil, url: nil, at: nil, count: count)
    }

    private static func board(_ items: [BoardItem]) -> BoardContent {
        BoardContent(snapshot: BoardSnapshot(generatedAt: .distantPast, footnote: nil, items: items), isStale: false)
    }

    private static let failed = [session("broken", .done)]
    private static let groups = SessionGrouping.groups([
        session("wait", .waiting), session("run", .running), session("done", .done), session("lost", .unknown),
    ])

    @Test func boardSitsBetweenWaitingAndRunning() {
        let board = Self.board([Self.item("a", count: 2), Self.item("b")])
        let sections = PanelSection.ordered(failed: Self.failed, groups: Self.groups, board: board)
        #expect(sections == [
            .failed(Self.failed), .sessions(Self.groups[0]), .board(board),
            .sessions(Self.groups[1]), .sessions(Self.groups[2]), .sessions(Self.groups[3]),
        ])
        // The board header sums its items' counts; the others count rows.
        #expect(sections.map(\.count) == [1, 1, 3, 1, 1, 1])
    }

    @Test func boardKeepsItsPlaceWithoutWaitingSessions() {
        let board = Self.board([Self.item("a")])
        let groups = Array(Self.groups.dropFirst())
        #expect(PanelSection.ordered(failed: Self.failed, groups: groups, board: board).map(\.id) == ["failed", "board", "running", "done", "unknown"])
        #expect(PanelSection.ordered(failed: [], groups: [], board: board).map(\.id) == ["board"])
    }

    @Test func emptyOrUnreadBoardAddsNoGroup() {
        let expected = [PanelSection.failed(Self.failed)] + Self.groups.map(PanelSection.sessions)
        for board in [nil, Self.board([]), BoardContent(snapshot: nil, isStale: true)] {
            #expect(PanelSection.ordered(failed: Self.failed, groups: Self.groups, board: board) == expected)
        }
    }
}

@Suite struct BoardSummaryTests {
    @Test func toDosAppearInTheSummaryWithoutAskingForAttention() {
        let quiet = SignalTracker().summary(of: [], todo: 5)
        #expect(quiet.todo == 5)
        #expect(quiet.attention == false)
        #expect(quiet.ask == false)
        #expect(quiet.new == false)
        // The dimmed zero still reports that no session is open.
        #expect(quiet.isEmpty)
    }
}
