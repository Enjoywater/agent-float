import AgentFloatCore
import SwiftUI

/// One status-board item. A square marker keeps it apart from session rows, whose dots mean agent state.
struct BoardRow: View {
    let item: BoardItem
    let now: Date
    let onOpen: (URL) -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Palette.marker(for: item.level))
                .frame(width: 7, height: 7)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                // Verbatim: titles are written by other people and must not turn into Markdown or links.
                Text(verbatim: item.title)
                    .font(.system(size: 13, weight: .medium))
                if let detail = item.detail {
                    Text(verbatim: detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 0)
            if let at = item.at {
                Text(Labels.elapsed(now.timeIntervalSince(at)))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .fixedSize()
                    .padding(.top, 2)
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        // Stacked combining marks draw far outside their line and would cover other rows.
        .clipped()
        .background {
            // As with session rows, highlight only rows that lead somewhere.
            if isHovered, item.url != nil {
                RoundedRectangle(cornerRadius: Layout.rowCornerRadius)
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.06))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: Layout.rowCornerRadius))
        .onHover { isHovered = $0 }
        .onTapGesture {
            if let url = item.url { onOpen(url) }
        }
    }
}

/// How old the board is and what the producer wants to add, or that it has never been readable.
struct BoardFooter: View {
    let board: BoardContent
    let now: Date

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.top, 5)
            .padding(.horizontal, 10)
            .padding(.bottom, 7)
            .clipped()
    }

    private var text: String {
        let strings = LanguageSettings.shared.strings.board
        guard let snapshot = board.snapshot else { return strings.unreadable }
        let age = strings.asOf(BoardAge(since: snapshot.generatedAt, now: now))
        return [age, snapshot.footnote].compactMap(\.self).joined(separator: " · ")
    }
}

/// Outlined instead of tinted: colored tags such as ASK mean a session is waiting.
struct TodoBadge: View {
    let count: Int
    var showsLabel = true

    var body: some View {
        let title = LanguageSettings.shared.strings.board.todo(count)
        Text(verbatim: showsLabel ? title : "\(count)")
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .contentTransition(.numericText(value: Double(count)))
            .padding(.vertical, 1)
            .padding(.horizontal, 6)
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(lineWidth: 1.25) }
            .accessibilityLabel(title)
    }
}
