import Foundation
import Synchronization
import Testing
@testable import AgentFloatCore

/// Return screens based on sent-input count and record each input.
private final class ScriptedConsole: TerminalConsole, Sendable {
    let promptCheck: PromptCheck
    private let verdict: ConsoleAvailability
    private let screens: @Sendable (Int) throws -> ConsoleScreen
    private let sent = Mutex<[ConsoleInput]>([])

    init(
        promptCheck: PromptCheck = .beforeTyping, verdict: ConsoleAvailability = .ready,
        screens: @escaping @Sendable (Int) throws -> ConsoleScreen
    ) {
        self.promptCheck = promptCheck
        self.verdict = verdict
        self.screens = screens
    }

    var inputs: [ConsoleInput] { sent.withLock { $0 } }

    func handles(_ session: AgentSession) -> Bool { true }
    func availability(of session: AgentSession) async -> ConsoleAvailability { verdict }
    func readScreen(of session: AgentSession) async throws -> ConsoleScreen {
        try screens(sent.withLock { $0.count })
    }
    func send(_ input: ConsoleInput, to session: AgentSession) async throws {
        sent.withLock { $0.append(input) }
    }
}

private struct ReadFailure: Error {}

private let promptId = "toolu_01"
private let choicePrompt = PendingPrompt.choices(id: promptId, questions: [expiryQuestion])
private let timing = DeliveryTiming(stepTimeout: .milliseconds(50), pollInterval: .milliseconds(5), recordTimeout: .milliseconds(100))

private func waitingSession(prompt: PendingPrompt = choicePrompt, status: AgentStatus = .waiting) -> AgentSession {
    AgentSession(
        key: SessionKey(providerId: "claude-code", sessionId: "s1"),
        agentName: "Claude",
        title: "캐시 만료 정책 정리",
        cwd: "/Users/me/work",
        status: status,
        waitReason: status == .waiting ? .question : nil,
        statusSince: Date(timeIntervalSince1970: 1_800_000_000),
        isStale: false,
        lastActivityAt: nil,
        terminalApp: .other("tmux"),
        locator: .tmux(socket: "/private/tmp/tmux-501/default", paneId: "%7", pid: 4242),
        prompt: status == .waiting ? prompt : nil
    )
}

private func sequence(_ names: [String]) throws -> @Sendable (Int) throws -> ConsoleScreen {
    let screens = try names.map(screenFixture)
    return { screens[min($0, screens.count - 1)] }
}

/// Generate an n-option dialog with varying focus.
private func manyOptionScreen(count: Int, focus: Int) -> ConsoleScreen {
    var lines = [String(repeating: "─", count: 40), " ☐ 고르기", "", "열 개 중 고르세요", ""]
    for index in 0..<count {
        lines.append((index == focus ? "❯ " : "  ") + "\(index + 1). 선택지 \(index + 1)")
    }
    lines += ["  \(count + 1). Type something.", String(repeating: "─", count: 40), "  \(count + 2). Chat about this", "", "Enter to select · ↑/↓ to navigate · Esc to cancel"]
    return ConsoleScreen(lines: lines, faint: nil, composerDraft: nil)
}

