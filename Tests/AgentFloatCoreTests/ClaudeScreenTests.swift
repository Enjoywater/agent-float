import Foundation
import Testing
@testable import AgentFloatCore

/// Screen fixtures reproduce measured layouts with fictional content (v1.2 reply rulings).
func screenFixture(_ name: String) throws -> ConsoleScreen {
    let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
    let url = try #require(Bundle.module.url(forResource: parts[0], withExtension: parts[1], subdirectory: "Fixtures/screens"))
    let text = try String(contentsOf: url, encoding: .utf8)
    if parts[1] == "ansi" { return ConsoleScreen.ansi(text) }
    return ConsoleScreen(lines: text.components(separatedBy: "\n"), faint: nil, composerDraft: nil)
}

let expiryQuestion = ChoiceQuestion(
    text: "캐시 만료 방식을 어떻게 할까요?",
    header: "만료 방식",
    multiSelect: false,
    options: [
        ChoiceOption(label: "읽은 때부터 다시 세기 (Recommended)", description: "읽을 때마다 만료가 10분 늘어남", hasPreview: false),
        ChoiceOption(label: "고정 10분 유지", description: "바꾼 코드를 되돌림", hasPreview: false),
        ChoiceOption(label: "둘 다 지원", description: "설정 항목이 하나 늘어남", hasPreview: false),
    ]
)

@Suite struct ClaudeScreenTests {
    private func dialog(_ name: String) throws -> ChoiceDialog {
        guard case let .choiceDialog(dialog) = ClaudeScreen.interpret(try screenFixture(name)) else {
            Issue.record("\(name) 이 질문 창으로 읽히지 않음")
            throw CancellationError()
        }
        return dialog
    }

    @Test func singleChoiceDialogIsRead() throws {
        let read = try dialog("choice-single-focus0.txt")
        #expect(read.questionText == "캐시 만료 방식을 어떻게 할까요?")
        #expect(read.rows.map(\.kind) == [.option, .option, .option, .other, .chat])
        #expect(read.rows.prefix(3).map(\.label) == expiryQuestion.options.map(\.label))
        #expect(read.focusedIndex == 0)
        #expect(read.otherDraft == "")
    }

    /// A description beginning with a number is not an option; descriptions indent five spaces (final review M4).
    @Test func numberedDescriptionIsNotAnOption() throws {
        let base = try screenFixture("choice-single-focus0.txt")
        let lines = base.lines.map { $0 == "     바꾼 코드를 되돌림" ? "     3. 단계로 나눠 되돌림" : $0 }
        #expect(lines != base.lines)
        guard case let .choiceDialog(read) = ClaudeScreen.interpret(ConsoleScreen(lines: lines, faint: nil, composerDraft: nil)) else {
            Issue.record("질문 창으로 읽혀야 함")
            return
        }
        #expect(ClaudeScreen.matches(read, question: expiryQuestion))
        #expect(read.rows.count == 5)
    }

    @Test func focusMovesAreRead() throws {
        #expect(try dialog("choice-single-focus1.txt").focusedIndex == 1)
        #expect(try dialog("choice-other-focused-empty.txt").focusedIndex == 3)
        #expect(try dialog("choice-other-focused-empty.txt").otherDraft == "")
    }

    @Test func otherDraftIsRead() throws {
        #expect(try dialog("choice-other-typed.txt").otherDraft == "잠시 대기")
        let unfocused = try dialog("choice-other-typed-unfocused.txt")
        #expect(unfocused.otherDraft == "잠시 대기")
        #expect(unfocused.focusedIndex == 2)
    }

    @Test func checkedRowsAreRead() throws {
        let read = try dialog("choice-multiselect-checked.txt")
        #expect(read.rows.map(\.kind) == [.option, .option, .option, .other, .submit, .chat])
        #expect(read.rows.map(\.isChecked) == [true, false, true, false, false, false])
        #expect(read.rows.prefix(3).map(\.label) == ["제목", "본문", "태그"])
        #expect(read.focusedIndex == 2)
        #expect(try dialog("choice-multiselect-submit-row.txt").focusedIndex == 4)
    }

    @Test func reviewScreenIsRead() throws {
        #expect(ClaudeScreen.interpret(try screenFixture("choice-review.txt")) == .review(focusedOnSubmit: true))
    }

    @Test func emptyPromptIsEmptyDraft() throws {
        #expect(ClaudeScreen.interpret(try screenFixture("prompt-empty.txt")) == .prompt(draft: ""))
        #expect(ClaudeScreen.interpret(try screenFixture("prompt-empty.ansi")) == .prompt(draft: ""))
    }

    @Test func faintSuggestionAndPlaceholderAreEmpty() throws {
        #expect(ClaudeScreen.interpret(try screenFixture("prompt-suggestion.ansi")) == .prompt(draft: ""))
        #expect(ClaudeScreen.interpret(try screenFixture("prompt-placeholder.ansi")) == .prompt(draft: ""))
    }

