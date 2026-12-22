import AgentFloatCore

/// Copy for the status board: its group, footer, and the command dialog.
struct BoardStrings: Sendable {
    let toCheck: String
    /// Spoken only; the pill shows a mark and the number.
    let todo: @Sendable (Int) -> String
    let asOf: @Sendable (BoardAge) -> String
    let unreadable: String
    let menuItem: String
    let dialogTitle: String
    let dialogHint: String
    let save: String
    let cancel: String

    static let ko = BoardStrings(
        toCheck: "확인할 것",
        todo: { "할 일 \($0)" },
        asOf: { age in
            switch age {
            case .now: "방금 기준"
            case let .minutes(count): "\(count)분 전 기준"
            case let .hours(count): "\(count)시간 전 기준"
            case let .days(count): "\(count)일 전 기준"
            }
        },
        unreadable: "외부 상태를 읽지 못했어요",
        menuItem: "외부 상태 명령…",
        dialogTitle: "외부 상태 명령",
        dialogHint: "이 명령이 출력한 JSON을 패널의 '확인할 것'에 보여 줘요. 비워 두면 꺼져요. 로그인 셸의 PATH를 쓰지 않으니 실행 파일은 전체 경로로 적어 주세요.",
        save: "저장",
        cancel: "취소"
    )

    static let en = BoardStrings(
        toCheck: "To check",
        todo: { $0 == 1 ? "1 to-do" : "\($0) to-dos" },
        asOf: { age in
            switch age {
            case .now: "As of just now"
            case let .minutes(count): "As of \(count) min ago"
            case let .hours(count): "As of \(count) hr ago"
            case let .days(count): count == 1 ? "As of 1 day ago" : "As of \(count) days ago"
            }
        },
        unreadable: "Could not read external status",
        menuItem: "Status Command…",
        dialogTitle: "Status Command",
        dialogHint: "The panel lists the JSON this command prints under “To check”. Leave it empty to turn it off. Your login shell's PATH is not available, so use full paths.",
        save: "Save",
        cancel: "Cancel"
    )
}
