import Foundation
import GRDB
import Testing
@testable import GRASPCore

@Suite("HTML study guides")
struct HTMLStudyGuideTests {
    private let page = """
    <!DOCTYPE html><html><head><title></title>
    <style>
     body { color: red; }
     .x { margin: 0 }
    </style>
    <script>var junk = "Part 9 · Not a part";</script></head>
    <body>
    <header id="ally-beeline-theme-selector" data-beeline-skip=""><label>Bright</label></header>
    <main><section>
    <header><h2>What the Final Tests</h2><p>Thursday, December 3, 2026 &middot; 30 multiple-choice questions</p></header>
    <h3>Part 1 · Lectures 1 to 5 (10 questions)</h3>
    <p>The Exam 1 material, one lecture at a time. Each question tests an idea the course used again and again.</p>
    <h4>Lecture 1 · Thinking</h4>
    <p>You should be able to</p>
    <ul><li>Find the full cost of a choice: the money plus what you give up.</li>
        <li>Tell sunk costs from <strong>real</strong> costs &amp; ignore them.</li></ul>
    <div><p>Traps the wrong answers are built on</p>
    <ul><li>Calling something free because no money changes hands.</li></ul></div>
    <h4>Part 1 · Worked examples</h4>
    <details><summary>Example 1. A lunch special falls from $20 to $16 and sales rise from 5 to 6. Is demand elastic?</summary>
    <div><p>Quantity: 1 &divide; 5.5 = 18%. Price: 4 / 18 = 22%. So it is <strong>inelastic</strong>.</p></div></details>
    </section></main>
    <footer><a href="https://example.com"><span class="beeline-logo"></span><span>Powered by BeeLine Reader</span></a></footer>
    </body></html>
    """

    /// The space runs are matched by regular expressions; an invalid one
    /// leaves them alone on the Mac but empties every line on Windows.
    @Test("runs of spaces, tabs and non-breaking spaces become one space, in text and in table cells")
    func collapsesSpaces() throws {
        let html = "<p>supply \t&nbsp;\u{00A0}  demand</p><table><tr><td>price \u{00A0}\t floor</td></tr></table>"
        let text = try #require(HTMLTextReader.text(from: html))
        #expect(text.contains("supply demand"))
        #expect(text.contains("| price floor |"))
    }

    @Test("style, script, the reading tool's toolbar and credit line are dropped; entities and bullets are kept")
    func readsText() throws {
        let text = try #require(HTMLTextReader.text(from: page))
        #expect(!text.contains("color: red"))
        #expect(!text.contains("Not a part"))
        #expect(!text.contains("Bright"))
        #expect(!text.contains("Powered by"))
        #expect(text.contains("Thursday, December 3, 2026 · 30 multiple-choice questions"))
        #expect(text.contains("• Tell sunk costs from real costs & ignore them."))
        #expect(HTMLTextReader.text(from: "<html><body><script>x()</script></body></html>") == nil)
    }