    @Test func suggestionWithoutStyleCountsAsDraft() throws {
        #expect(ClaudeScreen.interpret(try screenFixture("prompt-suggestion.txt")) == .prompt(draft: "계속 진행"))
    }

    @Test func promptDraftIsRead() throws {
        #expect(ClaudeScreen.interpret(try screenFixture("prompt-draft.txt")) == .prompt(draft: "쓰다 만 글"))
        #expect(ClaudeScreen.interpret(try screenFixture("prompt-draft.ansi")) == .prompt(draft: "쓰다 만 글"))
        #expect(ClaudeScreen.interpret(try screenFixture("prompt-draft-then-suggestion.ansi")) == .prompt(draft: "계속"))
    }

    @Test func busyScreenShowsEmptyPrompt() throws {
        #expect(ClaudeScreen.interpret(try screenFixture("prompt-busy.txt")) == .prompt(draft: ""))
    }

    @Test func unknownTextIsUnrecognized() {
        #expect(ClaudeScreen.interpret(ConsoleScreen(lines: ["hello"], faint: nil, composerDraft: nil)) == .unrecognized)
    }

    @Test func numberedListInConversationIsNotADialog() {
        let lines = ["⏺ 할 일:", "  1. 첫째", "  2. 둘째", "", String(repeating: "─", count: 40), "❯\u{a0}", String(repeating: "─", count: 40)]
        #expect(ClaudeScreen.interpret(ConsoleScreen(lines: lines, faint: nil, composerDraft: nil)) == .prompt(draft: ""))
    }

    @Test func wrappedQuestionIsRecognized() throws {
        let read = try dialog("choice-wrapped.txt")
        let question = ChoiceQuestion(
            text: "동기화가 세 번 실패하면 사용자에게 어떤 안내를 보여 주고 다음 재시도까지 얼마나 기다릴까요?",
            header: "재시도",
            multiSelect: false,
            options: [
                ChoiceOption(label: "1분 뒤 다시", description: nil, hasPreview: false),
                ChoiceOption(label: "수동으로만", description: nil, hasPreview: false),
            ]
        )
        #expect(ClaudeScreen.matches(read, question: question))
    }

    @Test func differentLabelsDoNotMatch() throws {
        var options = expiryQuestion.options
        options[1] = ChoiceOption(label: "고정 5분 유지", description: nil, hasPreview: false)
        let other = ChoiceQuestion(text: expiryQuestion.text, header: nil, multiSelect: false, options: options)
        let read = try dialog("choice-single-focus0.txt")
        #expect(ClaudeScreen.matches(read, question: expiryQuestion))
        #expect(!ClaudeScreen.matches(read, question: other))
    }

    @Test func differentQuestionDoesNotMatch() throws {
        let other = ChoiceQuestion(text: "색인을 얼마나 자주 다시 만들까요?", header: nil, multiSelect: false, options: expiryQuestion.options)
        #expect(!ClaudeScreen.matches(try dialog("choice-single-focus0.txt"), question: other))
    }

    // MARK: "Ask" layout (2.1.356)

    @Test func askDialogIsRead() throws {
        let read = try dialog("ask-single-focus0.txt")
        #expect(read.rows.map(\.kind) == [.option, .option, .option, .other])
        #expect(read.focusedIndex == 0)
        #expect(read.otherDraft == "")
        #expect(ClaudeScreen.matches(read, question: expiryQuestion))
        #expect(try dialog("ask-other-focused-empty.txt").focusedIndex == 3)
        #expect(try dialog("ask-other-focused-empty.txt").otherDraft == "")
        #expect(try dialog("ask-other-typed.txt").otherDraft == "잠시 대기")
    }

    /// Orca omits blank lines, so the key hints directly follow the answer.
    @Test(arguments: [true, false]) func wrappedAnswerIsReadWhole(keepsBlankLines: Bool) throws {
        let lines = try screenFixture("ask-other-wrapped.txt").lines.filter { keepsBlankLines || !$0.isEmpty }
        guard case let .choiceDialog(read) = ClaudeScreen.interpret(ConsoleScreen(lines: lines, faint: nil, composerDraft: nil)) else {
            Issue.record("질문 창으로 읽혀야 함")
            return
        }
        let answer = "잠시 대기 그리고 이 글은 터미널 한 줄보다 길어서 두 번째 줄로 넘어가는 직접 쓰기 답입니다 그래서 화면에서 이어 읽어야 합니다"
        #expect(ClaudeScreen.sameText(read.otherDraft, answer))
        #expect(ClaudeScreen.matches(read, question: expiryQuestion))
    }

