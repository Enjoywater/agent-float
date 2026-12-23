import Foundation

/// One ~/.claude/sessions/<pid>.json file; only pid/sessionId are required because fields vary by Claude Code version.
public struct ClaudeSessionFile: Decodable, Equatable, Sendable {
    public let pid: Int32
    public let sessionId: String
    public let cwd: String?
    public let kind: String?
    /// What started the session: cli, an IDE, or a program such as orca.
    public let entrypoint: String?
    public let status: String?
    public let waitingFor: String?
    public let name: String?
    /// "user" for a name given by the user; other values mark names Claude Code made up.
    public let nameSource: String?
    public let statusUpdatedAt: Double?
    public let procStart: String?
    public let jobId: String?

    public static func parse(_ data: Data) -> ClaudeSessionFile? {
        try? JSONDecoder().decode(ClaudeSessionFile.self, from: data)
    }

    private enum CodingKeys: String, CodingKey {
        case pid, sessionId, cwd, kind, entrypoint, status, waitingFor, name, nameSource, statusUpdatedAt, procStart, jobId
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pid = try container.decode(Int32.self, forKey: .pid)
        sessionId = try container.decode(String.self, forKey: .sessionId)
        // A malformed optional field must not hide an otherwise live agent.
        cwd = try? container.decodeIfPresent(String.self, forKey: .cwd)
        kind = try? container.decodeIfPresent(String.self, forKey: .kind)
        entrypoint = try? container.decodeIfPresent(String.self, forKey: .entrypoint)
        status = try? container.decodeIfPresent(String.self, forKey: .status)
        waitingFor = try? container.decodeIfPresent(String.self, forKey: .waitingFor)
        name = try? container.decodeIfPresent(String.self, forKey: .name)
        nameSource = try? container.decodeIfPresent(String.self, forKey: .nameSource)
        statusUpdatedAt = try? container.decodeIfPresent(Double.self, forKey: .statusUpdatedAt)
        procStart = try? container.decodeIfPresent(String.self, forKey: .procStart)
        jobId = try? container.decodeIfPresent(String.self, forKey: .jobId)
    }

    // Provide explicit construction for tests/callers because custom decoding suppresses the memberwise initializer.
    public init(
        pid: Int32,
        sessionId: String,
        cwd: String? = nil,
        kind: String? = nil,
        entrypoint: String? = nil,
        status: String? = nil,
        waitingFor: String? = nil,
        name: String? = nil,
        nameSource: String? = nil,
        statusUpdatedAt: Double? = nil,
        procStart: String? = nil,
        jobId: String? = nil
    ) {
        self.pid = pid
        self.sessionId = sessionId
        self.cwd = cwd
        self.kind = kind
        self.entrypoint = entrypoint
        self.status = status
        self.waitingFor = waitingFor
        self.name = name
        self.nameSource = nameSource
        self.statusUpdatedAt = statusUpdatedAt
        self.procStart = procStart
        self.jobId = jobId
    }
}
