import Testing
@testable import GRASPCore

@Suite("TextCleaning")
struct TextCleaningTests {
    @Test("strips a base64 data URI image before anything else touches it")
    func stripsBase64Image() {
        let huge = String(repeating: "A", count: 5000)
        let text = "before ![](data:image/jpeg;base64,\(huge)) after"
        let cleaned = TextCleaning.stripBase64Images(text)
        #expect(cleaned == "before [image] after")
        #expect(cleaned.count < 100)
    }

    @Test("CRLF and CR line endings become LF")
    func normalizesLineEndings() {
        #expect(TextCleaning.normalizeLineEndings("a\r\nb\rc\nd") == "a\nb\nc\nd")
        #expect(TextCleaning.clean("x\r\ny\r\n") == "x\ny\n")
    }

    @Test("a CRLF note gives the same cards as an LF note")
    func crlfNoteParsesLikeLF() {
        let lf = "## Key Terms\n\n- **Echelon form** - a matrix with zero rows at the bottom, each leading entry right of the one above.\n- **Free variable** - a variable whose column holds no pivot, which may be assigned any value at all.\n"
        let crlf = lf.replacingOccurrences(of: "\n", with: "\r\n")
        let fromLF = PairParser.parse(Reflow.reflow(TextCleaning.clean(lf)))
        let fromCRLF = PairParser.parse(Reflow.reflow(TextCleaning.clean(crlf)))
        #expect(fromLF.count == 2)
        #expect(fromCRLF.map(\.front) == fromLF.map(\.front))
        #expect(fromCRLF.map(\.back) == fromLF.map(\.back))
    }

    @Test("a CRLF file still has its frontmatter split off")
    func crlfFrontmatter() {
        let raw = "---\r\ntype: lecture\r\ncourse: MAS 2103 / Linear Algebra\r\n---\r\n# Title\r\n"
        let (front, body) = FrontmatterParser.split(raw)
        #expect(front.type == "lecture")
        #expect(body == "# Title\n")
    }

    @Test("recognizes the empty-stub marker")
    func recognizesEmptyStub() {
        #expect(TextCleaning.isEmptyStub("*No notes or outline available for this entry.*"))
        #expect(!TextCleaning.isEmptyStub("Groundwater represents the largest reservoir of freshwater."))
    }

    @Test("extracts and removes a date line")
    func extractsDateLine() {
        let body = "*Date: October 28, 2025*\n\nSome real content here."
        let (date, cleaned) = TextCleaning.extractDateLine(body)
        #expect(date != nil)
        #expect(!cleaned.contains("*Date:"))
        #expect(cleaned.contains("Some real content"))
    }
}