    @Test func wrappedAnswerIsReadWholeInTheOlderLayout() throws {
        let lines = try screenFixture("choice-other-typed.txt").lines.flatMap {
            $0 == "❯ 4. 잠시 대기" ? ["❯ 4. 잠시 대기한 뒤에", "     다시 시도"] : [$0]
        }
        guard case let .choiceDialog(read) = ClaudeScreen.interpret(ConsoleScreen(lines: lines, faint: nil, composerDraft: nil)) else {
            Issue.record("질문 창으로 읽혀야 함")
            return
        }
        #expect(read.otherDraft == "잠시 대기한 뒤에 다시 시도")
    }

    @Test func askMultiSelectRowsAreRead() throws {
        let read = try dialog("ask-multiselect-submit-row.txt")
        #expect(read.rows.map(\.kind) == [.option, .option, .option, .other, .submit])
        #expect(read.rows.map(\.isChecked) == [false, false, true, false, false])
        #expect(read.rows.prefix(3).map(\.label) == ["제목", "본문", "태그"])
        #expect(read.focusedIndex == 4)
        #expect(read.submitsWithoutReview)
        let next = try dialog("ask-multiselect-next-row.txt")
        #expect(next.rows.last == ChoiceRow(label: "Next", isFocused: true, isChecked: false, kind: .submit))
        #expect(!next.submitsWithoutReview)
    }

    /// Descriptions are indented further than action rows; one-word texts must not become a second Submit.
    @Test(arguments: ["Submit", "Next"]) func descriptionsAreNotActionRows(word: String) throws {
        for (name, description) in [
            ("ask-multiselect-focus0.txt", "문서 본문 필드"), ("ask-single-focus0.txt", "바꾼 코드를 되돌림"),
            ("choice-multiselect-checked.txt", "문서 본문 필드"), ("choice-single-focus0.txt", "바꾼 코드를 되돌림"),
        ] {
            let original = try dialog(name)
            let lines = try screenFixture(name).lines.map { $0.replacingOccurrences(of: description, with: word) }
            guard case let .choiceDialog(read) = ClaudeScreen.interpret(ConsoleScreen(lines: lines, faint: nil, composerDraft: nil)) else {
                Issue.record("\(name) 이 질문 창으로 읽혀야 함")
                continue
            }
            #expect(read.rows == original.rows, "\(name)")
        }
    }

    @Test func askTabsAndReviewAreRead() throws {
        #expect(try dialog("ask-two-questions-q1.txt").questionText == "어느 쪽을 먼저 배포할까요?")
        #expect(try dialog("ask-two-questions-q2.txt").questionText == "색인을 얼마나 자주 다시 만들까요?")
        #expect(ClaudeScreen.interpret(try screenFixture("ask-review.txt")) == .review(focusedOnSubmit: true))
        #expect(ClaudeScreen.interpret(try screenFixture("ask-review-cancel.txt")) == .review(focusedOnSubmit: false))
    }

    /// A renamed session draws its name on a second rule below the dialog.
    @Test func askDialogOfARenamedSessionIsRead() throws {
        let read = try dialog("ask-renamed-session.txt")
        #expect(read.rows.map(\.label) == ["서버 먼저", "동시에", "Type something else"])
        #expect(read.otherDraft == "")
    }

    @Test func askWrappedQuestionIsRead() throws {
        #expect(try dialog("ask-wrapped.txt").questionText == "동기화가 세 번 실패하면 사용자에게 어떤 안내를 보여 주고 다음 재시도까지 얼마나 기다릴까요?")
    }

    @Test func replyTextStartingWithAskIsNotADialog() {
        let lines = ["⏺ 정리:", "  Ask · 담당자에게 물어보기", "  1. 첫째", "  2. 둘째"]
        #expect(ClaudeScreen.interpret(ConsoleScreen(lines: lines, faint: nil, composerDraft: nil)) == .unrecognized)
    }

    // MARK: Faint styling

    @Test func faintRangesAreTracked() {
        let screen = ConsoleScreen.ansi("a\u{1b}[2mbc\u{1b}[0md\n\u{1b}[2mx\u{1b}[22my")
        #expect(screen.lines == ["abcd", "xy"])
        #expect(screen.faint == [[1, 2], [0]])
    }

    @Test func colorParametersAreNotFaint() {
        let screen = ConsoleScreen.ansi("\u{1b}[38;2;2;2;2ma\u{1b}[38;5;2mb\u{1b}[48;5;237;2mc")
        #expect(screen.lines == ["abc"])
        #expect(screen.faint == [[2]])
    }

    @Test func faintCarriesAcrossLinesUntilReset() {
        let screen = ConsoleScreen.ansi("\u{1b}[2mab\ncd\u{1b}[mef")
        #expect(screen.faint == [[0, 1], [0, 1]])
    }
}
