import Foundation

public enum BoardReadError: Error, Equatable {
    case malformed, exited, timedOut, tooLarge, launchFailed
}

public struct BoardItem: Identifiable, Equatable, Sendable {
    public enum Level: String, Sendable {
        case ready, failed, attention
        /// Any level this version does not know; still shown so newer producers keep working.
        case other
    }

    public let id: String
    public let level: Level
    public let title: String
    public let detail: String?
    /// Nil unless the link is https, so a row with a URL is always safe to open.
    public let url: URL?
    public let at: Date?
    public let count: Int
}

/// One successful read of the user's status command (contract version 1).
/// Text comes from other people's titles, so it is reduced to one plain line here, before any view sees it.
public struct BoardSnapshot: Equatable, Sendable {
    /// Rows truncate far earlier; the limit only keeps text layout cheap.
    static let maxTextLength = 300

    public let generatedAt: Date
    public let footnote: String?
    public let items: [BoardItem]

    public var total: Int { items.reduce(0) { $0 + $1.count } }

    /// Reject only output that cannot be trusted as a whole; one unusable item must not hide the others.
    public static func parse(_ data: Data, readAt: Date) throws -> BoardSnapshot {
        // Repair only what fails to parse, so ordinary output is read once.
        guard let json = (try? JSONSerialization.jsonObject(with: data))
                ?? (try? JSONSerialization.jsonObject(with: replacingLoneSurrogates(in: data))),
              let root = json as? [String: Any],
              root["version"] as? Int == 1,
              let entries = root["items"] as? [Any]
        else { throw BoardReadError.malformed }

        var ids: Set<String> = []
        let items = entries.compactMap { entry -> BoardItem? in
            guard let fields = entry as? [String: Any],
                  let id = fields["id"] as? String, !isInvisible(id),
                  let title = line(fields["title"]),
                  ids.insert(id).inserted
            else { return nil }
            return BoardItem(
                id: id,
                level: (fields["level"] as? String).flatMap(BoardItem.Level.init(rawValue:)) ?? .other,
                title: title,
                detail: line(fields["detail"]),
                url: secureURL(fields["url"]),
                at: date(fields["at"]),
                count: count(fields["count"])
            )
        }
        return BoardSnapshot(generatedAt: date(root["generatedAt"]) ?? readAt, footnote: line(root["footnote"]), items: items)
    }

    /// Drop direction overrides along with control characters: they can make a title read as something else.
    /// Joiners stay because emoji need them.
    private static func line(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        var kept = String.UnicodeScalarView()
        var length = 0
        var needsSpace = false
        for scalar in raw.unicodeScalars {
            if scalar.properties.isWhitespace {
                needsSpace = length > 0
                continue
            }
            if scalar.properties.generalCategory == .control || scalar.properties.isBidiControl { continue }
            if needsSpace {
                kept.append(" ")
                length += 1
                needsSpace = false
            }
            guard length < maxTextLength else { break }
            kept.append(scalar)
            length += 1
        }
        let line = String(kept)
        return isInvisible(line) ? nil : line
    }

    /// Zero-width characters would pass for content but leave a blank row.
    private static func isInvisible(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy {
            $0.properties.isWhitespace || $0.properties.isDefaultIgnorableCodePoint || $0.properties.generalCategory == .control
        }
    }

    /// The upper limit keeps the sum from overflowing and the pill readable.
    private static func count(_ value: Any?) -> Int {
        Int(min(max((value as? NSNumber)?.doubleValue ?? 1, 1), 9_999))
    }

    /// Text cut in the middle of an emoji leaves half of its surrogate pair, and JSONSerialization then rejects the
    /// whole document. Turn only that half into U+FFFD; the escape has the same length, so everything else stays put.
    private static func replacingLoneSurrogates(in data: Data) -> Data {
        var bytes = [UInt8](data)
        let backslash = UInt8(ascii: "\\")
        func codeUnit(at index: Int) -> UInt16? {
            guard index + 6 <= bytes.count, bytes[index] == backslash, bytes[index + 1] == UInt8(ascii: "u") else { return nil }
            return UInt16(String(decoding: bytes[index + 2..<index + 6], as: UTF8.self), radix: 16)
        }
        var index = 0
        while index < bytes.count, let escape = bytes[index...].firstIndex(of: backslash) {
            guard let unit = codeUnit(at: escape) else {
                // Skip the escaped character too: in "\\\\ud83d" the second backslash starts nothing.
                index = escape + 2
                continue
            }
            index = escape + 6
            if UTF16.isLeadSurrogate(unit), let next = codeUnit(at: index), UTF16.isTrailSurrogate(next) {
                index += 6
            } else if UTF16.isLeadSurrogate(unit) || UTF16.isTrailSurrogate(unit) {
                bytes.replaceSubrange(escape..<index, with: Array("\\ufffd".utf8))
            }
        }
        return Data(bytes)
    }

    private static func secureURL(_ value: Any?) -> URL? {
        guard let raw = value as? String, let url = URL(string: raw),
              url.scheme?.lowercased() == "https", url.host()?.isEmpty == false
        else { return nil }
        return url
    }

    private static func date(_ value: Any?) -> Date? {
        guard let raw = value as? String else { return nil }
        // Despite its name this style also accepts whole seconds, which producers in other languages often send.
        return try? Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

/// What the panel knows about the board; absent while the feature is off or the first read is still running.
public struct BoardContent: Equatable, Sendable {
    /// Last good data; nil when no read has succeeded yet.
    public let snapshot: BoardSnapshot?
    /// The latest read failed, so the snapshot may no longer be true.
    public let isStale: Bool

    public var items: [BoardItem] { snapshot?.items ?? [] }
    public var total: Int { snapshot?.total ?? 0 }
}

/// Age of the data in its largest unit; the app supplies the wording.
public enum BoardAge: Equatable, Sendable {
    case now, minutes(Int), hours(Int), days(Int)

    public init(since: Date, now: Date) {
        let seconds = now.timeIntervalSince(since)
        self = switch seconds {
        case ..<60: .now
        case ..<3_600: .minutes(Int(seconds / 60))
        case ..<86_400: .hours(Int(seconds / 3_600))
        default: .days(Int(seconds / 86_400))
        }
    }
}
