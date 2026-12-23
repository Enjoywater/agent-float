@testable import AgentFloatCore
import AppKit
import SwiftUI
import Synchronization
import Testing
@testable import AgentFloat

private final class ChangingProvider: AgentProvider {
    let id = "changing"
    private let sessions = Mutex<[AgentSession]>([])
    var watchedDirectories: [URL] { [] }
    func set(_ fresh: [AgentSession]) { sessions.withLock { $0 = fresh } }
    func snapshot(now: Date) throws -> [AgentSession] { sessions.withLock { $0 } }
}

/// Drive the real controller through replies and drags. Its window is never ordered onto the screen,
/// never takes the keyboard, and sees a fake mouse, so running the tests cannot disturb the user.
@MainActor @Suite(.serialized) struct ReplyPanelTests {
    private static let outside = CGPoint(x: -99_999, y: -99_999)
    private static let dialog = PendingPrompt.choices(id: "q1", questions: [
        ChoiceQuestion(text: "어느 쪽으로 할까요?", header: nil, multiSelect: false, options: [
            ChoiceOption(label: "첫째", description: nil, hasPreview: false),
            ChoiceOption(label: "둘째", description: nil, hasPreview: false),
        ]),
    ])

    private static func session(
        _ id: String, _ status: AgentStatus, prompt: PendingPrompt? = nil, activity: TimeInterval = 0
    ) -> AgentSession {
        AgentSession(
            key: SessionKey(providerId: "changing", sessionId: id), agentName: "Claude", title: id, cwd: "/demo/web-app",
            status: status, waitReason: status == .waiting ? .question : nil, statusSince: Date(timeIntervalSince1970: 0),
            isStale: false, lastActivityAt: Date(timeIntervalSince1970: activity), terminalApp: .unknown, locator: .none, prompt: prompt
        )
    }

    @MainActor private final class Rig {
        let model: AppModel
        let replies: ReplyCenter
        let controller: PanelController
        private let provider = ChangingProvider()
        var mouse = ReplyPanelTests.outside
        var isMouseDown = false

        init(_ sessions: [AgentSession], reply: [String: String] = [:]) async {
            _ = NSApplication.shared
            let environment = reply.merging(["AGENT_FLOAT_FAKE_REPLY_STAGE_DELAY": "0.01"]) { given, _ in given }
            model = AppModel(
                store: SessionStore(providers: [provider]), navigators: NavigatorRegistry([]), focusProbes: [], activator: AppActivator()
            )
            replies = ReplyCenter(backend: FakeReplyBackend.make(environment))
            controller = PanelController(model: model, replies: replies)
            replies.onFailuresChange = { [weak model] in model?.setFailures($0) }
            controller.debugHoldsReply = true
            controller.pointer = PointerState(location: { [weak self] in self?.mouse ?? ReplyPanelTests.outside },
                                              isPrimaryDown: { [weak self] in self?.isMouseDown ?? false })
            // The saved position outlives a test; start every one at the same corner.
            controller.resetPosition()
            await update(sessions)
        }

        func update(_ sessions: [AgentSession]) async {
            provider.set(sessions)
            await model.refresh()
        }

        func openReply(_ id: String) throws {
            controller.presentation.openReply?(try #require(model.sessions.first { $0.key.sessionId == id }))
        }

        func drag(to origin: CGPoint) {
            NotificationCenter.default.post(name: NSWindow.willMoveNotification, object: controller.panel)
            controller.panel.setFrameOrigin(origin)
        }

        func putMouseOnPanel() {
            mouse = CGPoint(x: controller.panel.frame.midX, y: controller.panel.frame.maxY - 10)
        }
    }