/// Focus only the numbered row matching the requested index.
private func refocus(_ screen: ConsoleScreen, toRow number: Int) -> ConsoleScreen {
    let lines = screen.lines.map { line -> String in
        guard let marker = line.first, marker == "❯" || marker == " ",
              let match = line.dropFirst().drop(while: { $0 == " " }).prefixMatch(of: #/(\d+)\. /#) else { return line }
        let rest = line.dropFirst().drop(while: { $0 == " " })
        return (Int(match.output.1) == number ? "❯ " : "  ") + rest
    }
    return ConsoleScreen(lines: lines, faint: nil, composerDraft: nil)
}

private final class Stages: Sendable {
    private let log = Mutex<[DeliveryStage]>([])
    func append(_ stage: DeliveryStage) { log.withLock { $0.append(stage) } }
    var all: [DeliveryStage] { log.withLock { $0 } }
}

private func deliver(
    _ draft: ReplyDraft,
    console: ScriptedConsole,
    sessions: [AgentSession] = [waitingSession()],
    record: RecordedAnswer? = nil,
    prompt: PendingPrompt = choicePrompt,
    timing: DeliveryTiming = timing,
    stages: Stages = Stages()
) async -> DeliveryOutcome {
    let delivery = ReplyDelivery(
        currentSessions: { sessions },
        consoles: ConsoleRegistry([console]),
        answers: { key, id in key.sessionId == "s1" && id == prompt.id ? record : nil },
        timing: timing
    )
    return await delivery.deliver(draft, prompt: prompt, session: waitingSession(prompt: prompt)) { stages.append($0) }
}

@Suite struct ReplyDeliveryTests {
    private let question = expiryQuestion.text

    @Test func deliversSingleChoice() async throws {
        let console = ScriptedConsole(screens: try sequence(["choice-single-focus0.txt", "choice-single-focus1.txt", "prompt-busy.txt"]))
        let stages = Stages()
        let outcome = await deliver(.choices([.option(1)]), console: console, record: .choices([question: "고정 10분 유지"]), stages: stages)
        #expect(outcome == .delivered(.choices([question: "고정 10분 유지"])))
        #expect(console.inputs == [.key(.down), .key(.enter)])
        #expect(stages.all == [.sameQuestion, .screen, .typing, .record])
    }

    @Test func deliversOtherText() async throws {
        let start = try screenFixture("choice-single-focus0.txt")
        let screens = [
            start, refocus(start, toRow: 2), refocus(start, toRow: 3),
            try screenFixture("choice-other-focused-empty.txt"), try screenFixture("choice-other-typed.txt"), try screenFixture("prompt-busy.txt"),
        ]
        let console = ScriptedConsole { screens[min($0, screens.count - 1)] }
        let outcome = await deliver(.choices([.other("잠시 대기")]), console: console, record: .choices([question: "잠시 대기"]))
        #expect(outcome == .delivered(.choices([question: "잠시 대기"])))
        #expect(console.inputs == [.key(.down), .key(.down), .key(.down), .text("잠시 대기"), .key(.enter)])
    }

    // MARK: "Ask" layout (2.1.356)

    private static func ask(_ text: String, _ labels: [String], multiSelect: Bool = false) -> ChoiceQuestion {
        ChoiceQuestion(text: text, header: nil, multiSelect: multiSelect, options: labels.map {
            ChoiceOption(label: $0, description: nil, hasPreview: false)
        })
    }

    private static let fields = ask("색인에 넣을 필드를 고르세요", ["제목", "본문", "태그"], multiSelect: true)
    private static let order = ask("어느 쪽을 먼저 배포할까요?", ["서버 먼저", "동시에"])
    private static let cadence = ask("색인을 얼마나 자주 다시 만들까요?", ["매일", "매주"])

    /// A lone multi-select question has no confirmation screen, so its Submit row ends the dialog.
    @Test func deliversALoneMultiSelectWithoutReview() async throws {
        let prompt = PendingPrompt.choices(id: promptId, questions: [Self.fields])
        let start = try screenFixture("ask-multiselect-focus0.txt")
        func screen(focus: Int, checked: Bool) -> ConsoleScreen {
            ConsoleScreen(lines: start.lines.map { line in
                var line = line.replacingOccurrences(of: "❯", with: " ")
                if checked { line = line.replacingOccurrences(of: "3. [ ]", with: "3. [✔]") }
                let mark = focus == 4 ? "       Submit" : "    \(focus + 1). "
                return line.hasPrefix(mark) ? "  ❯" + line.dropFirst(3) : line
            }, faint: nil, composerDraft: nil)
        }
        let screens = [
            screen(focus: 0, checked: false), screen(focus: 1, checked: false), screen(focus: 2, checked: false),
            screen(focus: 2, checked: true), screen(focus: 3, checked: true), screen(focus: 4, checked: true),
            try screenFixture("prompt-empty.txt"),
        ]
        let console = ScriptedConsole { screens[min($0, screens.count - 1)] }
        let record = RecordedAnswer.choices([Self.fields.text: "태그"])
        let outcome = await deliver(.choices([.options([2])]), console: console, sessions: [waitingSession(prompt: prompt)], record: record, prompt: prompt)
        #expect(outcome == .delivered(record))
        #expect(console.inputs == [.key(.down), .key(.down), .key(.space), .key(.down), .key(.down), .key(.enter)])
    }

    @Test func deliversSeveralAskQuestionsThroughReview() async throws {
        let prompt = PendingPrompt.choices(id: promptId, questions: [Self.order, Self.cadence])
        let console = ScriptedConsole(screens: try sequence([
            "ask-two-questions-q1.txt", "ask-two-questions-q2.txt", "ask-review.txt", "prompt-empty.txt",
        ]))
        let record = RecordedAnswer.choices([Self.order.text: "서버 먼저", Self.cadence.text: "매일"])
        let outcome = await deliver(.choices([.option(0), .option(0)]), console: console, sessions: [waitingSession(prompt: prompt)], record: record, prompt: prompt)
        #expect(outcome == .delivered(record))
        #expect(console.inputs == [.key(.enter), .key(.enter), .key(.enter)])
    }

    /// A frozen terminal must not hold the session's replies forever.
    @Test func aCommandThatNeverReturnsIsGivenUp() async {
        struct FrozenConsole: TerminalConsole {
            let promptCheck = PromptCheck.beforeTyping
            func handles(_ session: AgentSession) -> Bool { true }
            func availability(of session: AgentSession) async -> ConsoleAvailability { .ready }
            func readScreen(of session: AgentSession) async throws -> ConsoleScreen {
                try await Task.sleep(for: .seconds(60))
                throw CancellationError()
            }
            func send(_ input: ConsoleInput, to session: AgentSession) async throws {}
        }
        var limited = timing
        limited.commandTimeout = .milliseconds(50)
        let delivery = ReplyDelivery(
            currentSessions: { [waitingSession()] }, consoles: ConsoleRegistry([FrozenConsole()]), answers: { _, _ in nil }, timing: limited
        )
        let started = ContinuousClock.now
        let outcome = await delivery.deliver(.choices([.option(0)]), prompt: choicePrompt, session: waitingSession()) { _ in }
        #expect(outcome == .notSent(.unreadableScreen))
        #expect(ContinuousClock.now - started < .seconds(10))
    }

    @Test func answeredMeanwhileSendsNothing() async throws {
        let console = ScriptedConsole(screens: try sequence(["choice-single-focus0.txt"]))
        let outcome = await deliver(.choices([.option(1)]), console: console, sessions: [waitingSession(status: .running)])
        #expect(outcome == .notSent(.alreadyAnswered))
        #expect(console.inputs.isEmpty)
    }

    @Test func changedQuestionSendsNothing() async throws {
        let console = ScriptedConsole(screens: try sequence(["choice-single-focus0.txt"]))
        let newer = PendingPrompt.choices(id: "toolu_99", questions: [expiryQuestion])
        let outcome = await deliver(.choices([.option(1)]), console: console, sessions: [waitingSession(prompt: newer)])
        #expect(outcome == .notSent(.questionChanged))
        #expect(console.inputs.isEmpty)
    }

    @Test func endedSessionSendsNothing() async throws {
        let console = ScriptedConsole(screens: try sequence(["choice-single-focus0.txt"]))
        #expect(await deliver(.choices([.option(1)]), console: console, sessions: []) == .notSent(.sessionEnded))
        #expect(console.inputs.isEmpty)
    }

    @Test func terminalDraftSendsNothing() async throws {
        let console = ScriptedConsole(screens: try sequence(["choice-other-typed.txt"]))
        #expect(await deliver(.choices([.option(1)]), console: console) == .notSent(.terminalDraft))
        #expect(console.inputs.isEmpty)
    }

    @Test func orcaComposerDraftSendsNothing() async throws {
        let base = try screenFixture("choice-single-focus0.txt")
        let console = ScriptedConsole { _ in ConsoleScreen(lines: base.lines, faint: nil, composerDraft: "x") }
        #expect(await deliver(.choices([.option(1)]), console: console) == .notSent(.terminalDraft))
        #expect(console.inputs.isEmpty)
    }

    @Test func unreadableScreenSendsNothing() async {
        let console = ScriptedConsole { _ in throw ReadFailure() }
        #expect(await deliver(.choices([.option(1)]), console: console) == .notSent(.unreadableScreen))
        #expect(console.inputs.isEmpty)
    }

    @Test func readOnlySendsNothing() async throws {
        let console = ScriptedConsole(verdict: .readOnly(.hiddenTab), screens: try sequence(["choice-single-focus0.txt"]))
        #expect(await deliver(.choices([.option(1)]), console: console) == .notSent(.readOnly(.hiddenTab)))
        #expect(console.inputs.isEmpty)
    }

    @Test func unexpectedFirstScreenSendsNothing() async throws {
        let console = ScriptedConsole(screens: try sequence(["prompt-empty.txt"]))
        #expect(await deliver(.choices([.option(1)]), console: console) == .notSent(.unexpectedScreen))
        #expect(console.inputs.isEmpty)
    }

    @Test func typingInTerminalMidwayStops() async throws {
        let console = ScriptedConsole(screens: try sequence(["choice-single-focus0.txt", "choice-other-typed-unfocused.txt"]))
        guard case .stopped = await deliver(.choices([.option(1)]), console: console) else {
            Issue.record("사용자가 터미널에 쓰기 시작하면 멈춰야 함")
            return
        }
        #expect(console.inputs == [.key(.down)])
    }

    /// Ghostty's osascript/Accessibility reads may fail transiently; retry within the deadline (final review M2).
    @Test func oneFailedReadAfterAKeyIsRetried() async throws {
        let start = try screenFixture("choice-single-focus0.txt")
        let busy = try screenFixture("prompt-busy.txt")
        let failedOnce = Mutex(false)
        let console = ScriptedConsole { sent in
            guard sent > 0 else { return start }
            let fails = failedOnce.withLock { failed in
                defer { failed = true }
                return !failed
            }
            if fails { throw ReadFailure() }
            return busy
        }
        let answer = "읽은 때부터 다시 세기 (Recommended)"
        // Concurrent tests may delay a retry beyond 50 ms; allow slack while successful checks still finish immediately.
        let roomy = DeliveryTiming(stepTimeout: .seconds(2), pollInterval: .milliseconds(5), recordTimeout: .seconds(2))
        let outcome = await deliver(.choices([.option(0)]), console: console, record: .choices([question: answer]), timing: roomy)
        #expect(outcome == .delivered(.choices([question: answer])))
    }

    @Test func screenThatStaysUnreadableStops() async throws {
        let start = try screenFixture("choice-single-focus0.txt")
        let console = ScriptedConsole { sent in
            guard sent > 0 else { return start }
            throw ReadFailure()
        }
        #expect(await deliver(.choices([.option(0)]), console: console) == .stopped(stage: "Screen could not be read again"))
    }

    @Test func unchangedScreenAfterKeyStops() async throws {
        let console = ScriptedConsole(screens: try sequence(["choice-single-focus0.txt"]))
        guard case .stopped = await deliver(.choices([.option(1)]), console: console) else {
            Issue.record("키가 먹지 않으면 멈춰야 함")
            return
        }
        #expect(console.inputs == [.key(.down)])
    }

    @Test func wrongRecordIsMismatch() async throws {
        let console = ScriptedConsole(screens: try sequence(["choice-single-focus0.txt", "prompt-busy.txt"]))
        let outcome = await deliver(.choices([.option(0)]), console: console, record: .choices([question: "고정 10분 유지"]))
        #expect(outcome == .mismatched(
            sent: .choices([question: "읽은 때부터 다시 세기 (Recommended)"]),
            recorded: .choices([question: "고정 10분 유지"])
        ))
    }

    @Test func missingRecordTimesOut() async throws {
        let console = ScriptedConsole(screens: try sequence(["choice-single-focus0.txt", "prompt-busy.txt"]))
        let outcome = await deliver(.choices([.option(0)]), console: console, record: nil)
        #expect(outcome == .mismatched(sent: .choices([question: "읽은 때부터 다시 세기 (Recommended)"]), recorded: nil))
    }

    @Test func moveLimitStops() async {
        let options = (1...10).map { ChoiceOption(label: "선택지 \($0)", description: nil, hasPreview: false) }
        let prompt = PendingPrompt.choices(id: promptId, questions: [ChoiceQuestion(text: "열 개 중 고르세요", header: nil, multiSelect: false, options: options)])
        let console = ScriptedConsole { manyOptionScreen(count: 10, focus: min($0, 9)) }
        var limited = timing
        limited.maxMoves = 3
        guard case .stopped = await deliver(.choices([.option(9)]), console: console, sessions: [waitingSession(prompt: prompt)], prompt: prompt, timing: limited) else {
            Issue.record("횟수 상한에서 멈춰야 함")
            return
        }
        #expect(console.inputs.count == 3)
    }

    @Test func neverRetriesAfterStop() async throws {
        let console = ScriptedConsole(screens: try sequence(["choice-single-focus0.txt"]))
        _ = await deliver(.choices([.option(1)]), console: console)
        let afterReturn = console.inputs.count
        try await Task.sleep(for: .milliseconds(100))
        #expect(console.inputs.count == afterReturn)
    }

    /// Orca text-reply flow: hint-only empty composer, typed draft, then absent draft after Enter (S5, 4).
    @Test func deliversBodyReplyThroughOrcaDraft() async {
        let sends = Mutex(0)
        let runner = FakeCommandRunner { call in
            if call.arguments.contains("send") {
                sends.withLock { $0 += 1 }
                return #"{"ok":true,"result":{"send":{"accepted":true}}}"#
            }
            switch sends.withLock({ $0 }) {
            case 0: return orcaScreenJSON(orcaPromptTail("❯\u{a0}Try \"create a util logging.py that...\""))
            case 1: return orcaScreenJSON(orcaPromptTail("❯"), draft: "응, 진행해 줘")
            default: return orcaScreenJSON(orcaPromptTail("❯"))
            }
        }
        let session = AgentSession(
            key: SessionKey(providerId: "claude-code", sessionId: "s1"), agentName: "Claude", title: "캐시 만료 정책 정리", cwd: "/Users/me/work",
            status: .waiting, waitReason: .bodyQuestion, statusSince: Date(timeIntervalSince1970: 1_800_000_000), isStale: false, lastActivityAt: nil,
            terminalApp: .orca, locator: .orca(tabId: "t1", leafId: "l1", handle: "term_00000000-0000-4000-8000-000000000002"), prompt: Self.bodyPrompt
        )
        let delivery = ReplyDelivery(
            currentSessions: { [session] },
            consoles: ConsoleRegistry([OrcaConsole(runner: runner)]),
            answers: { _, _ in .text("응, 진행해 줘") },
            timing: timing
        )
        let outcome = await delivery.deliver(.text("응, 진행해 줘"), prompt: Self.bodyPrompt, session: session) { _ in }
        #expect(outcome == .delivered(.text("응, 진행해 줘")))
        #expect(sends.withLock { $0 } == 2)
    }

    private static let bodyPrompt = PendingPrompt.text(id: "a-9", message: "다음 작업을 진행할까요?")

    @Test func deliversBodyReply() async throws {
        let body = PendingPrompt.text(id: "a-2", message: "다음 작업을 진행할까요?")
        let typed = ConsoleScreen(lines: try screenFixture("prompt-draft.txt").lines.map {
            $0.hasPrefix("❯\u{a0}") ? "❯\u{a0}응, 진행해 줘" : $0
        }, faint: nil, composerDraft: nil)
        let empty = try screenFixture("prompt-empty.ansi")
        let console = ScriptedConsole { [empty, typed, empty][min($0, 2)] }
        let outcome = await deliver(.text("응, 진행해 줘"), console: console, sessions: [waitingSession(prompt: body)], record: .text("응, 진행해 줘"), prompt: body)
        #expect(outcome == .delivered(.text("응, 진행해 줘")))
        #expect(console.inputs == [.text("응, 진행해 줘"), .key(.enter)])
    }

    /// Replace only the prompt row, keeping hints as text like a console without faint styling.
    private func promptScreen(_ text: String) throws -> ConsoleScreen {
        ConsoleScreen(lines: try screenFixture("prompt-draft.txt").lines.map {
            $0.hasPrefix("❯\u{a0}") ? "❯\u{a0}" + text : $0
        }, faint: nil, composerDraft: nil)
    }

    /// Ghostty flow: hint, probe character, full answer, then hint after Enter (R78).
    @Test func deliversBodyReplyByProbing() async throws {
        let body = PendingPrompt.text(id: "a-2", message: "다음 작업을 진행할까요?")
        let screens = try ["Try \"안내 문구\"", "응", "응, 진행해 줘", "Try \"안내 문구\""].map(promptScreen)
        let console = ScriptedConsole(promptCheck: .afterTyping) { screens[min($0, 3)] }
        let outcome = await deliver(.text("응, 진행해 줘"), console: console, sessions: [waitingSession(prompt: body)], record: .text("응, 진행해 줘"), prompt: body)
        #expect(outcome == .delivered(.text("응, 진행해 줘")))
        #expect(console.inputs == [.text("응"), .text(", 진행해 줘"), .key(.enter)])
    }

    @Test func probeMatchingSuggestionPrefixStillDelivers() async throws {
        let reply = "짧은 예시를 보여줘"
        let screens = try ["짧은 예시 보여줘", "짧", reply, "Try \"안내 문구\""].map(promptScreen)
        let console = ScriptedConsole(promptCheck: .afterTyping) { screens[min($0, 3)] }
        let outcome = await deliver(.text(reply), console: console, sessions: [waitingSession(prompt: Self.bodyPrompt)], record: .text(reply), prompt: Self.bodyPrompt)
        #expect(outcome == .delivered(.text(reply)))
        #expect(console.inputs == [.text("짧"), .text("은 예시를 보여줘"), .key(.enter)])
    }

    @Test func probeOverTerminalDraftIsErasedAndNotSent() async throws {
        let body = PendingPrompt.text(id: "a-2", message: "다음 작업을 진행할까요?")
        let screens = try ["쓰던 글", "쓰던 글응", "쓰던 글"].map(promptScreen)
        let console = ScriptedConsole(promptCheck: .afterTyping) { screens[min($0, 2)] }
        let outcome = await deliver(.text("응, 진행해 줘"), console: console, sessions: [waitingSession(prompt: body)], prompt: body)
        #expect(outcome == .notSent(.terminalDraft))
        #expect(console.inputs == [.text("응"), .key(.backspace)])
    }

    /// If deletion fails to restore the original text, the remaining character requires terminal inspection.
    @Test func eraseThatLeavesTextStops() async throws {
        let body = PendingPrompt.text(id: "a-2", message: "다음 작업을 진행할까요?")
        let screens = try ["쓰던 글", "쓰던 글응", "쓰던 글응!"].map(promptScreen)
        let console = ScriptedConsole(promptCheck: .afterTyping) { screens[min($0, 2)] }
        let outcome = await deliver(.text("응"), console: console, sessions: [waitingSession(prompt: body)], prompt: body)
        guard case .stopped = outcome else {
            Issue.record("처음 상태가 아니면 멈춤으로 알림: \(outcome)")
            return
        }
        #expect(console.inputs == [.text("응"), .key(.backspace)])
    }
}
