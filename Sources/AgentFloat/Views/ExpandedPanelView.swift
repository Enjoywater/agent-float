import AgentFloatCore
import SwiftUI

/// Content below the expanded summary; PanelController supplies the maximum height with window sizing.
struct ExpandedPanelView: View {
    let groups: [SessionGroup]
    var failed: [AgentSession] = []
    let unseen: Set<SessionKey>
    var board: BoardContent? = nil
    let listHeight: CGFloat
    let canNavigate: (AgentSession) -> Bool
    let onActivate: (AgentSession) -> Void
    var note: (AgentSession) -> RowNote? = { _ in nil }
    var inline: InlineReply? = nil
    var selectedKey: SessionKey? = nil
    /// No default: a caller that forgets it would leave rows that look clickable but do nothing.
    let onOpenLink: (URL) -> Void

    var body: some View {
        // Use a separate minute clock only while expanded, preserving collapsed idle CPU.
        TimelineView(.periodic(from: .now, by: Motion.labelTick)) { context in
            ScrollView(.vertical) {
                SessionListContent(groups: groups, failed: failed, unseen: unseen, board: board, now: context.date, canNavigate: canNavigate, onActivate: onActivate, note: note, inline: inline, selectedKey: selectedKey, onOpenLink: onOpenLink)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: listHeight)
        }
    }
}

/// Row positions in panel-surface coordinates align the side card to its selected row (design §4.5 B).
struct RowFrameKey: PreferenceKey {
    static let space = "panelSurface"
    static let defaultValue: [SessionKey: CGRect] = [:]

    static func reduce(value: inout [SessionKey: CGRect], nextValue: () -> [SessionKey: CGRect]) {
        value.merge(nextValue()) { _, latest in latest }
    }
}

/// Use the same unscrolled list to measure before expansion so glass and window reach their target together.
struct SessionListContent: View {
    let groups: [SessionGroup]
    var failed: [AgentSession] = []
    let unseen: Set<SessionKey>
    var board: BoardContent? = nil
    let now: Date
    let canNavigate: (AgentSession) -> Bool
    let onActivate: (AgentSession) -> Void
    var note: (AgentSession) -> RowNote? = { _ in nil }
    var inline: InlineReply? = nil
    var selectedKey: SessionKey? = nil
    var onOpenLink: (URL) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(PanelSection.ordered(failed: failed, groups: groups, board: board)) { section in
                switch section {
                case let .failed(sessions):
                    header(LanguageSettings.shared.strings.reply.needsReview, count: section.count)
                        .foregroundStyle(Palette.failText(on: paintedTone))
                    rows(sessions)
                case let .sessions(group):
                    header(Self.title(of: group.status), count: section.count)
                        .foregroundStyle(.secondary)
                    rows(group.sessions)
                case let .board(content):
                    VStack(alignment: .leading, spacing: 0) {
                        header(LanguageSettings.shared.strings.board.toCheck, count: section.count)
                            .foregroundStyle(.secondary)
                        rows(content.items)
                    }
                    // Old data stays readable but must not look current.
                    .opacity(content.isStale ? 0.5 : 1)
                }
            }
            if let board { BoardFooter(board: board, now: now) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @Environment(\.paintedGlassTone) private var paintedTone

    private func header(_ title: String, count: Int) -> some View {
        HStack(spacing: 4) {
            Text(title)
            Text("\(count)").monospacedDigit()
        }
        .font(.system(size: 11, weight: .semibold))
        .padding(.top, 8)
        .padding(.horizontal, 10)
        .padding(.bottom, 3)
    }

    private func rows(_ items: [BoardItem]) -> some View {
        VStack(alignment: .leading, spacing: Layout.rowGap) {
            ForEach(items) { BoardRow(item: $0, now: now, onOpen: onOpenLink) }
        }
        .opacity(inline?.center.openKey == nil ? 1 : 0.55)
    }

    /// Separate highlighted rows so waiting and hovered backgrounds do not merge visually.
    private func rows(_ sessions: [AgentSession]) -> some View {
        VStack(alignment: .leading, spacing: Layout.rowGap) {
            ForEach(sessions) { session in
                if let inline, inline.center.openKey == session.key {
                    InlineReplyRow(session: session, inline: inline, now: now, onHeaderTap: inline.actions.back)
                } else {
                    SessionRow(
                        session: session,
                        // Match the pill, which shows NEW only for sessions that are done right now.
                        isUnseen: session.status == .done && unseen.contains(session.key),
                        canNavigate: canNavigate(session),
                        now: now,
                        onActivate: { onActivate(session) },
                        note: note(session),
                        isSelected: session.key == selectedKey
                    )
                    // Side-card alignment requires this row's onscreen position.
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: RowFrameKey.self, value: [session.key: proxy.frame(in: .named(RowFrameKey.space))])
                    })
                    // Dim other rows while one is open to keep attention on the selected row (design §4.5 A).
                    .opacity(inline?.center.openKey == nil ? 1 : 0.55)
                }
            }
        }
    }

    static func title(of status: AgentStatus) -> String {
        switch status {
        case .waiting: LanguageSettings.shared.strings.waiting
        case .running: LanguageSettings.shared.strings.running
        case .done: LanguageSettings.shared.strings.done
        case .unknown: LanguageSettings.shared.strings.unknown
        }
    }
}
