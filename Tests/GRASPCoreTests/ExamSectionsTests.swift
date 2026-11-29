import Testing
import Foundation
@testable import GRASPCore

@Suite("Exam page in exam parts")
struct ExamSectionsTests {
    private func part(_ number: Int?, _ title: String, questions: Int? = nil, sources: [String] = ["g"],
                      skills: [(String, String)] = [], traps: [String] = [], leadTraps: Int? = nil,
                      examples: Int = 0) -> StudyGuideActions.PagePart {
        .init(number: number, title: title, questionCount: questions,
              sources: sources.enumerated().map { .init(guideId: $0.element, partIndex: $0.offset) }, deckIds: [],
              skills: skills.enumerated().map { .init(guideId: $0.element.0, skillId: "s\($0.offset)", text: $0.element.1, rating: nil) },
              traps: traps,
              examples: (0..<examples).map { .init(id: "\(title)\($0)", guideId: "g",
                                                   example: .init(label: "Example", question: "Q\($0)?", steps: [], answer: "a")) },
              terms: [], formulas: [], remember: [], notes: [], leadTrapCount: leadTraps)
    }

    @Test("lectures sit under their exam part, the part's worked examples last, and a stray part goes to More practice")
    func grouping() throws {
        let parts = [
            part(1, "Lecture 1 · The Economic Way of Thinking"),
            part(1, "Lecture 2 · Demand"),
            part(1, "Lectures 1 to 5 · Worked examples", questions: 10, examples: 3),
            part(2, "Lecture 6 · Price Controls"),
            part(2, "Lectures 6 to 12 · Worked examples", questions: 10),
            part(10, "Mixed review: costs, elasticity, and pricing", examples: 2),
        ]
        let sections = try #require(ExamLayout.sections(parts))
        #expect(sections.map(\.title) == ["Lectures 1 to 5", "Lectures 6 to 12", "More practice"])
        #expect(sections[0].lectures.map(\.title) == ["Lecture 1 · The Economic Way of Thinking", "Lecture 2 · Demand"])
        #expect(sections[0].questionCount == 10)
        #expect(sections[0].overview?.examples.count == 3)
        #expect(sections[1].overview == nil)
        #expect(sections[2].lectures.map(\.number) == [10])
    }

    @Test("a guide with no lecture parts under its exam parts keeps the plain list")
    func plain() {
        #expect(ExamLayout.sections([part(1, "Functions", questions: 20), part(2, "Classes", questions: 20)]) == nil)
        #expect(ExamLayout.sections([part(1, "Loops"), part(1, "Part 1", questions: 10)]) == nil)
    }

    @Test("a lecture's title splits into its lecture label and its name")
    func heading() {
        #expect(ExamLayout.lectureHeading("Lecture 17 · What an Extra Worker Is Worth") == ("Lecture 17", "What an Extra Worker Is Worth"))
        #expect(ExamLayout.lectureHeading("Lectures 19 and 20 · What the Future Is Worth Today").label == "Lectures 19 and 20")
        #expect(ExamLayout.lectureHeading("Mixed review: costs").label == nil)
    }

    @Test("the professor's skills and traps lead; another guide's extra wording is kept apart, a near copy dropped")
    func focus() {
        let lecture = part(1, "Lecture 2 · Demand", sources: ["prof", "ai"], skills: [
            ("prof", "Read the height of a demand curve as what one more unit is worth to buyers (its marginal personal worth)."),
            ("ai", "Read the height of a demand curve as the marginal personal worth of one more unit."),
            ("ai", "Determine the direction of a demand shift based on changes in income, related good prices, tastes, or expectations."),
        ], traps: ["Calling a change in the good’s own price a shift in demand.",
                   "Incorrectly identifying a change in the good's own price as a shift in demand rather than a slide along the curve.",
                   "Confusing total personal worth with total spending or total revenue."], leadTraps: 1)
        let focus = ExamLayout.focus(lecture)
        #expect(focus.skills.count == 1)
        #expect(focus.moreSkills.map(\.text) == ["Determine the direction of a demand shift based on changes in income, related good prices, tastes, or expectations."])
        #expect(focus.traps.count == 1)
        #expect(focus.moreTraps == ["Confusing total personal worth with total spending or total revenue."])
    }

    @Test("a part from one guide, or with no skills from the lead guide, shows everything as its own")
    func focusSingle() {
        let one = part(1, "Lecture 9", skills: [("g", "Sort goods by rivalry and exclusion.")], traps: ["Free riding"])
        #expect(ExamLayout.focus(one).skills.count == 1 && ExamLayout.focus(one).moreSkills.isEmpty)
        let onlyExtra = part(1, "Lecture 9", sources: ["prof", "ai"], skills: [("ai", "Sort goods by rivalry and exclusion.")],
                             traps: ["Free riding"], leadTraps: 0)
        #expect(ExamLayout.focus(onlyExtra).skills.count == 1)
        #expect(ExamLayout.focus(onlyExtra).traps == ["Free riding"])
    }
}
