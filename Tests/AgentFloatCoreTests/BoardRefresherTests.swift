import Foundation
import Synchronization
import Testing
@testable import AgentFloatCore

/// Drive time and command results by hand; nothing here waits for a real interval.
@MainActor
private final class BoardHarness {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
    private(set) var commands: [String] = []
    private(set) var mostAtOnce = 0
    private(set) var delays: [TimeInterval] = []
    private var results: [CheckedContinuation<Data, any Error>] = []
    private var sleepers: [Int: CheckedContinuation<Void, any Error>] = [:]
    private let cancellations = Mutex(0)
    lazy var refresher = BoardRefresher(
        run: { [weak self] in try await self?.run($0) ?? Data() },
        now: { [weak self] in self?.date ?? .distantPast },
        sleep: { [weak self] in try await self?.sleep($0) }
    )

    nonisolated static func json(_ id: String = "a") -> String {
        #"{"version":1,"items":[{"id":"\#(id)","title":"\#(id)"}]}"#
    }

    var hasTimer: Bool { !sleepers.isEmpty }
    var cancelled: Int { cancellations.withLock { $0 } }

    /// Like the real runner, stay busy after cancellation until the process is gone.
    private func run(_ command: String) async throws -> Data {
        commands.append(command)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                results.append($0)
                mostAtOnce = max(mostAtOnce, results.count)
            }
        } onCancel: {
            cancellations.withLock { $0 += 1 }
        }
    }

    private func sleep(_ seconds: TimeInterval) async throws {
        delays.append(seconds)
        let id = delays.count
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { sleepers[id] = $0 }
        } onCancel: {
            Task { @MainActor in self.sleepers.removeValue(forKey: id)?.resume(throwing: CancellationError()) }
        }
    }

    /// Wait until the refresher's own view of its run and timer matches what reached this harness.
    private func settle() async {
        // An unwanted extra run needs a few hops to arrive; without this pause "nothing ran" would pass too early.
        try? await Task.sleep(for: .milliseconds(10))
        let deadline = ContinuousClock.now + .seconds(10)
        while refresher.isReading != !results.isEmpty || refresher.hasTimer != hasTimer {
            guard ContinuousClock.now < deadline else { Issue.record("the refresher did not settle"); return }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    func finish(_ output: String = BoardHarness.json()) async {
        await end { $0.resume(returning: Data(output.utf8)) }
    }

    func fail() async {
        await end { $0.resume(throwing: BoardReadError.timedOut) }
    }

    private func end(_ resume: (CheckedContinuation<Data, any Error>) -> Void) async {
        guard !results.isEmpty else { Issue.record("no command is running"); return }
        resume(results.removeFirst())
        await settle()
    }

    /// Advance to the pending timer's deadline and fire it.
    func fireTimer() async {
        guard let (id, sleeper) = sleepers.first else { Issue.record("no timer is pending"); return }
        date += delays[id - 1]
        sleepers[id] = nil
        sleeper.resume()
        await settle()
    }

    func set(_ command: String?) async {
        refresher.setCommand(command)
        await settle()
    }

    func expand(_ expanded: Bool) async {
        refresher.setExpanded(expanded)
        await settle()
    }
}

@MainActor @Suite struct BoardRefresherTests {
    private let harness = BoardHarness()

    @Test(arguments: [nil, "", "  \n "] as [String?])
    func offNeverRunsOrSchedulesAnything(_ command: String?) async {
        await harness.set(command)
        await harness.expand(true)
        harness.date += 10_000
        await harness.expand(false)
        await harness.expand(true)
        #expect(harness.commands.isEmpty)
        #expect(harness.delays.isEmpty)
        #expect(harness.refresher.content == nil)
    }

    @Test func readsOnceWhenACommandIsSet() async {
        await harness.set(" status --json ")
        #expect(harness.commands == ["status --json"])
        // Nothing is known until the first read ends.
        #expect(harness.refresher.content == nil)
        await harness.finish()
        #expect(harness.commands.count == 1)
        #expect(harness.refresher.content?.items.map(\.id) == ["a"])
        #expect(harness.refresher.content?.isStale == false)
    }

    @Test func expandingReadsAgainOnlyAfterSixtySeconds() async {
        await harness.set("status")
        await harness.finish()

        harness.date += 60
        await harness.expand(true)
        #expect(harness.commands.count == 1)
        await harness.expand(false)

        harness.date += 1
        await harness.expand(true)
        #expect(harness.commands.count == 2)
    }

    @Test func expandingAfterAFailureReadsAgainOnceTheLastSuccessIsOld() async {
        await harness.set("status")
        await harness.fail()
        await harness.expand(true)
        #expect(harness.commands.count == 2)
    }

    @Test func aClockSetBackDoesNotFreezeTheBoard() async {
        await harness.set("status")
        await harness.finish()
        harness.date -= 86_400
        await harness.expand(true)
        #expect(harness.commands.count == 2)
    }

    @Test func collapsedPanelReadsEveryFiveMinutes() async {
        await harness.set("status")
        await harness.finish()
        #expect(harness.delays == [300])
        await harness.fireTimer()
        #expect(harness.commands.count == 2)
        await harness.fail()
        // A failed read waits for the next turn instead of retrying at once.
        #expect(harness.delays == [300, 300])
        await harness.fireTimer()
        #expect(harness.commands.count == 3)
    }

    @Test func expandedPanelHasNoTimerAndCollapsingResumesTheRemainingWait() async {
        await harness.set("status")
        await harness.finish()
        await harness.expand(true)
        #expect(!harness.hasTimer)

        harness.date += 40
        await harness.expand(false)
        #expect(harness.delays.last == 260)
        #expect(harness.commands.count == 1)
    }

    @Test func neverRunsTwoAtOnce() async {
        await harness.set("status")
        await harness.expand(true)
        await harness.expand(false)
        await harness.set("status")
        await harness.expand(true)
        #expect(harness.commands.count == 1)
        await harness.finish()
        #expect(harness.commands.count == 1)
        #expect(harness.mostAtOnce == 1)
    }

    @Test func changingTheCommandWaitsForTheOldRunAndIgnoresItsResult() async {
        await harness.set("old")
        await harness.finish(BoardHarness.json("old"))
        harness.date += 61
        await harness.expand(true)
        await harness.set("new")
        // Another command's data is not this command's last good data.
        #expect(harness.refresher.content == nil)
        #expect(harness.commands == ["old", "old"])
        #expect(harness.cancelled == 1)

        await harness.finish(BoardHarness.json("late"))
        #expect(harness.refresher.content == nil)
        #expect(harness.commands == ["old", "old", "new"])
        #expect(harness.mostAtOnce == 1)

        await harness.finish(BoardHarness.json("new"))
        #expect(harness.refresher.content?.items.map(\.id) == ["new"])
    }

    @Test func clearingTheCommandCancelsTheRunAndStopsEverything() async {
        await harness.set("status")
        await harness.finish()
        await harness.fireTimer()
        await harness.set("")
        #expect(harness.cancelled == 1)
        #expect(harness.refresher.content == nil)
        await harness.finish()
        #expect(harness.refresher.content == nil)
        #expect(!harness.hasTimer)
        #expect(harness.commands.count == 2)
    }

    @Test func failureKeepsTheLastGoodDataAndRecoveryClearsTheMark() async {
        await harness.set("status")
        await harness.finish(BoardHarness.json("good"))
        let good = harness.refresher.content?.snapshot

        await harness.fireTimer()
        await harness.fail()
        #expect(harness.refresher.content == BoardContent(snapshot: good, isStale: true))

        await harness.fireTimer()
        await harness.finish(#"{"version":2,"items":[]}"#)
        #expect(harness.refresher.content == BoardContent(snapshot: good, isStale: true))

        await harness.fireTimer()
        await harness.finish(BoardHarness.json("fresh"))
        #expect(harness.refresher.content?.items.map(\.id) == ["fresh"])
        #expect(harness.refresher.content?.isStale == false)
    }

    @Test func reportsEachChangeOnce() async {
        var changes: [BoardContent?] = []
        harness.refresher.onChange = { changes.append($0) }
        await harness.set("status")
        await harness.fail()
        await harness.fireTimer()
        await harness.fail()
        #expect(changes == [BoardContent(snapshot: nil, isStale: true)])
    }
}
