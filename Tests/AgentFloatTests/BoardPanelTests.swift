@testable import AgentFloatCore
import AppKit
import SwiftUI
import Testing
@testable import AgentFloat

private struct FixedProvider: AgentProvider {
    let id = "fixed"
    let sessions: [AgentSession]
    var watchedDirectories: [URL] { [] }
    func snapshot(now: Date) throws -> [AgentSession] { sessions }
}

/// Drive the real controller; its window is never ordered onto the screen.
@MainActor @Suite(.serialized) struct BoardPanelTests {
    private static func session(_ id: String, _ status: AgentStatus) -> AgentSession {
        AgentSession(
            key: SessionKey(providerId: "fixed", sessionId: id), agentName: "Claude", title: id, cwd: "/demo/web-app",
            status: status, waitReason: nil, statusSince: .now, isStale: false, lastActivityAt: nil,
            terminalApp: .unknown, locator: .none
        )
    }

    private nonisolated static func content(_ rows: Int, each count: Int = 2, isStale: Bool = false) -> BoardContent {
        let items = (0..<rows).map {
            BoardItem(id: "\($0)", level: .ready, title: "web-app #\($0)", detail: "2 approvals", url: nil, at: .now, count: count)
        }
        return BoardContent(snapshot: BoardSnapshot(generatedAt: .now, footnote: nil, items: items), isStale: isStale)
    }

    private func panel(_ sessions: [AgentSession] = []) async -> (AppModel, PanelController) {
        _ = NSApplication.shared
        let model = AppModel(
            store: SessionStore(providers: [FixedProvider(sessions: sessions)]), navigators: NavigatorRegistry([]),
            focusProbes: [], activator: AppActivator()
        )
        let controller = PanelController(model: model, replies: ReplyCenter(backend: FakeReplyBackend.make([:])))
        await model.refresh()
        return (model, controller)
    }

    @Test func withoutSessionsOrBoardThePanelStaysClosed() async {
        let (model, controller) = await panel()
        controller.debugExpand()
        #expect(!model.isExpanded)
    }

    @Test(arguments: [content(2), content(0), BoardContent(snapshot: nil, isStale: true)])
    func anythingOnTheBoardOpensThePanelWithoutSessions(_ board: BoardContent) async {
        let (model, controller) = await panel()
        model.setBoard(board)
        // A finished read alone must not open it.
        #expect(!model.isExpanded)
        #expect(controller.panel.frame.height == Layout.pillHeight)
        controller.debugExpand()
        #expect(model.isExpanded)
        #expect(controller.panel.frame.height > Layout.panelChromeHeight)
    }

    @Test func clearingTheBoardClosesAnOpenPanelOnlyWhenNoSessionRemains() async {
        let (empty, emptyController) = await panel()
        empty.setBoard(Self.content(1))
        emptyController.debugExpand()
        empty.setBoard(nil)
        #expect(!empty.isExpanded)

        let (busy, busyController) = await panel([Self.session("run", .running)])
        busy.setBoard(Self.content(1))
        busyController.debugExpand()
        busy.setBoard(nil)
        #expect(busy.isExpanded)
    }

    @Test func aReadFinishingWhileExpandedGrowsThePanelInPlace() async {
        let (model, controller) = await panel([Self.session("run", .running)])
        model.setBoard(Self.content(1))
        controller.debugExpand()
        let before = controller.panel.frame
        model.setBoard(Self.content(3))
        #expect(model.isExpanded)
        #expect(controller.panel.frame.height > before.height)
        #expect(controller.panel.frame.maxY == before.maxY)
    }