    @Test("the parser reads the lecture as its own part and keeps the worked example with the exam part")
    func parses() throws {
        let document = StudyGuideParser.parse(try #require(HTMLTextReader.text(from: page)))
        #expect(document.parts.count == 2)
        let lecture = try #require(document.parts.first)
        #expect(lecture.number == 1)
        #expect(lecture.title == "Lecture 1 · Thinking")
        #expect(lecture.skills.count == 2)
        #expect(lecture.traps.count == 1)
        let exam = try #require(document.parts.last)
        #expect(exam.number == 1)
        #expect(exam.examples.count == 1)
        #expect(exam.examples.first?.answer?.contains("inelastic") == true)
    }

    @Test("an .html file is imported into a course as a study guide")
    func importsAsGuide() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("grasp-html-guide-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("Final Exam Study Guide.html")
        try page.write(to: url, atomically: false, encoding: .utf8)

        let db = try GRASPDatabase.inMemory()
        let courseId: String = try await db.queue.write { conn in
            let course = Course(semesterId: nil, name: "Micro")
            try course.insert(conn)
            return course.id
        }
        let summary = try await VaultScanner(database: db).importPaths([url], intoCourse: courseId)
        #expect(summary.studyGuidesImported == 1)
        let guides = try await db.queue.read { try StudyGuideActions.guides(forCourse: courseId, db: $0) }
        #expect(guides.count == 1)
        #expect(guides.first?.document()?.parts.first?.skills.count == 2)
    }

    private let lecturePage = """
    <html><body><main>
    <h3>Part 2 · Lectures 6 to 7 (10 questions)</h3>
    <p>The Exam 2 material, one lecture at a time.</p>
    <h4>Lecture 6 · Price Controls</h4>
    <p>You should be able to</p>
    <ul><li>Check whether a control binds: a ceiling matters only below the clearing price.</li></ul>
    <p>Traps the wrong answers are built on</p>
    <ul><li>Reading the amount buyers want at a ceiling as the amount traded.</li></ul>
    <h4>Lectures 7 and 8 · Who Really Pays?</h4>
    <p>You should be able to</p>
    <ul><li>Use the elasticity rule: the side with fewer ways out pays more.</li></ul>
    <h4>Part 2 · Worked examples</h4>
    <table><thead><tr><th>Weekly rent</th><th>Cottages renters want</th></tr></thead>
    <tbody><tr><th>$1,080</th><td>20</td></tr><tr><th>$680</th><td>70</td></tr></tbody></table>
    <table><thead><tr><th>Batch each week</th><th>Brewery’s own cost of it</th></tr></thead>
    <tbody><tr><th>1st</th><td>$120</td></tr></tbody></table>
    <details><summary>Example 4. Use the cottage table. The town caps the rent at $680. How many are rented?</summary>
    <div><p>Owners offer 40 at $680.</p></div></details>
    <details><summary>Example 6. Use the brewery table. How many batches does it make?</summary>
    <div><p>Four batches.</p></div></details>
    </main></body></html>
    """

    @Test("each lecture inside an exam part is its own part, and the worked examples stay with the exam part, after its lectures")
    func lecturesSplit() throws {
        let document = StudyGuideParser.parse(try #require(HTMLTextReader.text(from: lecturePage)))
        #expect(document.parts.map(\.title) == ["Lecture 6 · Price Controls", "Lectures 7 and 8 · Who Really Pays?", "Lectures 6 to 7 · Worked examples"])
        #expect(document.parts.allSatisfy { $0.number == 2 })
        #expect(document.parts[0].skills.count == 1)
        #expect(document.parts[0].traps.count == 1)
        #expect(document.parts[1].skills.count == 1)
        #expect(document.parts[2].questionCount == 10)
        #expect(document.parts[2].examples.count == 2)
        #expect(document.parts[0].questionCount == nil)
    }

    @Test("an example that names a table carries that table, and two tables in a row stay apart")
    func tablesTravelWithExamples() throws {
        let text = try #require(HTMLTextReader.text(from: lecturePage))
        #expect(text.contains("| Weekly rent | Cottages renters want |"))
        let examples = StudyGuideParser.parse(text).parts.flatMap(\.examples)
        let cottage = try #require(examples.first)
        #expect(cottage.question.contains("| $680 | 70 |"))
        #expect(!cottage.question.contains("Batch"))
        #expect(cottage.usesFigure != true)
        let brewery = try #require(examples.last)
        #expect(brewery.question.contains("| 1st | $120 |"))
        #expect(!brewery.question.contains("Weekly rent"))
    }

    @Test("a markdown guide's table goes with the example that uses it")
    func markdownTable() {
        let text = """
        Part 1 · Demand (5 questions)
        | Price | Quantity |
        |---|---|
        | $6 | 2 |
        | $4 | 5 |
        Example 1. Use the table. What is revenue at $4?
        $20.
        """
        let example = StudyGuideParser.parse(text).parts.first?.examples.first
        #expect(example?.question.contains("| $4 | 5 |") == true)
        #expect(example?.question.contains("---") == false)
    }
}
