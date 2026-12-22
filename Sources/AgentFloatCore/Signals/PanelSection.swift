/// One titled group of the expanded list. Order lives here so measuring and rendering cannot disagree.
public enum PanelSection: Equatable, Sendable, Identifiable {
    case failed([AgentSession])
    case sessions(SessionGroup)
    case board(BoardContent)

    /// Stable across content changes, so a refreshed group updates in place.
    public var id: String {
        switch self {
        case .failed: "failed"
        case let .sessions(group): group.status.rawValue
        case .board: "board"
        }
    }

    /// The number in the group's header.
    public var count: Int {
        switch self {
        case let .failed(sessions): sessions.count
        case let .sessions(group): group.sessions.count
        case let .board(content): content.total
        }
    }

    /// Everything that needs the user comes first: failed deliveries, waiting sessions, then the board.
    public static func ordered(failed: [AgentSession], groups: [SessionGroup], board: BoardContent?) -> [PanelSection] {
        var sections: [PanelSection] = failed.isEmpty ? [] : [.failed(failed)]
        sections += groups.filter { $0.status == .waiting }.map(PanelSection.sessions)
        if let board, !board.items.isEmpty { sections.append(.board(board)) }
        sections += groups.filter { $0.status != .waiting }.map(PanelSection.sessions)
        return sections
    }
}
