import Testing
@testable import GRASP

@MainActor
@Suite("Build it")
struct BuildProgramTests {
    private let body = #"{"kind":"buildSteps","num":"1.3","order":2,"title":"T","question":"Q","given":"","steps":[{"ask":"A","code":"int f()\n{","wrong":["x"],"why":"w"},{"ask":"B","code":"    return 0;\n}","wrong":["y"],"why":"w"}]}"#

    @Test func decodesAndBuildsTheProgramInOrder() throws {
        let program = try #require(BuildProgram.decode(body, id: "row"))
        #expect(program.id == "row")
        #expect(program.code(upTo: 0) == "")
        #expect(program.code(upTo: 2) == "int f()\n{\n    return 0;\n}")
    }

    @Test func rejectsOtherBodies() {
        #expect(BuildProgram.decode(#"{"kind":"written","prompt":"p"}"#, id: "x") == nil)
    }

    @Test func tidyRemovesSharedIndentAndOuterBlankLines() {
        #expect(BuildProgram.tidy("\n    if (x)\n        y();\n\n") == "if (x)\n    y();")
    }

    @Test func typedCodeIgnoresSpacingButNotMeaning() {
        #expect(BuildProgram.matches("for(int i=0;i<n;i++){", "for (int i = 0; i < n; i++)\n{"))
        #expect(BuildProgram.matches("cout << “hi”;", "cout << \"hi\";"))
        #expect(!BuildProgram.matches("intx;", "int x;"))
        #expect(!BuildProgram.matches("if (a = b)", "if (a == b)"))
    }

    @Test func proseIsOptional() throws {
        #expect(try #require(BuildProgram.decode(body, id: "a")).isProse == false)
        let written = body.replacingOccurrences(of: #""num""#, with: #""prose":true,"num""#)
        #expect(try #require(BuildProgram.decode(written, id: "b")).isProse)
    }
}