    @Test func expansionTargetsTheHeightTheListActuallyNeeds() async {
        let sessions = [Self.session("wait", .waiting), Self.session("run", .running)]
        let (model, controller) = await panel(sessions)
        for board in [nil, Self.content(3), Self.content(0), Self.content(2, isStale: true), BoardContent(snapshot: nil, isStale: true)] {
            model.setBoard(board)
            controller.debugExpand()
            let list = NSHostingView(rootView: SessionListContent(
                groups: model.groups, unseen: [], board: board, now: .now, canNavigate: { _ in true }, onActivate: { _ in }
            ).frame(width: Layout.listWidth).fixedSize(horizontal: false, vertical: true))
            #expect(controller.panel.frame.height == Layout.panelChromeHeight + ceil(list.fittingSize.height))
            controller.debugCollapse()
        }
    }

    @Test func toDosWidenThePillButNeverTurnOnTheBorderLight() async {
        let (model, controller) = await panel([Self.session("run", .running)])
        let quiet = controller.panel.frame.width
        model.setBoard(Self.content(5))
        #expect(model.summary.todo == 10)
        #expect(!model.summary.attention)
        #expect(controller.panel.frame.width > quiet)
        model.setBoard(Self.content(0))
        #expect(model.summary == PillSummary(waiting: 0, running: 1, done: 0, unknown: 0, ask: false, new: false))
    }

    @Test func aCrowdedSummaryNeverOutgrowsThePanel() async {
        let sessions = [(AgentStatus.waiting, 13), (.running, 13), (.done, 15), (.unknown, 11)].flatMap { status, count in
            (0..<count).map { Self.session("\(status)-\($0)", status) }
        }
        let (model, controller) = await panel(sessions)
        model.setFailures([sessions[0].key])
        for count in [1, 25, 9_999] {
            model.setBoard(Self.content(1, each: count))
            // Prove the counts are crowded; otherwise the next check would pass without any scaling.
            #expect(NSHostingView(rootView: PillMeasure(summary: model.summary)).fittingSize.width > Layout.panelWidth)
            #expect(controller.panel.frame.width <= Layout.panelWidth)
            controller.debugExpand()
            #expect(controller.panel.frame.width == Layout.panelWidth)
            controller.debugCollapse()
        }
    }

    @Test func aRowWithoutToDosIsNeverReduced() {
        let crowded = PillSummary(waiting: 12, running: 13, done: 14, unknown: 15, ask: true, new: true, failed: 11)
        // With the feature off the row must look as if it did not exist, however wide it is.
        #expect(SummaryRow.scale(for: crowded, width: Layout.summaryWidth * 2) == 1)
    }

    @Test func expansionIsReportedForRefreshing() async {
        let (model, controller) = await panel([Self.session("run", .running)])
        var reports: [Bool] = []
        model.onExpansion = { reports.append($0) }
        controller.debugExpand()
        controller.debugCollapse()
        #expect(reports == [true, false])
    }
}

/// Click through AppKit's event path and only record the link, so no browser opens.
@MainActor @Suite(.serialized) struct BoardRowClickTests {
    private func links(clicking url: URL?) async -> [URL] {
        _ = NSApplication.shared
        var opened: [URL] = []
        let item = BoardItem(id: "a", level: .ready, title: "web-app #101", detail: "2 approvals", url: url, at: .now, count: 1)
        let host = PanelHostingView(rootView: BoardRow(item: item, now: .now, onOpen: { opened.append($0) }).frame(width: Layout.listWidth))
        // SwiftUI ignores clicks until the window is ordered in; keep it transparent and outside every display.
        let panel = FloatingPanel(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: host.fittingSize))
        panel.contentView = host
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        try? await Task.sleep(for: .milliseconds(50))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: CGPoint(x: host.bounds.midX, y: host.bounds.midY), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ) else { continue }
            panel.sendEvent(event)
        }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!panel.isKeyWindow)
        return opened
    }

    @Test func aClickOpensTheLinkAndRowsWithoutOneDoNothing() async throws {
        let url = try #require(URL(string: "https://example.com/pr/101"))
        #expect(await links(clicking: url) == [url])
        #expect(await links(clicking: nil).isEmpty)
    }
}