    private static func wait(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    @Test func closingAReplyWithTheMouseElsewhereCollapsesThePanel() async throws {
        let rig = await Rig([Self.session("a", .waiting, prompt: Self.dialog)])
        rig.controller.debugExpand()
        try rig.openReply("a")
        await Self.wait(0.1)
        #expect(rig.model.isExpanded)

        rig.controller.presentation.replyActions.back()
        await Self.wait(Motion.collapseDelay + 0.3)

        #expect(!rig.model.isExpanded)
    }

    @Test func closingAReplyUnderTheMouseKeepsTheList() async throws {
        let rig = await Rig([Self.session("a", .waiting, prompt: Self.dialog)])
        rig.controller.debugExpand()
        try rig.openReply("a")
        rig.putMouseOnPanel()

        rig.controller.presentation.replyActions.back()
        await Self.wait(Motion.collapseDelay + 0.3)

        #expect(rig.model.isExpanded)
    }

    @Test func refreshDuringADragLeavesThePillUnderTheMouse() async {
        let rig = await Rig([Self.session("a", .running)])
        let start = rig.controller.panel.frame
        rig.isMouseDown = true
        rig.drag(to: CGPoint(x: start.minX - 200, y: start.minY - 150))
        let dragged = rig.controller.panel.frame.origin

        // A growing transcript alone is enough to refresh the model.
        await rig.update([Self.session("a", .running, activity: 5)])
        #expect(rig.controller.panel.frame.origin == dragged)

        // The summary also grows before the drop.
        await rig.update([Self.session("a", .running, activity: 5), Self.session("b", .waiting)])
        #expect(rig.controller.panel.frame.origin == dragged)

        rig.isMouseDown = false
        await Self.wait(0.7)
        #expect(rig.controller.panel.frame.maxY == dragged.y + start.height)
        #expect(abs(rig.controller.panel.frame.maxX - (dragged.x + start.width)) < 1)
        #expect(rig.controller.panel.frame.width > start.width)
        #expect(rig.controller.presentation.pillWidth == rig.controller.panel.frame.width)
        rig.controller.resetPosition()
    }

    @Test func replyOpensInPlaceAfterDraggingTheListAcrossTheScreen() async throws {
        let rig = await Rig([Self.session("a", .waiting, prompt: Self.dialog)])
        rig.controller.debugExpand()
        let visible = try #require(NSScreen.screens.first).visibleFrame
        rig.drag(to: CGPoint(x: visible.minX + 100, y: rig.controller.panel.frame.minY))
        rig.putMouseOnPanel()
        await Self.wait(0.5)
        let before = rig.controller.panel.frame

        try rig.openReply("a")

        // The panel hangs from its right corner, so only the left side may move.
        #expect(rig.controller.panel.frame.maxX == before.maxX)
        #expect(rig.controller.panel.frame.maxY == before.maxY)
        rig.controller.debugCollapse()
        rig.controller.resetPosition()
    }

    @Test func expandingAgainWhileAReplyCollapsesUsesTheListWidth() async throws {
        let rig = await Rig([Self.session("a", .waiting, prompt: Self.dialog)])
        rig.controller.debugExpand()
        try rig.openReply("a")
        #expect(rig.controller.presentation.panelWidth == ReplyLayout.width)

        rig.controller.debugCollapse()
        rig.controller.debugExpand()

        #expect(rig.controller.presentation.panelWidth == Layout.panelWidth)
        #expect(rig.controller.panel.frame.width == Layout.panelWidth)
    }

    /// The failure mark lives as long as its session, also while the panel is collapsed (v1.2 design §4.7).
    @Test func failureDoesNotReturnWithAResumedSession() async throws {
        let waiting = Self.session("a", .waiting, prompt: Self.dialog), other = Self.session("b", .running)
        let rig = await Rig([waiting, other], reply: ["AGENT_FLOAT_FAKE_REPLY": "mismatch"])
        rig.controller.debugExpand()
        try rig.openReply("a")
        rig.replies.choose(0)
        rig.replies.send()
        await Self.wait(0.3)
        rig.controller.debugCollapse()
        #expect(rig.model.summary.failed == 1)

        await rig.update([other])
        await rig.update([Self.session("a", .running), other])

        #expect(rig.model.summary.failed == 0)
        #expect(rig.model.failedSessions.isEmpty)
    }

    /// The row grows while sending and shrinks for the result; the panel must fit each state, not the one before it.
    @Test func inlineReplyFitsEachState() async throws {
        let rig = await Rig([Self.session("a", .waiting, prompt: Self.dialog), Self.session("b", .running)], reply: ["AGENT_FLOAT_FAKE_REPLY_STAGE_DELAY": "0.1"])
        rig.controller.presentation.replyPlacement = .inline
        rig.controller.debugExpand()
        func needed() -> CGFloat {
            let inline = InlineReply(center: rig.replies, actions: rig.controller.presentation.replyActions)
            let list = NSHostingView(rootView: ListMeasure(
                groups: rig.model.groups, unseen: [], inline: inline, width: ReplyLayout.width - Layout.panelPadding * 2
            ))
            return Layout.panelChromeHeight + ceil(list.fittingSize.height)
        }
        try rig.openReply("a")
        rig.replies.choose(0)
        let editing = rig.controller.presentation.panelHeight
        #expect(editing == needed())

        rig.replies.send()
        let sending = rig.controller.presentation.panelHeight
        #expect(sending == needed())
        #expect(sending > editing)

        await Self.wait(0.7)
        guard case .result(.delivered) = rig.replies.phase else {
            Issue.record("보낸 결과가 나와야 함: \(rig.replies.phase)")
            return
        }
        #expect(rig.controller.presentation.panelHeight == needed())
        #expect(rig.controller.presentation.panelHeight < editing)
        rig.controller.debugCollapse()
    }

    /// A reply that grows must extend downward; the panel once dropped by half the growth and slid back up.
    @Test func growingKeepsThePanelAtTheTop() async throws {
        let rig = await Rig([Self.session("a", .waiting, prompt: Self.dialog), Self.session("b", .running)], reply: ["AGENT_FLOAT_FAKE_REPLY_STAGE_DELAY": "0.3"])
        rig.controller.debugExpand()
        await Self.wait(0.6)
        try rig.openReply("a")
        await Self.wait(0.6)
        rig.replies.choose(0)
        await Self.wait(0.3)
        let before = rig.controller.panel.frame.height

        rig.controller.presentation.replyActions.primary()
        #expect(rig.controller.panel.frame.height > before)
        let root = try #require(rig.controller.hostingView.layer)
        var lowest: CGFloat = 0
        for _ in 0..<6 {
            await Self.wait(0.03)
            for layer in root.sublayers ?? [] {
                let frame = layer.convert(layer.bounds, to: root)
                lowest = max(lowest, root.isGeometryFlipped || root.contentsAreFlipped() ? frame.minY : root.bounds.height - frame.maxY)
            }
        }
        #expect(lowest < 1)
        rig.controller.debugCollapse()
    }

    /// The window must stay tall until the panel has shrunk inside it, or it cuts off the bottom edge and the buttons.
    @Test func shrinkingKeepsTheWindowUntilThePanelSettles() async throws {
        let rig = await Rig([Self.session("a", .waiting, prompt: Self.dialog), Self.session("b", .running)], reply: ["AGENT_FLOAT_FAKE_REPLY_STAGE_DELAY": "0.15"])
        rig.controller.debugExpand()
        await Self.wait(0.6)
        try rig.openReply("a")
        await Self.wait(0.6)
        rig.replies.choose(0)
        rig.controller.presentation.replyActions.primary()
        let sending = rig.controller.presentation.panelHeight

        for _ in 0..<300 where rig.controller.presentation.panelHeight >= sending { await Self.wait(0.005) }
        #expect(rig.controller.presentation.panelHeight < sending)
        #expect(rig.controller.panel.frame.height == sending)
        await Self.wait(0.9)
        #expect(rig.controller.panel.frame.height == rig.controller.presentation.panelHeight)
        rig.controller.debugCollapse()
    }

    /// The field is the last thing in the scrolling part, which cut off the lower side of its focus ring.
    @Test func focusRingIsCompleteBelowTheField() async throws {
        let prompt = PendingPrompt.text(id: "t1", message: "진행할까요?")
        let rig = await Rig([Self.session("a", .waiting, prompt: prompt)])
        rig.controller.debugExpand()
        await Self.wait(0.6)
        try rig.openReply("a")
        await Self.wait(0.6)
        let session = try #require(rig.replies.openSession)
        let height = rig.controller.presentation.listHeight
        let view = NSHostingView(rootView: ReplyScreen(center: rig.replies, session: session, actions: ReplyActions(), height: height)
            .frame(width: ReplyLayout.width).background(Color.white).environment(\.colorScheme, .light))
        view.frame = CGRect(x: 0, y: 0, width: ReplyLayout.width, height: height)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        func field(in view: NSView) -> NSView? {
            view is NSTextField || view is NSTextView ? view : view.subviews.lazy.compactMap(field).first
        }
        #expect(window.makeFirstResponder(try #require(field(in: view))))
        await Self.wait(0.3)
        let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        // Blue rows down the middle of the field, clear of the text and the button: the ring's upper and lower sides.
        let scale = CGFloat(picture.pixelsHigh) / height
        let blue = (0..<Int((height - ReplyFooter.height + 6) * scale)).filter { y in
            guard let color = picture.colorAt(x: Int(150 * scale), y: y)?.usingColorSpace(.sRGB) else { return false }
            return color.blueComponent - color.redComponent > 0.2
        }
        let sides = blue.reduce(into: [[Int]]()) { sides, row in
            if let last = sides.last?.last, row - last <= 4 { sides[sides.count - 1].append(row) } else { sides.append([row]) }
        }
        #expect(sides.map(\.count) == [sides.first?.count, sides.first?.count], "ring rows: \(blue)")
        rig.controller.debugCollapse()
    }

    /// A scrolling part that came to rest scrolled sideways by a fraction of a point, which blurs its text on 1x displays.
    @Test(arguments: [ReplyPlacement.panel, .inline]) func contentRestsOnWholePoints(placement: ReplyPlacement) async throws {
        let rig = await Rig([Self.session("a", .waiting, prompt: Self.dialog), Self.session("b", .running)])
        rig.controller.presentation.replyPlacement = placement
        func sideways() -> [CGFloat] {
            func clips(in view: NSView) -> [NSClipView] {
                (view as? NSClipView).map { [$0] } ?? view.subviews.flatMap(clips)
            }
            return clips(in: rig.controller.hostingView).map { ($0.bounds.minX * 1000).rounded() / 1000 }
        }
        rig.controller.debugExpand()
        rig.putMouseOnPanel()
        await Self.wait(0.9)
        #expect(sideways() == [0], "list")
        try rig.openReply("a")
        await Self.wait(0.9)
        #expect(sideways() == [0], "reply")
        rig.controller.presentation.replyActions.back()
        await Self.wait(0.9)
        #expect(sideways() == [0], "list again")
        rig.controller.debugCollapse()
        await Self.wait(0.7)
    }

    /// Clicking Send does not end Hangul composition, and SwiftUI stores the text only once it ends.
    @Test func sendingCommitsTheSyllableBeingComposed() async throws {
        let rig = await Rig([Self.session("a", .waiting, prompt: Self.dialog)])
        rig.controller.debugExpand()
        try rig.openReply("a")
        let field = NSTextView(frame: CGRect(x: 0, y: 0, width: 100, height: 20))
        rig.controller.panel.contentView?.addSubview(field)
        rig.controller.panel.makeFirstResponder(field)
        field.insertText("진행하지 마", replacementRange: NSRange(location: NSNotFound, length: 0))
        field.setMarkedText("요", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(field.hasMarkedText())

        rig.controller.presentation.replyActions.primary()

        #expect(!field.hasMarkedText())
        #expect(field.string == "진행하지 마요")
        rig.controller.debugCollapse()
    }

    /// Few lines and characters can still wrap past the visible height; the missing start must be announced.
    @Test func aTallTailOffersTheWholeMessage() {
        let message = String(repeating: "재시도 간격을 늘리고 세 번 실패하면 안내를 띄우도록 바꿨습니다. ", count: 10) + "\n이대로 진행할까요?"
        let tail = MessageTail.tail(of: message)
        let text = NSHostingView(rootView: Text(tail.text).font(.system(size: 12.5)).lineSpacing(5)
            .fixedSize(horizontal: false, vertical: true).frame(width: 268))
        #expect(!tail.isTruncated)
        #expect(MessageTail.isCut(tail, naturalHeight: text.fittingSize.height))
        #expect(!MessageTail.isCut(MessageTail.tail(of: "진행할까요?"), naturalHeight: 20))
    }

    @Test func theOnlySessionEndingShowsTheNoticeBeforeCollapsing() async throws {
        let rig = await Rig([Self.session("a", .waiting, prompt: Self.dialog)])
        rig.controller.debugExpand()
        try rig.openReply("a")

        await rig.update([])
        #expect(rig.model.isExpanded)
        #expect(rig.replies.notice != nil)

        await Self.wait(1.4)
        #expect(!rig.model.isExpanded)
        #expect(rig.replies.openKey == nil)
    }
}
