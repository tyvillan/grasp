import Foundation
import Testing
import GRASPCore
@testable import GRASP

@MainActor
@Suite("Code question editor")
struct CodeQuestionDraftTests {
    private func record(_ q: CodeQuestion) -> TestQuestion {
        TestQuestion(courseId: "c", deckId: "d", kind: q.kind, language: q.language, bodyJSON: q.encoded()!, verifiedBy: "v")
    }

    private func blanksQuestion() -> CodeQuestion {
        var q = CodeQuestion(kind: .codeBlanks, language: .cpp, prompt: "Fill in the blanks so the program prints:",
                             code: "int x = [[1]];\nwhile (x [[2]] 0) x--;", blanks: [["5"], ["<", "<="]],
                             expectedOutput: "5", explanation: "why")
        q.choiceBlank = 2
        q.choices = ["==", ">"]
        return q
    }

    @Test func roundTripsAnUnchangedQuestion() throws {
        let q = blanksQuestion()
        let draft = try #require(CodeQuestionDraft(record(q)))
        #expect(draft.problem == nil)
        #expect(draft.result == q)
    }

    @Test func editsAnswersAndKeepsEverythingElse() throws {
        var draft = try #require(CodeQuestionDraft(record(blanksQuestion())))
        draft.blanks[1] = ">\n>="
        draft.wrong = "==\n<"
        let q = draft.result
        #expect(q.blanks == [["5"], [">", ">="]])
        #expect(q.choices == ["==", "<"])
        #expect(q.choiceBlank == 2)
        #expect(q.expectedOutput == "5")
    }

    @Test func catchesProblems() throws {
        var draft = try #require(CodeQuestionDraft(record(blanksQuestion())))
        draft.blanks[0] = ""
        #expect(draft.problem == "Blank 1 needs an answer.")
        draft.blanks[0] = "5"
        draft.wrong = "<"
        #expect(draft.problem?.contains("also a right answer") == true)
        draft.wrong = "=="
        draft.code = "int x = [[1]];\nwhile (x [[3]] 0) x--;"
        #expect(draft.problem?.contains("with none missing") == true)
        draft.code = "int x = 5;"
        #expect(draft.problem?.contains("at least one blank") == true)
    }

    @Test func blanksFollowTheCode() throws {
        var draft = try #require(CodeQuestionDraft(record(blanksQuestion())))
        draft.code += "\nint y = [[3]];"
        draft.fitBlanks()
        #expect(draft.blanks.count == 3)
        #expect(draft.problem == "Blank 3 needs an answer.")
        #expect(draft.filled.contains("int x = 5;"))
    }

    @Test func editsAPredictOutputQuestion() throws {
        var q = CodeQuestion(kind: .predictOutput, language: .cpp, prompt: "What does it print?", code: "cout << 3;",
                             expectedOutput: "3")
        q.choices = ["4"]
        var draft = try #require(CodeQuestionDraft(record(q)))
        draft.expected = "3\n"
        draft.wrong = "3"
        #expect(draft.problem == "A wrong choice is the same as the right output.")
        draft.wrong = "4\n5"
        #expect(draft.result.choices == ["4", "5"])
        #expect(draft.result.expectedOutput == "3")
    }

    @Test func otherKindsAreNotEditedHere() {
        let bug = CodeQuestion(kind: .findBug, language: .cpp, prompt: "p", code: "c", buggyLine: 1, fixedLine: "f")
        #expect(CodeQuestionDraft(record(bug)) == nil)
    }
}
