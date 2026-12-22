import Foundation

/// Decide when to run the user's status command and what remains visible after it fails.
/// Without a command it owns no process and no timer, so the feature costs nothing while off.
@MainActor
public final class BoardRefresher {
    /// Data this recent is shown as is when the panel expands.
    static let freshness: TimeInterval = 60
    static let collapsedInterval: TimeInterval = 300

    public private(set) var content: BoardContent?
    public var onChange: ((BoardContent?) -> Void)?

    private let run: @Sendable (String) async throws -> Data
    private let now: () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    private var command: String?
    /// Distinguish the current command's result from one that was still running when the command changed.
    private var commandVersion = 0
    private var isExpanded = false
    private var lastSuccess: Date?
    private var lastAttempt: Date?
    private var reading: Task<Void, Never>?
    private var timer: Task<Void, Never>?

    var isReading: Bool { reading != nil }
    var hasTimer: Bool { timer != nil }

    public init(
        run: @escaping @Sendable (String) async throws -> Data = { try await ShellCommand().run($0) },
        now: @escaping () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0), tolerance: .seconds($0 / 10))
        }
    ) {
        self.run = run
        self.now = now
        self.sleep = sleep
    }

    /// Read immediately so saving shows its effect; an empty command turns the feature off.
    public func setCommand(_ raw: String?) {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fresh = trimmed.isEmpty ? nil : trimmed
        if fresh != command {
            command = fresh
            commandVersion += 1
            lastSuccess = nil
            // The run keeps its slot until its process is gone; finish() then starts the new command.
            reading?.cancel()
            publish(nil)
        }
        stopTimer()
        read()
    }

    public func setExpanded(_ expanded: Bool) {
        guard expanded != isExpanded else { return }
        isExpanded = expanded
        scheduleCollapsedRead()
        if expanded, isOutdated { read() }
    }

    private var isOutdated: Bool {
        guard let lastSuccess else { return true }
        let age = now().timeIntervalSince(lastSuccess)
        // A clock set back would otherwise keep old data "fresh" until it catches up.
        return age > Self.freshness || age < 0
    }

    private func read() {
        guard let command, reading == nil else { return }
        stopTimer()
        let version = commandVersion
        let startedAt = now()
        reading = Task { [weak self, run] in
            let result = await Self.fetch(command, startedAt: startedAt, run: run)
            self?.finish(result, version: version)
        }
    }

    /// Stay off the main actor: a megabyte of JSON would otherwise stall the panel's animation.
    private nonisolated static func fetch(
        _ command: String, startedAt: Date, run: @Sendable (String) async throws -> Data
    ) async -> BoardSnapshot? {
        guard let output = try? await run(command) else { return nil }
        return try? BoardSnapshot.parse(output, readAt: startedAt)
    }

    private func finish(_ snapshot: BoardSnapshot?, version: Int) {
        reading = nil
        guard version == commandVersion else {
            read()
            return
        }
        lastAttempt = now()
        if snapshot != nil { lastSuccess = lastAttempt }
        publish(BoardContent(snapshot: snapshot ?? content?.snapshot, isStale: snapshot == nil))
        scheduleCollapsedRead()
    }

    /// Replace any pending timer; an expanded panel needs none because its data was fresh when it opened.
    private func scheduleCollapsedRead() {
        stopTimer()
        guard command != nil, !isExpanded, reading == nil else { return }
        let elapsed = lastAttempt.map { now().timeIntervalSince($0) } ?? Self.collapsedInterval
        let delay = min(max(Self.collapsedInterval - elapsed, 0), Self.collapsedInterval)
        timer = Task { [weak self, sleep] in
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.read()
        }
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func publish(_ fresh: BoardContent?) {
        guard fresh != content else { return }
        content = fresh
        onChange?(fresh)
    }
}
