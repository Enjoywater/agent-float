import Foundation
import Testing
@testable import AgentFloatCore

/// Time bounds only tell a prompt result from one that waited for the 20 s default timeout or a 30 s helper;
/// they are loose because the suite also runs on busy machines.
@Suite struct ShellCommandTests {
    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("agent-float-\(UUID().uuidString)")
    }

    private func pid(in file: URL) async throws -> Int32 {
        for _ in 0..<200 {
            if let text = try? String(contentsOf: file, encoding: .utf8),
               let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) { return pid }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw BoardReadError.timedOut
    }

    /// Not kill(pid, 0): a dead process answers it until its parent collects it.
    private func isAlive(_ pid: Int32) -> Bool {
        DarwinProcessInspector().isAlive(pid: pid, procStart: nil)
    }

    private func isGone(_ pid: Int32) async throws -> Bool {
        for _ in 0..<100 {
            if !isAlive(pid) { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    @Test func returnsStandardOutputOnly() async throws {
        let output = try await ShellCommand().run("printf 'a b' | tr b c; echo hidden >&2")
        #expect(String(decoding: output, as: UTF8.self) == "a c")
    }

    @Test func nonZeroExitAndSignalsFail() async {
        await #expect(throws: BoardReadError.exited) { try await ShellCommand().run("echo '{}'; exit 3") }
        await #expect(throws: BoardReadError.exited) { try await ShellCommand().run("kill -9 $$") }
        await #expect(throws: BoardReadError.exited) { try await ShellCommand().run("/nonexistent/agent-float-tool") }
    }

    @Test(arguments: [(3, true), (0, false)])
    func onlyAFailedCommandTakesItsHelpersDown(_ code: Int, _ stopsHelper: Bool) async throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let script = "sh -c 'echo $$ > \"\(file.path)\"; exec sleep 30' >/dev/null & while [ ! -s '\(file.path)' ]; do sleep 0.05; done; exit \(code)"
        let output = try? await ShellCommand().run(script)
        #expect((output == nil) == stopsHelper)
        let helper = try await pid(in: file)
        if stopsHelper {
            #expect(try await isGone(helper))
        } else {
            #expect(isAlive(helper))
            kill(helper, SIGKILL)
        }
    }

    @Test func standardInputIsClosed() async throws {
        #expect(try await ShellCommand().run("cat").isEmpty)
    }

    @Test func outputBeyondPipeCapacityArrivesWhole() async throws {
        #expect(try await ShellCommand().run("head -c 1000000 /dev/zero").count == 1_000_000)
    }

    @Test func tooMuchOutputStopsTheCommand() async throws {
        let started = ContinuousClock.now
        await #expect(throws: BoardReadError.tooLarge) { try await ShellCommand().run("yes") }
        #expect(ContinuousClock.now - started < .seconds(15))
    }

    @Test func timeoutTerminatesTheCommandAndItsChildren() async throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        // The child ignores SIGTERM and outlives its shell unless the whole group is killed.
        let script = "sh -c 'trap \"\" TERM; echo $$ > \"\(file.path)\"; while :; do sleep 0.1; done' & wait"
        let started = ContinuousClock.now
        await #expect(throws: BoardReadError.timedOut) {
            // Leave the child time to start and write its pid.
            try await ShellCommand(timeout: .seconds(4)).run(script)
        }
        #expect(ContinuousClock.now - started < .seconds(19))
        #expect(try await isGone(pid(in: file)))
    }

    @Test func cancellingTerminatesTheCommandAndItsChildren() async throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let marker = temporaryFile()
        defer { try? FileManager.default.removeItem(at: marker) }
        let task = Task { try await ShellCommand().run("sh -c 'trap \"echo stopped > \\\"\(marker.path)\\\"; exit\" TERM; echo $$ > \"\(file.path)\"; while :; do sleep 0.1; done' & wait") }
        let child = try await pid(in: file)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await isGone(child))
        // Only SIGTERM runs the trap; quitting the app sends nothing stronger.
        #expect(FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func alreadyCancelledCallNeverLaunchesTheCommand() async throws {
        let file = temporaryFile()
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await ShellCommand().run("touch '\(file.path)'")
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func backgroundChildHoldingThePipeDoesNotDelayTheResult() async throws {
        let started = ContinuousClock.now
        let output = try await ShellCommand().run("sleep 30 & echo done")
        #expect(String(decoding: output, as: UTF8.self) == "done\n")
        #expect(ContinuousClock.now - started < .seconds(19))
    }
}
