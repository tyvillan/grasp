import Foundation
#if canImport(FoundationNetworking)
// URLSession lives here off Apple platforms.
import FoundationNetworking
#endif

/// Talks to a local Ollama server (`127.0.0.1:11434`) for every AI feature.
/// Every failure mode (server not running, model not pulled, malformed JSON
/// back) falls back to returning the input untouched rather than throwing
/// -- callers never need a special case for "Ollama isn't set up," which is
/// the whole point of it being optional.
///
/// The prompts and parsers here are also what `CloudGenerator` runs: it
/// holds one of these built on a cloud `ChatTransport`, so a prompt fix
/// lands for both at once.
public struct OllamaGenerator: CardGenerator {
    private let baseURL: URL
    private let model: String
    private let transport: any ChatTransport
    private let wordBudget: Int
    private let callConcurrency: @Sendable () -> Int

    /// How many independent calls this pipeline may run at once. 1 for a
    /// local model; a cloud pipeline follows the plan setting.
    public var maxConcurrentCalls: Int { max(1, callConcurrency()) }

    /// Exposed so a stored overview can record which model wrote it.
    public var modelName: String { model }

    var serverURL: URL { baseURL }

    /// Most lectures run 900-1,700 words. At the default 1,200 -- and 900
    /// once LaTeX shrinks it -- they were cut in two, and each piece paid
    /// for its own plan, sections and figures: fourteen-odd calls and eight
    /// minutes for a 950-word note. At 1,800 (1,350 with math) a lecture is
    /// one piece, about half the calls. 1,800 words is roughly 2,500 tokens,
    /// plus instructions and the answer, well inside Ollama's 8K context.
    public var overviewContextWordBudget: Int { wordBudget }

    public init(
        baseURL: URL = URL(string: "http://127.0.0.1:11434")!,
        model: String = "qwen2.5:7b-instruct"
    ) {
        self.baseURL = baseURL
        self.model = model
        self.transport = OllamaTransport(baseURL: baseURL, model: model)
        self.wordBudget = 1_800
        self.callConcurrency = { 1 }
    }

    /// The prompt pipeline on another backend (see `CloudGenerator`).
    init(transport: any ChatTransport, model: String, wordBudget: Int,
         concurrency: @escaping @Sendable () -> Int = { 1 }) {
        self.callConcurrency = concurrency
        self.baseURL = URL(string: "http://127.0.0.1:11434")!
        self.model = model
        self.transport = transport
        self.wordBudget = wordBudget
    }

    public var isAvailable: Bool {
        get async { await OllamaTransport(baseURL: baseURL, model: model).isReachable }
    }

    private struct TagsResponse: Decodable {
        let models: [ModelEntry]
        struct ModelEntry: Decodable { let name: String }
    }

    /// The model names actually pulled on this server, for Settings'
    /// status section -- an empty array (never a thrown error) whether
    /// that's because the server is unreachable, in the 2-second budget
    /// every check in this type keeps, or reachable but genuinely bare.
    public func installedModels() async -> [String] {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        request.timeoutInterval = 2
        guard let (data, response) = try? await OllamaTransport.session.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(TagsResponse.self, from: data)
        else { return [] }
        return decoded.models.map(\.name)
    }

    /// Candidates are batched (per the design, ~15 at a time) so a single
    /// request/response stays small enough for a 7-8B local model to
    /// handle reliably; batches run sequentially to stay polite to a
    /// single local server with no concurrency budget of its own.
    private static let batchSize = 15

    public func refine(_ candidates: [CandidatePair], noteContext: String) async -> [GeneratedCard] {
        guard !candidates.isEmpty else { return [] }
        var results: [GeneratedCard] = []
        for batch in stride(from: 0, to: candidates.count, by: Self.batchSize) {
            let slice = Array(candidates[batch..<min(batch + Self.batchSize, candidates.count)])
            let refined = await refineBatch(slice, noteContext: noteContext)
            // A failed batch passes its cards through untouched -- the
            // protocol's fail-soft contract -- so the other batches of the
            // same note still count. The caller skips writing anything that
            // came back unchanged.
            results += refined.isEmpty
                ? slice.map { GeneratedCard(front: $0.front, back: $0.back) }
                : refined
        }
        return results
    }

    private func refineBatch(_ candidates: [CandidatePair], noteContext: String) async -> [GeneratedCard] {
        // Nothing back on failure, not the originals: the caller can't tell
        // an unchanged original from a refined card, and used to save every
        // failed batch as "refined by AI".
        let prompt = Self.refinePrompt(candidates: candidates, noteContext: noteContext)
        guard let content = try? await chat(prompt: prompt),
              let decoded = Self.decodeList(RefinedPairDTO.self, from: content),
              decoded.count == candidates.count
        else { return [] }
        return decoded.map { GeneratedCard(front: PlainMath.clean($0.front), back: PlainMath.clean($0.back)) }
    }

    public func generateAdditional(
        existing: [CandidatePair], noteContext: String, maxCount: Int, topic: String?
    ) async -> [GeneratedCard] {
        let result = await generateAdditionalResult(
            existing: existing, noteContext: noteContext, maxCount: maxCount, topic: topic)
        if case .cards(let cards) = result { return cards }
        return []
    }

    public func generateAdditionalResult(
        existing: [CandidatePair], noteContext: String, maxCount: Int, topic: String?
    ) async -> AdditionalNoteResult {
        guard maxCount > 0, !noteContext.isEmpty else { return .cards([]) }
        let prompt = Self.generateAdditionalPrompt(
            existing: existing, noteContext: noteContext, maxCount: maxCount, topic: topic
        )
        guard let content = try? await chat(prompt: prompt) else {
            return .failed("The model didn't answer.")
        }
        guard let decoded = Self.decodeList(RefinedPairDTO.self, from: content) else {
            return .failed("The model's reply couldn't be read.")
        }
        return .cards(Array(decoded.prefix(maxCount)).map {
            GeneratedCard(front: PlainMath.clean($0.front), back: PlainMath.clean($0.back))
        })
    }

    public func generateTestQuestions(
        existing: [CandidatePair], noteContext: String, maxCount: Int
    ) async -> [GeneratedTestQuestion] {
        guard maxCount > 0, !noteContext.isEmpty else { return [] }
        let prompt = Self.generateTestQuestionsPrompt(existing: existing, noteContext: noteContext, maxCount: maxCount)
        guard let content = try? await chat(prompt: prompt),
              let decoded = Self.decodeList(TestQuestionDTO.self, from: content)
        else { return [] }
        return Array(decoded.prefix(maxCount)).map {
            GeneratedTestQuestion(prompt: PlainMath.clean($0.prompt), correctAnswer: PlainMath.clean($0.answer),
                                  explanation: QuestionExplanation.clean($0.explanation))
        }
    }

    public func validateContext(
        front: String, back: String, noteContext: String, courseName: String
    ) async -> ContextValidation {
        guard !noteContext.isEmpty else { return ContextValidation(.valid) }
        let prompt = Self.validateContextPrompt(front: front, back: back, noteContext: noteContext, courseName: courseName)
        guard let content = try? await chat(prompt: prompt),
              let data = Self.salvageJSON(content).data(using: .utf8),
              let decoded = try? JSONDecoder().decode(ContextValidationDTO.self, from: data)
        else { return ContextValidation(.valid) }
        switch decoded.verdict.lowercased() {
        case "refine":
            guard let refined = decoded.refinedBack?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !refined.isEmpty
            else { return ContextValidation(.valid) }
            return ContextValidation(.refine(newBack: refined))
        case "reject":
            return ContextValidation(.reject)
        default:
            return ContextValidation(.valid)
        }
    }

    public func distractors(for correctAnswer: String, deckContext: [String], count: Int) async -> [String] {
        let fallback = Array(deckContext.filter { $0 != correctAnswer }.shuffled().prefix(count))
        guard !deckContext.isEmpty else { return fallback }
        let prompt = Self.distractorPrompt(correctAnswer: correctAnswer, deckContext: deckContext, count: count)
        guard let content = try? await chat(prompt: prompt),
              let decoded = Self.decodeList(String.self, from: content),
              !decoded.isEmpty
        else { return fallback }
        return Array(decoded.prefix(count))
    }

    /// Plans the lesson, then writes it one section at a time.
    ///
    /// Measured against a real lecture note, a single prompt asking for the
    /// whole lesson at once produced three one-sentence sections with topic
    /// headings -- and skipped five of the note's eight parts. A 7B asked
    /// for everything at once satisfies the JSON shape and quietly drops
    /// the harder instructions. Splitting it gives each call one job: the
    /// plan call decides *what* the lesson teaches, in order, stated as
    /// claims; each section call only has to teach one claim well. More
    /// calls, but each one is short, and the result is the difference
    /// between an outline and a lesson.
    ///
    /// Falls back to the single-shot prompt if the plan comes back unusable,
    /// so a model that struggles with the two-stage shape still produces
    /// something.
    public func generateOverview(
        noteTitle: String, courseName: String, noteContext: String,
        includeFormulas: Bool, partLabel: String?
    ) async -> GeneratedOverview {
        guard !noteContext.isEmpty else { return .empty }
        // The composer budgets one plan call plus an assumed number of
        // sections; this corrects that as soon as the real number is known.
        let progress = AIProgress.current
        let assumed = OverviewComposer.assumedSectionsPerPart

        let orientation = OverviewOrientation.isOrientation(noteTitle: noteTitle, noteContext: noteContext)
        let planPrompt = Self.lessonPlanPrompt(
            noteTitle: noteTitle, courseName: courseName, noteContext: noteContext,
            includeFormulas: includeFormulas && !orientation, partLabel: partLabel, orientation: orientation
        )
        // One retry before giving up on the plan. The same prompt on the
        // same note parses cleanly most of the time and occasionally
        // doesn't; the fallback below is both slower and worse, so a second
        // 40-second try is the cheaper way out.
        var plan: LessonPlan?
        for attempt in 0..<2 where plan == nil {
            if Task.isCancelled { return .empty }
            if attempt > 0 { progress?.expect(1) }
            progress?.begin("Planning the lesson")
            let response = try? await chat(prompt: planPrompt, maxTokens: 1_300)
            progress?.advance()
            if let response {
                let parsed = Self.parseLessonPlan(response)
                if !parsed.sections.isEmpty { plan = parsed }
            }
        }
        // A plan that leaves out parts of a long note is asked for again,
        // once, naming what it left out. The second plan is kept only if
        // it misses less.
        if let first = plan, !orientation {
            let headings = OverviewCoverage.noteHeadings(in: noteContext)
            let left = OverviewCoverage.missing(headings: headings, plannedText: first.sections.map { $0.heading + " " + $0.covers })
            if headings.count >= 6, left.count >= 3, !Task.isCancelled {
                progress?.expect(1)
                progress?.begin("Planning the parts the first plan missed")
                let again = Self.lessonPlanPrompt(
                    noteTitle: noteTitle, courseName: courseName, noteContext: noteContext,
                    includeFormulas: includeFormulas, partLabel: partLabel, orientation: false, alsoCover: left)
                if let response = try? await chat(prompt: again, maxTokens: 1_300) {
                    let parsed = Self.parseLessonPlan(response)
                    let remaining = OverviewCoverage.missing(headings: headings, plannedText: parsed.sections.map { $0.heading + " " + $0.covers })
                    if !parsed.sections.isEmpty, remaining.count < left.count { plan = parsed }
                }
                progress?.advance()
            }
        }
        if let plan {
            progress?.expect(plan.sections.count - assumed)
            // Sections are independent once the plan exists, so a cloud
            // plan that allows it writes several at once. Results are kept
            // in the plan's order, whichever finishes first.
            let headings = plan.sections.map(\.heading)
            let total = plan.sections.count
            let width = maxConcurrentCalls
            if Task.isCancelled { return .empty }
            progress?.begin(width > 1 ? "Writing \(total) sections" : "Writing section 1 of \(total)")
            let written = await AIConcurrency.map(Array(plan.sections.enumerated()), limit: width) { item -> OverviewSection? in
                let (index, planned) = item
                if Task.isCancelled { return nil }
                let prompt = Self.sectionPrompt(
                    courseName: courseName, noteContext: noteContext,
                    heading: planned.heading, covers: planned.covers,
                    lessonHeadings: headings, orientation: orientation
                )
                if width == 1 { progress?.begin("Writing section \(index + 1) of \(total)") }
                // Room for a worked example, its pictures and is/isn't pairs
                // on top of the paragraphs -- 1,000 cut the example off
                // mid-JSON.
                let response = try? await self.chat(prompt: prompt, maxTokens: 1_800)
                progress?.advance()
                guard let response,
                      let section = Self.parseSectionResponse(response, heading: planned.heading) else { return nil }
                progress?.addFinished(section.heading)
                return section
            }
            if Task.isCancelled { return .empty }
            let sections = written.compactMap { $0 ?? nil }
            if !sections.isEmpty {
                var document = plan.document
                document.sections = sections
                return GeneratedOverview(document: document)
            }
            // Every section failed: the fallback below is one more call.
            progress?.expect(1)
        } else {
            progress?.expect(1 - assumed)
        }

        if Task.isCancelled { return .empty }
        progress?.begin("Writing the lesson")
        defer { progress?.advance() }
        // Capped too: this is the call that, uncapped, once wrote
        // over 3,000 tokens and ran into the five-minute timeout.
        let prompt = Self.overviewPrompt(
            noteTitle: noteTitle, courseName: courseName, noteContext: noteContext,
            includeFormulas: includeFormulas && !orientation, partLabel: partLabel, orientation: orientation
        )
        guard let content = try? await chat(prompt: prompt, maxTokens: 2_000) else { return .empty }
        return GeneratedOverview(document: Self.parseOverviewResponse(content))
    }


    public func reviewSection(noteContext: String, section: OverviewSection) async -> [OverviewFix] {
        guard !noteContext.isEmpty, !section.paragraphs.isEmpty else { return [] }
        let prompt = Self.reviewPrompt(noteContext: noteContext, section: section)
        guard let content = try? await chat(prompt: prompt, maxTokens: 700),
              let data = Self.salvageJSON(content).data(using: .utf8),
              let dto = try? JSONDecoder().decode(ReviewDTO.self, from: data)
        else { return [] }
        return (dto.items ?? []).compactMap { item in
            guard let original = Self.clean(item.original) else { return nil }
            return OverviewFix(original: original, corrected: Self.clean(item.corrected))
        }
    }

    public func findRepetition(in document: OverviewDocument) async -> OverviewRepetition {
        guard document.sections.count > 2 else { return .none }
        let prompt = Self.repetitionPrompt(document: document)
        guard let content = try? await chat(prompt: prompt, maxTokens: 300),
              let data = Self.salvageJSON(content).data(using: .utf8),
              let dto = try? JSONDecoder().decode(RepetitionDTO.self, from: data)
        else { return .none }
        // The prompt numbers from 1, the way a person reads a list. Only
        // "most" counts as a repeat; "some" overlap is ordinary in a lesson
        // that builds one idea on the last.
        let sections = (dto.overlaps ?? []).compactMap { entry -> (repeated: Int, original: Int)? in
            guard let section = entry.section, let closest = entry.closest,
                  entry.repeats?.lowercased() == "most" else { return nil }
            return (section - 1, closest - 1)
        }
        // Its takeaway verdicts aren't used: on a real lesson it marked three
        // of four distinct takeaways as repeats. The deterministic
        // near-duplicate check in `OverviewReview.cleaned` handles those.
        return OverviewRepetition(sections: sections, takeaways: [])
    }

    private struct ReviewDTO: Decodable {
        let items: [Item]?
        struct Item: Decodable {
            let original: String?
            let corrected: String?
        }
    }

    private struct RepetitionDTO: Decodable {
        let overlaps: [Overlap]?
        let takeaways: [Int]?
        struct Overlap: Decodable {
            let section: Int?
            let closest: Int?
            let repeats: String?
        }
    }

    public func generateStudyGuidePart(
        deckName: String, courseName: String, noteContext: String, cardTerms: [String], problemCount: Int
    ) async -> GeneratedGuidePart {
        guard !noteContext.isEmpty, problemCount > 0 else { return .empty }
        let prompt = Self.studyGuidePartPrompt(
            deckName: deckName, courseName: courseName, noteContext: noteContext,
            cardTerms: cardTerms, problemCount: problemCount
        )
        // Room for the problems' worked steps as well as their answers.
        // A second try when the first gives nothing: a model that wasn't
        // loaded yet can fail its first request while it loads, and the
        // same request then succeeds.
        for attempt in 0..<2 {
            if Task.isCancelled { return .empty }
            if let content = try? await chat(prompt: prompt, maxTokens: 400 + 450 * problemCount),
               let part = Self.parseStudyGuidePart(content, title: deckName, problemLimit: problemCount) {
                return GeneratedGuidePart(part: part)
            }
            if attempt == 0 { AIProgress.current?.setNote("Trying \(deckName) once more") }
        }
        AIProgress.current?.setNote(nil)
        return .empty
    }

    public func generateFigures(
        noteTitle: String, courseName: String, noteContext: String, sectionHeadings: [String]
    ) async -> [GeneratedFigure] {
        guard !noteContext.isEmpty, !sectionHeadings.isEmpty else { return [] }
        let prompt = Self.figuresPrompt(
            noteTitle: noteTitle, courseName: courseName,
            noteContext: noteContext, sectionHeadings: sectionHeadings
        )
        guard let content = try? await chat(prompt: prompt, maxTokens: 500) else { return [] }
        return Self.parseFiguresResponse(content, sectionCount: sectionHeadings.count)
    }

    public func generateCharts(
        noteTitle: String, courseName: String, noteContext: String, sectionHeadings: [String]
    ) async -> [GeneratedChart] {
        guard !noteContext.isEmpty, !sectionHeadings.isEmpty else { return [] }
        let prompt = Self.chartsPrompt(
            noteTitle: noteTitle, courseName: courseName,
            noteContext: noteContext, sectionHeadings: sectionHeadings
        )
        guard let content = try? await chat(prompt: prompt, maxTokens: 900) else { return [] }
        return Self.parseChartsResponse(content, sectionCount: sectionHeadings.count)
    }

    // MARK: - HTTP

    private struct RefinedPairDTO: Decodable {
        let front: String
        let back: String
    }

    /// Every field optional, unlike `RefinedPairDTO`. A pair missing one of
    /// its two keys is worthless, so requiring both there is right. Here a
    /// missing `takeaways` key must not cost the sections -- one absent part
    /// is a thinner lesson, not a failed one.
    private struct OverviewDTO: Decodable {
        let title: String?
        let hook: String?
        let objectives: [String]?
        let sections: [SectionDTO]?
        let takeaways: [String]?
        let formulas: [FormulaDTO]?

        struct SectionDTO: Decodable {
            let heading: String?
            let paragraphs: [String]?
            let terms: [DefinitionDTO]?
            let check: CheckDTO?
        }

        struct DefinitionDTO: Decodable {
            let term: String?
            let definition: String?
            let example: String?
            let nonExample: String?
        }

        struct ExampleDTO: Decodable {
            let title: String?
            let setup: String?
            let steps: [StepDTO]?
            let outcome: String?

            struct StepDTO: Decodable {
                let action: String?
                let result: String?
                let why: String?
                let label: String?
                let visual: VisualDTO?
            }

            /// Every field optional, and `rows` forgiving of numbers written
            /// as numbers: a model asked for a grid of strings writes
            /// `[[1, 2], [3, 4]]` as often as `[["1", "2"], ...]`.
            struct VisualDTO: Decodable {
                let kind: String?
                let caption: String?
                let rows: [[FlexibleString]]?
                let bar: Int?
                let highlightRows: [Int]?
                let highlightColumns: [Int]?
                let vectors: [VectorDTO]?
                let combine: Bool?
                let nodes: [String]?
                let highlight: Int?
            }

            struct VectorDTO: Decodable {
                let label: String?
                let x: Double?
                let y: Double?
                let weight: Double?
            }

            struct FlexibleString: Decodable {
                let value: String
                init(from decoder: Decoder) throws {
                    let container = try decoder.singleValueContainer()
                    if let string = try? container.decode(String.self) { value = string }
                    else if let int = try? container.decode(Int.self) { value = String(int) }
                    else { value = OverviewFigures.format(try container.decode(Double.self)).replacingOccurrences(of: "−", with: "-") }
                }
            }
        }

        struct CheckDTO: Decodable {
            let question: String?
            let answer: String?
        }

        struct FormulaDTO: Decodable {
            let name: String?
            let latex: String?
            let plain: String?
            let meaning: String?
        }
    }

    private struct FiguresDTO: Decodable {
        let figures: [FigureDTO]?

        struct FigureDTO: Decodable {
            let section: LenientNumber?
            let kind: String?
            let caption: String?
            let equations: [[LenientNumber]]?
            let steps: [StepDTO]?
            let matrix: [[LenientNumber]]?
        }

        struct StepDTO: Decodable {
            let op: String?
            let target: LenientNumber?
            let source: LenientNumber?
            let multiplier: LenientNumber?
        }
    }

    /// A number however a model chose to write it. Row reduction is full of
    /// fractions, and a 7B writing JSON will put `-1/9` in quotes, write a
    /// Unicode minus, or emit an integer where a double was asked for --
    /// each of which a plain `Double` decode rejects, taking the whole
    /// figure with it.
    struct LenientNumber: Decodable {
        let value: Double?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Double.self) {
                value = number
            } else if let text = try? container.decode(String.self) {
                value = Self.parse(text)
            } else {
                value = nil
            }
        }

        static func parse(_ text: String) -> Double? {
            let cleaned = text
                .replacingOccurrences(of: "−", with: "-")
                .replacingOccurrences(of: " ", with: "")
            if let direct = Double(cleaned) { return direct }
            let parts = cleaned.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, let numerator = Double(parts[0]),
                  let denominator = Double(parts[1]), denominator != 0
            else { return nil }
            return numerator / denominator
        }
    }

    /// Salvage, decode and normalise one overview response. Internal so a
    /// test can drive the whole tolerance path -- fences, preambles,
    /// missing sections, newlines the model slipped in -- against real
    /// response text, without needing a server.
    static func parseOverviewResponse(_ raw: String) -> OverviewDocument {
        guard let data = salvageJSON(raw).data(using: .utf8),
              let decoded = try? JSONDecoder().decode(OverviewDTO.self, from: data)
        else { return .empty }
        return document(from: decoded)
    }

    /// Normalisation rather than decoding: drops entries missing their one
    /// required field, trims, collapses any newline the model slipped in
    /// despite being asked not to, and caps each section. The caps are the
    /// same "one chatty response must not flood the view" guard
    /// `generateAdditionalCards` applies with `maxPerNote`.
    private static func document(from dto: OverviewDTO) -> OverviewDocument {
        func clean(_ text: String?) -> String? {
            guard let text else { return nil }
            let collapsed = text
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return collapsed.isEmpty ? nil : collapsed
        }

        let sections = (dto.sections ?? []).compactMap { entry -> OverviewSection? in
            let paragraphs = (entry.paragraphs ?? []).compactMap(clean)
                .prefix(OverviewLimits.paragraphsPerSection)
            // A heading with nothing under it isn't a section, and neither
            // is prose with no heading to hang it on.
            guard let heading = clean(entry.heading), !paragraphs.isEmpty else { return nil }
            let terms = (entry.terms ?? []).compactMap { term -> OverviewDefinition? in
                guard let name = clean(term.term), let text = clean(term.definition) else { return nil }
                return OverviewDefinition(term: name, text: text)
            }.prefix(OverviewLimits.termsPerSection)
            // A question with no answer is dropped rather than shown bare:
            // the whole point of the reveal is being able to check yourself.
            let check = entry.check.flatMap { check -> OverviewCheck? in
                guard let question = clean(check.question), let answer = clean(check.answer)
                else { return nil }
                return OverviewCheck(question: question, answer: answer)
            }
            return OverviewSection(
                heading: heading, paragraphs: Array(paragraphs), terms: Array(terms), check: check
            )
        }.prefix(OverviewLimits.sections)

        let formulas = (dto.formulas ?? []).compactMap { entry -> OverviewFormula? in
            guard let name = clean(entry.name) else { return nil }
            let latex = clean(entry.latex)
            // A formula with neither a written form nor LaTeX is a heading,
            // not a formula.
            guard let plain = clean(entry.plain) ?? latex.map(LatexPlainText.render) else { return nil }
            return OverviewFormula(
                name: name, latex: latex, plain: plain, meaning: clean(entry.meaning)
            )
        }.prefix(OverviewLimits.formulas)

        return OverviewDocument(
            title: clean(dto.title),
            hook: clean(dto.hook),
            objectives: Array((dto.objectives ?? []).compactMap(clean).prefix(OverviewLimits.objectives)),
            sections: Array(sections),
            takeaways: Array((dto.takeaways ?? []).compactMap(clean).prefix(OverviewLimits.takeaways)),
            formulas: Array(formulas)
        )
    }

    // MARK: - Two-stage lesson

    struct PlannedSection: Equatable {
        let heading: String
        /// What part of the note this section teaches, in the plan's own
        /// words -- the section call's brief.
        let covers: String
    }

    /// The first stage's result: everything about the lesson except the
    /// sections' prose, plus the list of sections still to be written.
    struct LessonPlan: Equatable {
        var document: OverviewDocument
        var sections: [PlannedSection]
    }

    private struct PlanDTO: Decodable {
        let title: String?
        let hook: String?
        let objectives: [String]?
        let sections: [PlannedDTO]?
        let takeaways: [String]?
        let formulas: [OverviewDTO.FormulaDTO]?

        struct PlannedDTO: Decodable {
            let heading: String?
            let covers: String?
        }
    }

    private struct SectionBodyDTO: Decodable {
        let claim: String?
        let paragraphs: [String]?
        let terms: [OverviewDTO.DefinitionDTO]?
        let example: OverviewDTO.ExampleDTO?
        let check: OverviewDTO.CheckDTO?
    }

    static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        let collapsed = text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.isEmpty ? nil : collapsed
    }

    static func parseLessonPlan(_ raw: String) -> LessonPlan {
        guard let data = salvageJSON(raw).data(using: .utf8),
              let dto = try? JSONDecoder().decode(PlanDTO.self, from: data)
        else { return LessonPlan(document: .empty, sections: []) }

        let planned = (dto.sections ?? []).compactMap { entry -> PlannedSection? in
            guard let heading = clean(entry.heading) else { return nil }
            return PlannedSection(heading: heading, covers: clean(entry.covers) ?? heading)
        }
        var seen: Set<String> = []
        let unique = planned.filter { seen.insert(AnswerGrading.normalize($0.heading)).inserted }

        let formulas = (dto.formulas ?? []).compactMap { entry -> OverviewFormula? in
            guard let name = clean(entry.name) else { return nil }
            let latex = clean(entry.latex)
            guard let plain = clean(entry.plain) ?? latex.map(LatexPlainText.render) else { return nil }
            return OverviewFormula(name: name, latex: latex, plain: plain, meaning: clean(entry.meaning))
        }
        let document = OverviewDocument(
            title: clean(dto.title),
            hook: clean(dto.hook),
            objectives: Array((dto.objectives ?? []).compactMap(clean).prefix(OverviewLimits.objectives)),
            sections: [],
            takeaways: Array((dto.takeaways ?? []).compactMap(clean).prefix(OverviewLimits.takeaways)),
            formulas: Array(formulas.prefix(OverviewLimits.formulas))
        )
        return LessonPlan(document: document, sections: Array(unique.prefix(OverviewLimits.sections)))
    }

    /// One section's body, headed by the claim the section call stated
    /// after writing it -- or the plan's heading when that claim doesn't
    /// read as one.
    ///
    /// Measured on a real lecture: a plan call told to "write claims, not
    /// topics" still produced "Consistency and Inconsistency" and
    /// "Augmented Matrices". Asking the model to state the insight of a
    /// section it has *just written* is a summarising task rather than a
    /// style rule, and a 7B is far better at those.
    static func parseSectionResponse(_ raw: String, heading: String) -> OverviewSection? {
        guard let data = salvageJSON(raw).data(using: .utf8),
              let dto = try? JSONDecoder().decode(SectionBodyDTO.self, from: data)
        else { return nil }
        let paragraphs = (dto.paragraphs ?? []).compactMap(clean).prefix(OverviewLimits.paragraphsPerSection)
        guard !paragraphs.isEmpty else { return nil }
        let terms = (dto.terms ?? []).compactMap { term -> OverviewDefinition? in
            guard let name = clean(term.term), let text = clean(term.definition) else { return nil }
            return OverviewDefinition(term: name, text: text,
                                      example: clean(term.example), nonExample: clean(term.nonExample))
        }.prefix(OverviewLimits.termsPerSection)
        let check = dto.check.flatMap { check -> OverviewCheck? in
            guard let question = clean(check.question), let answer = clean(check.answer) else { return nil }
            return OverviewCheck(question: question, answer: answer)
        }
        return OverviewSection(
            heading: readsAsClaim(clean(dto.claim)) ?? heading,
            paragraphs: Array(paragraphs), terms: Array(terms),
            example: dto.example.flatMap(workedExample), check: check
        )
    }

    /// A worked example with at least two usable steps, or nil. The
    /// composer separately drops any whose numbers aren't in the note.
    private static func workedExample(_ dto: OverviewDTO.ExampleDTO) -> OverviewWorkedExample? {
        let steps = (dto.steps ?? []).compactMap { step -> OverviewExampleStep? in
            guard let action = clean(step.action) else { return nil }
            return OverviewExampleStep(action: action, result: clean(step.result), why: clean(step.why),
                                       label: clean(step.label), visual: step.visual.flatMap(stepVisual))
        }.prefix(OverviewLimits.exampleSteps)
        guard steps.count >= 2 else { return nil }
        return OverviewWorkedExample(title: clean(dto.title), setup: clean(dto.setup),
                                     steps: Array(steps), outcome: clean(dto.outcome))
    }

    private static func stepVisual(_ dto: OverviewDTO.ExampleDTO.VisualDTO) -> OverviewStepVisual? {
        guard let raw = dto.kind?.lowercased(), let kind = OverviewStepVisual.Kind(rawValue: raw) else { return nil }
        return OverviewStepVisual(
            kind: kind, caption: clean(dto.caption),
            rows: dto.rows?.map { $0.map(\.value) }, bar: dto.bar,
            highlightRows: dto.highlightRows, highlightColumns: dto.highlightColumns,
            vectors: dto.vectors?.compactMap { v in
                guard let x = v.x, let y = v.y else { return nil }
                return VisualVector(label: clean(v.label), x: x, y: y, weight: v.weight)
            },
            combine: dto.combine, nodes: dto.nodes?.compactMap(clean), highlight: dto.highlight
        )
    }

    /// A claim states something, so it's a sentence of some length rather
    /// than a two-word label. Crude, but it only has to tell "Augmented
    /// Matrices" apart from "You can drop the variables and work with the
    /// numbers alone" -- and a false negative just keeps the plan's heading.
    static func readsAsClaim(_ text: String?) -> String? {
        guard var text else { return nil }
        let words = text.split(separator: " ").count
        // Upper bound from real output: qwen3.5 wrote 23-word "headings"
        // that were really topic sentences; past ~16 words a heading stops
        // being scannable, so the plan's shorter one is kept instead.
        guard words >= 5, words <= 16 else { return nil }
        // A question poses the insight instead of stating it, and these
        // openers are topic labels dressed as sentences -- all seen from a
        // real 7B in place of a claim.
        if text.hasSuffix("?") { return nil }
        let lowered = text.lowercased()
        let labelOpeners = ["what is", "what are", "how to", "introduction to", "understanding",
                            "the power of", "overview of", "an overview", "exploring", "visualizing"]
        if labelOpeners.contains(where: { lowered.hasPrefix($0) }) { return nil }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// Salvage, decode and validate a figures response. Anything that
    /// doesn't survive `OverviewFigures.validate` is dropped, and so is a
    /// figure pointing at a section that doesn't exist -- a figure beside
    /// the wrong idea misleads worse than a missing one.
    static func parseFiguresResponse(_ raw: String, sectionCount: Int) -> [GeneratedFigure] {
        guard let data = salvageJSON(raw).data(using: .utf8),
              let decoded = try? JSONDecoder().decode(FiguresDTO.self, from: data)
        else { return [] }

        var result: [GeneratedFigure] = []
        var usedSections: Set<Int> = []
        for entry in decoded.figures ?? [] {
            guard result.count < OverviewLimits.figures,
                  let kindName = entry.kind, let kind = OverviewFigure.Kind(rawValue: kindName),
                  let sectionNumber = entry.section?.value.flatMap(Self.wholeNumber),
                  (1...sectionCount).contains(sectionNumber),
                  // One figure per section: two stacked figures beside one
                  // idea is a slideshow, not a lesson.
                  usedSections.insert(sectionNumber).inserted
            else { continue }

            let steps = (entry.steps ?? []).compactMap { step -> RowOperation? in
                guard let opName = step.op?.lowercased(),
                      let op = RowOperation.Kind(rawValue: opName),
                      let target = step.target?.value.flatMap(Self.wholeNumber)
                else { return nil }
                return RowOperation(
                    kind: op, target: target,
                    source: step.source?.value.flatMap(Self.wholeNumber),
                    multiplier: step.multiplier?.value
                )
            }
            let caption = entry.caption?.trimmingCharacters(in: .whitespacesAndNewlines)
            let figure = OverviewFigure(
                kind: kind,
                caption: caption?.isEmpty == false ? caption : nil,
                equations: entry.equations?.map { $0.compactMap(\.value) },
                steps: steps,
                matrix: entry.matrix?.map { $0.compactMap(\.value) }
            )
            guard let valid = OverviewFigures.validate(figure) else { continue }
            result.append(GeneratedFigure(sectionIndex: sectionNumber - 1, figure: valid))
        }
        return result
    }

    private struct ChartsDTO: Decodable {
        let charts: [ChartDTO]?

        struct ChartDTO: Decodable {
            let section: LenientNumber?
            let kind: String?
            let caption: String?
            let quantityLabel: String?
            let priceLabel: String?
            let demand: [[LenientNumber]]?
            let supply: [[LenientNumber]]?
            let demandBefore: [[LenientNumber]]?
            let supplyBefore: [[LenientNumber]]?
            let ceiling: LenientNumber?
            let floor: LenientNumber?
            let tax: LenientNumber?
            let marginalCost: LenientNumber?
            let showSurplus: Bool?
            let xGood: String?
            let yGood: String?
            let frontiers: [FrontierDTO]?
        }

        struct FrontierDTO: Decodable {
            let name: String?
            let maxX: LenientNumber?
            let maxY: LenientNumber?
        }
    }

    /// Salvage, decode and validate a charts response: a chart that can't be
    /// drawn, or that points at a section that isn't there, is dropped.
    static func parseChartsResponse(_ raw: String, sectionCount: Int) -> [GeneratedChart] {
        guard let data = salvageJSON(raw).data(using: .utf8),
              let decoded = try? JSONDecoder().decode(ChartsDTO.self, from: data)
        else { return [] }
        func points(_ raw: [[LenientNumber]]?) -> [[Double]]? {
            raw.map { $0.map { $0.compactMap(\.value) } }
        }
        var result: [GeneratedChart] = []
        var usedSections: Set<Int> = []
        for entry in decoded.charts ?? [] {
            guard result.count < 3, let kind = entry.kind,
                  let sectionNumber = entry.section?.value.flatMap(Self.wholeNumber),
                  (1...sectionCount).contains(sectionNumber),
                  usedSections.insert(sectionNumber).inserted
            else { continue }
            var chart = OverviewChart(kind: kind)
            let caption = entry.caption?.trimmingCharacters(in: .whitespacesAndNewlines)
            chart.caption = caption?.isEmpty == false ? caption : nil
            chart.quantityLabel = entry.quantityLabel
            chart.priceLabel = entry.priceLabel
            chart.demand = points(entry.demand)
            chart.supply = points(entry.supply)
            chart.demandBefore = points(entry.demandBefore)
            chart.supplyBefore = points(entry.supplyBefore)
            chart.ceiling = entry.ceiling?.value
            chart.floor = entry.floor?.value
            chart.tax = entry.tax?.value
            chart.marginalCost = entry.marginalCost?.value
            chart.showSurplus = entry.showSurplus
            chart.xGood = entry.xGood
            chart.yGood = entry.yGood
            chart.frontiers = entry.frontiers?.compactMap { item in
                guard let x = item.maxX?.value, let y = item.maxY?.value else { return nil }
                return OverviewChart.Frontier(name: item.name ?? "", maxX: x, maxY: y)
            }
            guard let valid = OverviewCharts.validate(chart) else { continue }
            result.append(GeneratedChart(sectionIndex: sectionNumber - 1, chart: valid))
        }
        return result
    }

    private struct TestQuestionDTO: Decodable {
        let prompt: String
        let answer: String
        /// Optional so a model that leaves it out still gives a question.
        let explanation: String?
    }

    private struct ContextValidationDTO: Decodable {
        let verdict: String
        let refinedBack: String?
    }

    /// `maxTokens` caps how much one answer can write. Generation is where
    /// the time and heat go on a local model, which occasionally runs on far
    /// past what was asked for. Each cap is about twice a normal answer.
    /// Plain-text (not JSON) completion, for what JSON mode breaks: code.
    func chatText(prompt: String, maxTokens: Int?) async throws -> String {
        try await transport.complete(prompt: Self.plainNotationRule + prompt, json: false, maxTokens: maxTokens)
    }

    func chat(prompt: String, json: Bool = true, maxTokens: Int? = nil) async throws -> String {
        try await transport.complete(prompt: Self.plainNotationRule + prompt, json: json, maxTokens: maxTokens)
    }

    /// GRASP shows text as it is: it can't typeset LaTeX, so a `$x_3$` or a
    /// `\frac` reaches the student as raw symbols. Said first, so it
    /// outweighs the habit; `PlainMath` cleans what slips through.
    static let plainNotationRule = """
    Write all mathematics in plain text, never LaTeX: no dollar signs around math and no backslash commands such as \\frac, \\times or \\begin. \
    Write subscripts as x_3, powers as x^2, square roots as sqrt(x), and fractions as (a)/(b). Keep dollar signs for money only.


    """

    // MARK: - Salvage

    /// Ollama's `format: "json"` constrains the *grammar* of the response,
    /// not the model's habit of wrapping it in a ```json fence or opening
    /// with "Here is the JSON:". Every decode in this file used to go
    /// straight from `content` into `JSONDecoder`, so one stray character
    /// meant the whole call silently returned its fallback with nothing
    /// logged and nothing retried.
    ///
    /// This is deliberately salvage and not *repair*: no quote balancing,
    /// no comma insertion, nothing that could turn a broken response into a
    /// plausible-looking wrong one. Just the two things that actually
    /// happen -- a code fence and surrounding prose -- both handled by
    /// taking the outermost bracketed span. Anything it can't find it
    /// returns untouched, so a genuinely malformed response still falls
    /// back exactly as before.
    /// Reads a list out of a response, whatever shape the list arrived in.
    ///
    /// Ollama's JSON mode only produces a top-level *object*: asked for an
    /// array, a model in that mode returns just the first element. Every
    /// list-shaped call here asked for an array and decoded `[T]`, so every
    /// one of them failed -- "Add More Cards" always added nothing, AI test
    /// questions never arrived, and refining silently changed nothing. The
    /// prompts now ask for `{"items": [...]}`; this also accepts a bare
    /// array, a list under some other key, or a lone element, so a model
    /// that answers in any of those shapes still gets through.
    static func decodeList<T: Decodable>(_ type: T.Type, from raw: String) -> [T]? {
        guard let data = salvageJSON(raw).data(using: .utf8),
              let top = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else { return nil }
        let elements: [Any]
        if let array = top as? [Any] {
            elements = array
        } else if let object = top as? [String: Any] {
            if let items = object["items"] as? [Any] {
                elements = items
            } else if let list = object.values.compactMap({ $0 as? [Any] }).first, object.count == 1 {
                elements = list
            } else {
                elements = [object]
            }
        } else {
            return nil
        }
        return elements.compactMap { element in
            guard JSONSerialization.isValidJSONObject([element]),
                  let data = try? JSONSerialization.data(withJSONObject: [element])
            else { return nil }
            return (try? JSONDecoder().decode([T].self, from: data))?.first
        }
    }

    /// A row or section number from a model, or nil. `Int(Double)` traps
    /// on infinity, NaN or anything past Int's range, and a model can send
    /// "inf" or 1e20 as happily as 2.
    static func wholeNumber(_ value: Double) -> Int? {
        guard value.isFinite, abs(value) < 1_000_000 else { return nil }
        return Int(value.rounded())
    }

    static func salvageJSON(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            if let newline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: newline)...])
            }
            if let close = text.range(of: "```", options: .backwards) {
                text = String(text[..<close.lowerBound])
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let first = text.firstIndex(where: { $0 == "{" || $0 == "[" }) else { return text }
        let closer: Character = text[first] == "{" ? "}" : "]"
        guard let last = text.lastIndex(of: closer), last > first else { return text }
        return String(text[first...last])
    }


    // MARK: - Prompts

    static func refinePrompt(candidates: [CandidatePair], noteContext: String) -> String {
        let items = candidates.enumerated()
            .map { "\($0.offset). front: \"\($0.element.front)\" back: \"\($0.element.back)\"" }
            .joined(separator: "\n")
        return """
        You are cleaning up flashcards auto-extracted from a student's lecture notes. \
        For each numbered pair below, first check whether the front actually names the concept \
        the back describes. If the front is garbled, truncated, or clearly mislabeled -- it doesn't \
        match what the back is really about -- replace it entirely with the correct short term or \
        question for that concept, grounded only in the note context below. Otherwise, leave the \
        term's meaning alone and only fix minor wording or OCR/parsing artifacts. For the back, \
        rewrite it as a concise, accurate answer. Do not invent facts not implied by the note context. \
        \(CardQuality.unchangedRule) \(CardQuality.groundingRule)

        Note context:
        \(noteContext.prefix(2000))

        Pairs:
        \(items)

        Respond with ONLY one JSON object shaped {"items": [...]}, where items holds exactly \
        \(candidates.count) objects, in the same order, each shaped {"front": "...", "back": "..."}. \
        No other text.
        """
    }

    /// Deliberately more restrictive than `refinePrompt`: this one is
    /// allowed to add cards the parser never produced, so the instruction
    /// to stay grounded in the note text (and to prefer an empty array
    /// over a forced answer) matters even more here than it does there.
    /// `topic`, when given, narrows *where to look* -- it never relaxes
    /// the "don't add outside knowledge" instruction below it.
    static func generateAdditionalPrompt(
        existing: [CandidatePair], noteContext: String, maxCount: Int, topic: String? = nil
    ) -> String {
        let covered = existing.map { "- \($0.front): \($0.back)" }.joined(separator: "\n")
        let trimmedTopic = topic?.trimmingCharacters(in: .whitespacesAndNewlines)
        let focusLine = (trimmedTopic?.isEmpty == false) ? "Focus especially on: \(trimmedTopic!).\n\n" : ""
        return """
        You are a student's study assistant. Below is one of their lecture notes, and the flashcards \
        already made from it. Your job is to find, at most, \(maxCount) additional concept(s) this \
        note itself mentions or clearly implies but that aren't covered by an existing card yet -- \
        for example a term used in passing but never given its own definition, or a listed item \
        without an example. Every fact on a new card must be directly supported by the note text \
        below. Do not add outside knowledge, and do not invent an example, number, or date that \
        isn't in the note. If you can't find any such gap, return an empty array -- that is a normal \
        and expected result, not a failure. \(CardQuality.skipRule) \(CardQuality.groundingRule)

        \(focusLine)Note:
        \(noteContext.prefix(3000))

        Cards already made from this note:
        \(covered.isEmpty ? "(none yet)" : covered)

        Respond with ONLY one JSON object shaped {"items": [...]}, where items holds at most \
        \(maxCount) objects, each shaped {"front": "...", "back": "..."}. Return {"items": []} if \
        there is nothing worth adding. No other text.
        """
    }

    /// Same grounding contract as `generateAdditionalPrompt` (every fact
    /// must come from `noteContext`, an empty array is a normal result),
    /// but asks for a `{"prompt","answer"}` shape rather than
    /// `{"front","back"}` -- deliberately different field names so the
    /// model reads this as "ask a question, state its answer" rather than
    /// "flashcard term/definition." These are test-only and never
    /// persisted, so there's no `topic` steering parameter to plumb here.
    static func generateTestQuestionsPrompt(
        existing: [CandidatePair], noteContext: String, maxCount: Int
    ) -> String {
        let covered = existing.map { "- \($0.front): \($0.back)" }.joined(separator: "\n")
        return """
        You are a student's study assistant, writing practice questions for a test. Below is one \
        of their lecture notes, and the flashcards already made from it. Write, at most, \(maxCount) \
        short free-response practice question(s) that test understanding of this note -- prefer \
        something that requires connecting or applying an idea from the note over one that just \
        restates an existing card word-for-word. Every fact in the question and its answer must be \
        directly supported by the note text below. Do not add outside knowledge, and do not invent \
        an example, number, or date that isn't in the note. If the note doesn't support any good \
        question beyond what's already covered, return an empty array -- that is a normal and \
        expected result, not a failure. \(CardQuality.skipRule) \(CardQuality.groundingRule)

        Note:
        \(noteContext.prefix(3000))

        Cards already made from this note:
        \(covered.isEmpty ? "(none yet)" : covered)

        Respond with ONLY one JSON object shaped {"items": [...]}, where items holds at most \
        \(maxCount) objects, each shaped {"prompt": "...", "answer": "...", "explanation": "..."}. The \
        explanation follows these rules: \(QuestionExplanation.styleRules) Return {"items": []} \
        if there is nothing worth asking. No other text.
        """
    }

    /// Checks one already-extracted card's definition for the same
    /// "assignment logistics, not a definition" shape `PairParser`'s own
    /// deterministic filters catch by keyword/pattern -- this is the
    /// semantic backstop for the cases those miss (a rubric mention
    /// phrased as if it were content, a document-specific label, a vague
    /// fragment that reads grammatically fine but explains nothing).
    ///
    /// Two judgments, kept explicitly separate, because collapsing them
    /// into one is what caused a real bug: the model would take a bad
    /// card and just smooth over/summarize whatever text it was given --
    /// on Tyler's real College Writing course, "Con" (a garbled 3-point
    /// list about animal testing) came back truncated to its first
    /// clause, and "Topic Sentence"/"Thesis" came back nearly verbatim
    /// unchanged, none of them an actual definition of the term. First
    /// judge whether the TERM itself is a real, general course concept at
    /// all (independent of how bad its extracted definition is) -- a
    /// student's own essay-draft heading or an assignment instruction
    /// isn't one, no matter how it's phrased. Only for a term that
    /// passes that bar does a `refine` verdict ask for a *brand-new*
    /// general definition from the model's own subject knowledge, with
    /// summarizing/paraphrasing the specific extracted text explicitly
    /// ruled out.
    static func validateContextPrompt(
        front: String, back: String, noteContext: String, courseName: String
    ) -> String {
        """
        You are checking flashcards auto-extracted from a student's notes for the course \
        "\(courseName)". A flashcard's front is a term and its back should be a general, \
        academically accurate definition of that term -- the kind of definition that belongs in a \
        course glossary, true regardless of which specific assignment or example it came from.

        Term: \(front)
        Extracted definition: \(back)

        For reference, the note this was extracted from:
        \(noteContext.prefix(2000))

        First, decide: is "\(front)" itself a real, general concept a student in "\(courseName)" would \
        need to know -- the kind of term that belongs in a glossary -- or is it just a label specific \
        to this one document (a draft's section heading, an assignment instruction, a personal \
        narrative, a fragment)? Judge the TERM itself, not the quality of its extracted definition -- a \
        real term can still have a bad extracted definition.

        If "\(front)" is NOT a real general concept -- it only makes sense as a label for this \
        document's own specific content -- respond {"verdict": "reject"}.

        If "\(front)" IS a real general concept:
        - If the extracted definition already states the general concept accurately, respond \
        {"verdict": "valid"}.
        - Otherwise respond {"verdict": "refine", "refinedBack": "..."} with a brand-new, general, \
        academically accurate definition of the concept, written from your own knowledge of the \
        subject. Do NOT summarize, paraphrase, or shorten the extracted text or the note's specific \
        example -- state what the term actually means in general, the way a glossary would, even if \
        that differs from what the specific extracted text or note said.

        Respond with ONLY one JSON object shaped {"verdict": "...", "refinedBack": "..."} \
        ("refinedBack" only needed when verdict is "refine"). No other text.
        """
    }

    static func distractorPrompt(correctAnswer: String, deckContext: [String], count: Int) -> String {
        let examples = deckContext.prefix(20).map { "- \($0)" }.joined(separator: "\n")
        return """
        The correct answer to a flashcard question is: "\(correctAnswer)"

        Here are other real answers from the same deck, for style and topic grounding:
        \(examples)

        Generate \(count) plausible but definitely incorrect distractor answers for a multiple-choice \
        question, in the same style and length as the correct answer. They must be clearly wrong to \
        someone who knows the material, not near-duplicates of the correct answer.

        Respond with ONLY one JSON object shaped {"items": [...]}, where items holds \(count) \
        strings. No other text.
        """
    }

    /// The whole-note overview pass. Three things set it apart from every
    /// other prompt in this file, and all three are deliberate.
    ///
    /// First, `noteContext` is interpolated whole -- no `.prefix(N)`. Every
    /// other prompt caps its context because a per-card refinement that
    /// sees 2,000 of a note's 5,000 characters is slightly worse. A
    /// whole-note overview that sees the same 2,000 is simply wrong, and
    /// silently so: it describes the first third of a lecture while
    /// presenting itself as describing the lecture. `OverviewChunker` has
    /// already guaranteed what arrives here fits.
    ///
    /// Second, it insists on single-line strings everywhere: an unescaped
    /// newline inside a JSON string is where a local 7B model's response
    /// actually breaks.
    ///
    /// Third -- and this is the one that inverts every other prompt in this
    /// file -- it asks the model to *explain* rather than to stay inside
    /// the note's own words. The flashcard prompts are grounded hard for
    /// good reason: a card is memorised, so a fact the lecture never taught
    /// is a liability. An overview is read, and a model told to work only
    /// from the note's wording produces a reformatted copy of the student's
    /// notes -- which is exactly what the first version of this shipped,
    /// and exactly what it was supposed to prevent. The boundary that
    /// replaces it is topical rather than verbal: explain the concepts this
    /// note raises, however well you can, but do not wander onto concepts
    /// it doesn't raise.
    static func overviewPrompt(
        noteTitle: String, courseName: String, noteContext: String,
        includeFormulas: Bool, partLabel: String? = nil, orientation: Bool = false
    ) -> String {
        let orientationLine = orientation ? orientationRules + "\n" : ""
        let partLine = partLabel.map { label in
            """
            This note is long, so you are being shown one piece of it: \(label). Cover only what \
            this piece raises -- the other pieces are being handled separately, so do not try to \
            cover the whole note here.


            """
        } ?? ""
        let formulaSection = includeFormulas
            ? """
            - formulas: every formula, equation or named rule the note states, with what its \
            symbols stand for.

            """
            : ""
        let formulaShape = includeFormulas
            ? ", \"formulas\": [{\"name\": \"...\", \"latex\": \"...\", \"plain\": \"...\", \"meaning\": \"...\"}]"
            : ""
        return """
        You are writing a short lesson for the course "\(courseName)", in the style of \
        3Blue1Brown: curious, visual, and built so the reader discovers each idea instead of \
        being told it. A student took the notes below and wants to truly understand them -- not \
        a summary, and not their notes handed back in different words.

        How to write it:
        \(orientationLine)- Start from a concrete question the lecture answers, in everyday words a beginner \
        understands, something that makes the reader want to know.
        \(beginnerRules)
        - Show a concrete case with real numbers before the general rule. Let the reader see the \
        pattern, then give it its name.
        - Explain why each idea has to be true, not just that it is. Say what someone would \
        notice, and why that forces the conclusion.
        - Talk to the reader: use you and we, and phrases like notice that, or what if.
        - Every section heading is a full claim that states the insight, like Swapping two \
        equations cannot change the answer -- never a bare topic like Interchange.
        - Keep paragraphs to one or two short sentences, one or two paragraphs per section. The \
        reader skims; never explain how code works in prose.
        - Write math in plain text, like x + 5y = 7 or R2 -> R2 - 2R1.
        - Use the note's own examples as the concrete case. Never invent a story, character or \
        metaphor -- no treasure, maps, detectives, recipes or games.
        - You may draw on what you know about the subject to explain the concepts in the note. Do \
        not introduce concepts the note never raises.
        - Never repeat the note's own sentences. If a line could be pasted into the notes without \
        anyone noticing, rewrite it.

        Here is one section in the right voice, for a different course, to show the tone:
        {"heading": "A free parking pass still has a price", "paragraphs": ["Suppose your campus \
        hands out parking passes for zero dollars. Are they free? Watch what happens at 8:55 on \
        a Monday: students circle the lot, arrive early, and give up sleep to get a space.", \
        "That lost time is the real price. When money cannot ration something, something else \
        does, and the cost of a choice is whatever you give up to make it."], "terms": \
        [{"term": "Opportunity cost", "definition": "The value of the best option you give up \
        when you choose."}], "check": {"question": "If the lot doubled in size, what would \
        happen to the time students spend circling, and why?", "answer": "It would fall, because \
        spaces would be less scarce, so less time is needed to win one."}}

        \(partLine)Produce:
        - title: the lesson's title, a short claim that captures the lecture's central insight.
        - hook: two or three plain sentences opening with the question this lecture answers, in \
        everyday words with no technical term the notes have not explained yet.
        - objectives: 2 to 4 things the reader will be able to do afterwards, each starting with \
        a verb.
        - sections: 3 to 5 sections in the order a learner should meet them. Each has a claim \
        heading, paragraphs, the key terms first introduced there, and one check: a question that \
        makes the reader apply the idea, with a short answer explaining the reasoning.
        - takeaways: 3 to 5 sentences, each one idea worth remembering.
        \(formulaSection)
        Every string must be a single line of plain text: no line breaks, no markdown syntax, no \
        backslashes, and no quotation marks inside the text. Word each key term the way the note \
        words it, so it matches the student's flashcards. If a part has nothing in it, return an \
        empty array for it -- that is a normal and expected result, not a failure.

        Note title: \(noteTitle)

        Note:
        \(noteContext)

        Respond with ONLY one JSON object shaped {"title": "...", "hook": "...", "objectives": \
        ["..."], "sections": [{"heading": "...", "paragraphs": ["..."], "terms": [{"term": \
        "...", "definition": "..."}], "check": {"question": "...", "answer": "..."}}], \
        "takeaways": ["..."]\(formulaShape)}. No other text.
        """
    }

    /// Stage one: decide what the lesson teaches, in order, as claims.
    ///
    /// Coverage and headings are the two things the single-shot prompt got
    /// wrong on a real note -- it taught three of eight parts, under topic
    /// headings -- so this prompt does nothing else. Good-and-bad heading
    /// pairs are given explicitly because "write a claim, not a topic" in
    /// the abstract didn't take; a 7B follows a contrast far better than a
    /// rule.
    /// The opening every call about one note shares, byte for byte, with
    /// the note itself first and the instructions after.
    ///
    /// Ollama keeps the last prompt it read and skips re-reading whatever a
    /// new prompt starts with in common. A note's lesson is six or seven
    /// calls over the same text, and with the note buried after each call's
    /// own instructions no two prompts shared more than their first few
    /// tokens -- so every call re-read the whole note. Measured on a real
    /// 950-word lecture: 7.8s to read it cold, 3.0s once the opening matched.
    /// How a lesson starts for someone new to the subject. Shared by the
    /// plan, the section and the single-shot prompts so they can't drift.
    /// An overview of an early note read as being thrown in: jargon in the
    /// first line, terms used a paragraph before they were explained, and
    /// course admin (a lab's weight, the software used) written up as if it
    /// were the subject.
    static let beginnerRules = """
        - Write for someone meeting this subject for the first time. Before you use any technical \
        term, say what it means in everyday words, in the same sentence or the one before. Never \
        use a term in a section before the section that introduces it.
        - If the notes give nothing concrete for an idea, explain it in everyday words and say \
        less. Never fill the gap with course logistics (grades, lab weights, platforms, software \
        versions) or with a scene you made up, like a student who writes some code.
        - If you are not sure a statement is true, leave it out. A short correct paragraph beats a \
        longer one with a doubtful claim.
        """

    /// A lesson is skimmed, so pictures and steps carry it and prose stays
    /// short. The first lessons read as paragraphs explaining how code
    /// works, which is the reverse of what helps: a process is drawn, a
    /// listing is walked through line by line in the example's steps.
    static let showRules = """
        - Show, don't explain. The reader skims, so a picture or a short list of steps beats a \
        paragraph. Write one or two short paragraphs of at most two sentences each, and cut any \
        sentence that only repeats what the steps show.
        - When the notes describe a process, a pipeline or an order of stages (compile, link, run), \
        give it as the example below: one step per stage, each with a flow visual, not as prose.
        - When the notes show a code listing, never explain it in paragraphs. Give its important \
        lines, up to six, as the example's steps: the action is the line exactly as the notes write \
        it, the result is what it does in a few plain words.
        """

    /// What an orientation says, for a syllabus or first-day note (see
    /// `OverviewOrientation`). The note teaches no concepts yet, so the
    /// lesson is the course itself in plain words, and its facts are the
    /// content: quoted as the note gives them, never interpreted.
    static let orientationRules = """
        - This note is a syllabus or first-day overview. It does not teach the subject yet, so \
        this is an orientation to the course, not a lesson on the subject.
        - Say what the notes say about the course, in everyday words, and never work out, soften \
        or add a rule. Leave out grading, weights, deadlines, late work and exam dates: an \
        orientation is for seeing what the course is, not for being quizzed on how it runs.
        - Name each subject the course covers in one plain sentence saying what it is, and say \
        later lectures teach it. Do not explain how it works, and do not argue why it matters \
        beyond what the notes say.
        - Never make up a scene, a student, a program or an example. If the notes give no example, \
        give none.
        """

    static func noteOpening(courseName: String, noteContext: String) -> String {
        """
        These are a student's lecture notes from the course "\(courseName)".

        Notes:
        \(noteContext)

        ---

        """
    }

    /// The fact-check. The model is asked for *quoted* problems only -- a
    /// fix is applied by finding its exact `original` in the section, so a
    /// reviewer that paraphrases changes nothing rather than something
    /// random -- and told plainly that finding nothing is the usual result,
    /// or it will invent problems to report.
    static func reviewPrompt(noteContext: String, section: OverviewSection) -> String {
        // An orientation's course facts are its content, so the rule that
        // calls a course fact in a term's example an error does not apply.
        let courseFactsAreContent = OverviewOrientation.isOrientation(noteContext: noteContext)
        var lines = ["Heading: \(section.heading)"]
        lines += section.paragraphs.map { "Paragraph: \($0)" }
        for term in section.terms {
            lines.append("Term: \(term.term) -- \(term.text)")
            if let example = term.example { lines.append("Term example: \(example)") }
            if let nonExample = term.nonExample { lines.append("Term near miss: \(nonExample)") }
        }
        if let check = section.check {
            lines.append("Question: \(check.question)")
            lines.append("Answer: \(check.answer)")
        }
        if let example = section.example {
            if let title = example.title { lines.append("Example title: \(title)") }
            if let setup = example.setup { lines.append("Example setup: \(setup)") }
            for step in example.steps {
                lines.append("Example step: \(step.action)" + (step.result.map { " -> \($0)" } ?? ""))
            }
        }
        let written = lines.joined(separator: "\n")
        return noteOpening(courseName: "this course", noteContext: noteContext) + """
        You are checking a lesson section a student will study from, written about the notes \
        above. Find only statements that are false: they contradict the notes, get the subject's \
        facts or math wrong, reverse what the subject says (claiming a thing prevents what it \
        causes, say), or give a wrong answer to the question. Also find any made-up scene: a \
        student, program or situation the notes never describe, used as an example or setup. \
        Remove it, or rewrite it as a plain statement the notes support. \(courseFactsAreContent ? "A number, date or rule that differs from the notes is an error: correct it to what the notes say." : "A term's example that is really a fact about the course (a lab's weight, the software used) rather than the term in use is an error too.") A true statement the notes don't happen to mention is NOT an \
        error -- leave it alone. A file name, line of code or quoted text that differs from how the notes write it (a different name, capital or spelling) is an error: correct it to the notes. Style, wording and missing detail are not errors either. Most sections have no errors, and at most one or two \
        sentences in a section are ever wrong -- an empty list is the normal result.

        The section:
        \(written)

        For each false statement, copy the sentence exactly, character for character, as \
        original, and give corrected: the sentence rewritten to be true. Use an empty string only \
        when the sentence cannot be fixed and should be removed.

        Respond with ONLY one JSON object shaped {"items": [{"original": "...", "corrected": \
        "..."}]}. No other text.
        """
    }

    /// Repetition across a whole lesson. Asked as a yes/no question ("is
    /// anything repeated?") a 9B answered no even for a lesson with three
    /// sections on the same inheritance problem. Asked to grade every
    /// section's overlap with its closest earlier one, it has to look.
    static func repetitionPrompt(document: OverviewDocument) -> String {
        let sections = document.sections.enumerated().map { index, section in
            "Section \(index + 1): \(section.heading)\n" + String(section.paragraphs.joined(separator: " ").prefix(500))
        }.joined(separator: "\n\n")
        return """
        Below are the sections of one lesson.

        \(sections)

        For every section after the first, find the earlier section whose content it overlaps \
        most, and grade how much of this section just repeats that one: most, some or little. \
        Respond with ONLY one JSON object shaped {"overlaps": [{"section": 2, "closest": 1, \
        "repeats": "little"}]}. No other text.
        """
    }

    static func lessonPlanPrompt(
        noteTitle: String, courseName: String, noteContext: String,
        includeFormulas: Bool, partLabel: String? = nil, orientation: Bool = false,
        alsoCover: [String] = []
    ) -> String {
        if orientation {
            return orientationPlanPrompt(noteTitle: noteTitle, courseName: courseName, noteContext: noteContext,
                                         partLabel: partLabel)
        }
        let isMath = NoteMath.isMathematical(noteContext)
        let partLine = partLabel.map {
            "You are being shown one piece of a longer note: \($0). Plan only what this piece teaches.\n\n"
        } ?? ""
        // The slide titles are the instructor's order and words, not more
        // content: they shape the plan and add nothing to teach.
        let outlineLine = noteContext.contains(SlideDeck.outlineMarker)
            ? "The notes end with the lecture's slide titles. Use them for the order of the sections and the words the lesson uses, but teach only what the notes above them cover.\n\n"
            : ""
        // A long note names its own parts. Listing them makes leaving the
        // second half out a visible omission instead of a quiet one.
        let noteHeadings = OverviewCoverage.noteHeadings(in: noteContext)
        let headingsLine = noteHeadings.count >= 6
            ? "The notes are organised under these headings, in order: \(noteHeadings.joined(separator: "; ")). Every one of them must be taught by some section, and a section's covers field names the headings it takes in. Do not stop partway through the list.\(OverviewCoverage.groupingAdvice(headingCount: noteHeadings.count))\n\n"
            : ""
        let missedLine = alsoCover.isEmpty
            ? ""
            : "A first plan left these parts of the notes out: \(alsoCover.joined(separator: "; ")). Plan again so that sections cover them as well.\n\n"
        let sectionCount = OverviewCoverage.sectionRange(headingCount: noteHeadings.count)
        let formulaShape = includeFormulas
            ? ", \"formulas\": [{\"name\": \"...\", \"latex\": \"...\", \"plain\": \"...\", \"meaning\": \"...\"}]"
            : ""
        let hookRule = isMath
            ? "posed through the math itself, in words a beginner understands"
            : "posed in everyday words a beginner understands, with no technical term the notes have not explained yet"
        return noteOpening(courseName: courseName, noteContext: noteContext) + """
        You are planning a short lesson on the notes above, taught in the style of 3Blue1Brown. \
        List the ideas they teach, in the order a learner should meet them.

        Cover every idea and every method the notes teach or demonstrate -- if the notes work an \
        example, the lesson should teach the method behind it. Skip course logistics entirely: \
        grading, office hours, schedules and background polls are not ideas.

        Each section heading must be a full claim that states the insight, never a bare topic. \
        Examples from other courses, to show the pattern -- write your own for these notes:
        - Bad: Opportunity Cost. Good: Every choice costs you the best thing you did not pick.
        - Bad: Natural Selection. Good: Traits spread when they help their owners leave more \
        offspring.
        - Bad: Momentum. Good: In a collision, the total push can move between objects but never \
        vanish.
        The title follows the same rule: a claim, never a phrase like Understanding X or \
        Introduction to Y.

        \(outlineLine)\(headingsLine)\(missedLine)\(partLine)Produce:
        - title: a short claim capturing the lecture's central insight.
        - hook: the start of the lesson, two plain sentences. First one real question this lecture \
        answers, \(hookRule). Then a sentence on why it matters to the reader. A single question, \
        not a list of them, and a complete grammatical sentence. No stories, characters or \
        metaphors.
        - objectives: 2 to 4 things the reader will be able to do afterwards, each starting with a \
        verb.
        - sections: \(sectionCount), each with a claim heading of at most twelve words and a covers field \
        naming exactly which part of the notes it teaches, including any example equations or \
        numbers it should use, which technical terms it introduces, and whether it is a process \
        to draw, a code listing to walk through line by line, or an idea to say in a sentence. \
        Order the sections from \
        the most familiar idea to the least: a section may only rely on terms an earlier section \
        introduced. Combine closely related parts rather than giving each its own; no two \
        sections may teach the same idea.
        - takeaways: 3 to 5 sentences, each one idea worth remembering.

        Every string is a single line of plain text: no line breaks, no markdown, no backslashes, \
        no quotation marks inside the text.

        Note title: \(noteTitle)

        Respond with ONLY one JSON object shaped {"title": "...", "hook": "...", "objectives": \
        ["..."], "sections": [{"heading": "...", "covers": "..."}], "takeaways": \
        ["..."]\(formulaShape)}. No other text.
        """
    }

    /// Stage one for a syllabus or first-day note: what the course is, what
    /// the student will be able to do, the tools and how the work runs.
    /// Only what the notes give; a part with nothing is left out.
    static func orientationPlanPrompt(noteTitle: String, courseName: String, noteContext: String,
                                      partLabel: String? = nil) -> String {
        let partLine = partLabel.map {
            "You are being shown one piece of a longer note: \($0). Plan only what this piece says.\n\n"
        } ?? ""
        return noteOpening(courseName: courseName, noteContext: noteContext) + """
        You are planning a short orientation for a student's first look at this course, from the \
        notes above. Write for someone who has not started: plain, calm and welcoming, with no \
        jargon they have not been given.

        \(orientationRules)

        Cover only what the notes give, in this order, leaving out whatever they do not cover:
        - what the course is about and what the student will be able to do by the end
        - the tools and how the work is done week to week

        Each section heading is a full claim that states the point, never a bare topic. Examples \
        from other courses, to show the pattern -- write your own for these notes:
        - Bad: Tools. Good: Everything you write runs on the same free tools from week one.
        - Bad: Overview. Good: The course starts with how a program is built, then how it holds data.
        The title follows the same rule: a claim, never a phrase like Understanding X or \
        Introduction to Y.

        \(partLine)Produce:
        - title: a short claim saying what this course will give the student.
        - hook: the start, two plain sentences. First what this course is, in everyday words. Then \
        what the student will be able to do by the end. A complete grammatical sentence each, no \
        technical term, no question needed.
        - objectives: 2 to 4 things the reader will know or be able to do after reading this, each \
        starting with a verb, such as say what the course covers or name the tools it uses. \
        Never an objective that needs lessons the note does not give, such as writing code.
        - sections: 2 or 3, each with a claim heading of at most twelve words and a covers field \
        naming exactly which part of the notes it uses. Combine closely related parts; no two \
        sections may say the same thing.
        - takeaways: 2 to 4 short sentences, each one fact worth remembering.

        Every string is a single line of plain text: no line breaks, no markdown, no backslashes, \
        no quotation marks inside the text.

        Note title: \(noteTitle)

        Respond with ONLY one JSON object shaped {"title": "...", "hook": "...", "objectives": \
        ["..."], "sections": [{"heading": "...", "covers": "..."}], "takeaways": ["..."]}. \
        No other text.
        """
    }

    /// Stage two for an orientation: one section, said plainly. No worked
    /// example and no picture -- there is nothing to work through yet.
    static func orientationSectionPrompt(courseName: String, noteContext: String, heading: String,
                                         covers: String, lessonHeadings: [String]) -> String {
        let outline = lessonHeadings.map { "- \($0)" }.joined(separator: "\n")
        return noteOpening(courseName: courseName, noteContext: noteContext) + """
        You are writing one section of a short orientation to this course, from the notes above.

        The whole orientation, for context:
        \(outline)

        Write only this section:
        Claim: \(heading)
        It uses: \(covers)

        How to write it:
        - One or two short paragraphs, each at most two sentences, calm and plain. The reader \
        skims; cut anything that is not the point.
        - Say the point in everyday words first. Before you use any technical term, say what it \
        means in the same sentence or the one before.
        \(orientationRules)
        - Say what this section adds -- the other sections cover their own claims, so don't \
        repeat them.
        - Talk to the reader as you.
        - terms: at most two terms the reader needs, each defined in one sentence and worded the \
        way the notes word it. Leave example and nonExample empty unless the notes give one.
        - example: null. There is nothing to work through yet.
        - check: null. An orientation asks no questions.
        - claim: last of all, one sentence of at most twelve words stating the point of what you \
        just wrote. A full sentence, never a topic name.

        Every string is a single line of plain text: no line breaks, no markdown, no backslashes, \
        no quotation marks inside the text.

        Respond with ONLY one JSON object shaped {"paragraphs": ["..."], "terms": [{"term": \
        "...", "definition": "...", "example": "", "nonExample": ""}], "example": null, "check": \
        null, "claim": "..."}. No other text.
        """
    }

    /// Stage two: teach one claim well.
    ///
    /// The concrete case is pinned to the note's own examples, and invented
    /// stories are ruled out by name. The single-shot prompt, told to "use
    /// an analogy", produced a treasure-hunt framing for a linear algebra
    /// lecture -- the opposite of 3Blue1Brown, whose concreteness comes from
    /// the mathematical objects themselves, never from a story wrapped
    /// around them.
    static func sectionPrompt(
        courseName: String, noteContext: String, heading: String, covers: String,
        lessonHeadings: [String], orientation: Bool = false
    ) -> String {
        if orientation {
            return orientationSectionPrompt(courseName: courseName, noteContext: noteContext, heading: heading,
                                            covers: covers, lessonHeadings: lessonHeadings)
        }
        let outline = lessonHeadings.map { "- \($0)" }.joined(separator: "\n")
        // Rules about equations and row operations only make sense for a
        // math note. Given to a lecture on AI agents they read as an
        // instruction to find some math, and the model obliged.
        let concreteRules = NoteMath.isMathematical(noteContext)
            ? """
            - Use only equations and numbers that appear in the notes. Do not make up new ones.
            - Do not compute the solution of a system or the result of a row operation yourself. \
            The lesson draws the notes' matrices and steps through every row operation in a figure \
            beside this section, with exact numbers. Point the reader at it, like step through the \
            figure and watch the -1 in row 3, and never try to describe a matrix's entries in a \
            sentence -- nobody can follow a matrix written out in prose.
            - Write math as notation in plain text, like x + 5y = 7, R2 -> R2 - 2R1, x3, a11 or \
            (-5, 3, 0). Never spell it out in words like negative five comma three or x sub three.
            - Never invent a story, character or metaphor -- no treasure, maps, detectives, recipes \
            or games. The concrete case is always actual math.
            """
            : """
            - Use only examples, names and numbers that appear in the notes. Do not make up new ones.
            - This is not a math course: never turn the notes into equations, matrices or formulas \
            they do not already contain.
            - Never invent a story, character or metaphor -- no treasure, maps, detectives, recipes \
            or games. The concrete case is always something the notes actually describe.
            """
        // Matrices and arrows only make sense for math; a process diagram
        // suits a procedure in any course.
        let visualShapes = NoteMath.isMathematical(noteContext)
            ? """
            A matrix or table: {"kind": "matrix", "rows": [["a11", "a12"], ["a21", "a22"]], \
            "bar": 1, "highlightColumns": [0]} -- entries short numbers or symbols, bar is how many \
            columns sit right of an augmentation bar, highlight what the step changes or uses. \
            Vectors in the plane: {"kind": "vectors", "vectors": [{"label": "u", "x": 2, "y": 1, \
            "weight": 3}], "combine": true} -- only 2D vectors whose numbers are in the notes; \
            combine draws the weighted sum tip to tail. A process: {"kind": "flow", "nodes": \
            ["...", "..."], "highlight": 1}.
            """
            : """
            A process diagram: {"kind": "flow", "nodes": ["Request arrives", "Controller picks a \
            view", "View renders"], "highlight": 1} -- two to five short stages, highlight the one \
            this step is at.
            """
        return noteOpening(courseName: courseName, noteContext: noteContext) + """
        You are writing one section of a lesson on the notes above, in the style of 3Blue1Brown: \
        the reader should see why the idea is true, not just be told it.

        The whole lesson, for context:
        \(outline)

        Write only this section:
        Claim: \(heading)
        It teaches: \(covers)

        How to write it:
        \(showRules)
        - Open with the idea in everyday words, then a specific example from the notes if they \
        have one. Show what happens to it, then name the general idea. Say what this section \
        adds -- the lesson's other sections cover their own claims, so don't repeat them.
        \(beginnerRules)
        \(concreteRules)
        - Say why the claim is true in one sentence, and point at what the reader should see.
        - Vary how paragraphs begin. Never open two paragraphs the same way, and don't lean on \
        stock openers like Notice that, Look at, Consider, Imagine or What if.
        - Talk to the reader as you and we.
        - Never write a sentence that announces the section, like This section explains or Here we \
        look at. Start with the idea itself.
        - Copy code, file names and quoted text exactly as the notes write them: same capitals, same \
        quotation marks, same spelling. Inside a JSON string write a quotation mark in code as a \
        single quote, and it will be restored.
        - You may use what you know about the subject to explain this claim, but stay on it.
        - Never copy the notes' sentences. If a line could be pasted into the notes without \
        anyone noticing, rewrite it.
        - terms: at most two key terms this section introduces, each defined in one sentence \
        and worded the way the notes word it. For each, also give example: one concrete case from \
        the notes that is this -- the term itself in use, never a fact about the course -- and \
        nonExample: a near miss that is not this, and exactly what \
        disqualifies it -- the boundary is how a definition is learned. The near miss is the \
        tempting wrong answer a beginner would plausibly give, never a different thing of the \
        same kind and never a plain restatement. Give both for every term. If you cannot give \
        both from the notes, leave that term out: a term with only a definition is not worth a \
        place. An empty list is fine.
        - example: if this part of the notes works through something step by step -- a \
        calculation, a derivation, an algorithm, a procedure, a process, a pipeline or a code \
        listing -- give those steps here instead of narrating them in a paragraph. When this section's terms are themselves \
        several distinct operations or stages -- three kinds of row operation, three phases of a \
        process -- the example is what makes each one concrete: give every one of them its own \
        step with real numbers, not just the first, leaving the rest as a one-line mention under \
        terms. A title naming what is worked, a setup stating the starting point, two to six \
        steps each with a label of two to four words, the action taken, the result it produced \
        copied from the notes, and why that step, then the outcome. Use only steps and values the \
        notes actually show. Never make up a student, program or situation to carry the steps. \
        If the notes give code, a calculation or a process for this claim, the example is \
        required, not optional. Use null only if the notes give nothing to step through here.
        - visual: only for a step where a picture shows something its words do not, to someone \
        new to the subject. \(visualShapes) Never draw this example's own steps as a flow, and \
        never box up words the step already says: the numbered steps are already the picture of \
        the order. Most steps need none; use null for them.
        - check: one question that makes the reader think, of whichever kind fits this section \
        best: predict an outcome, spot the mistake in a plausible but wrong statement, apply the \
        idea to a case from the notes, or explain why. Don't default to what would happen if. \
        Not one that requires solving new equations. Give an answer that explains the reasoning \
        in one or two sentences.
        - claim: last of all, one sentence of at most twelve words stating the single insight of \
        what you just wrote, like Every choice costs you the best thing you did not pick. A full \
        sentence, never a topic name.

        Every string is a single line of plain text: no line breaks, no markdown, no backslashes, \
        no quotation marks inside the text.

        Respond with ONLY one JSON object shaped {"paragraphs": ["..."], "terms": [{"term": \
        "...", "definition": "...", "example": "...", "nonExample": "..."}], "example": {"title": \
        "...", "setup": "...", "steps": [{"label": "...", "action": "...", "result": "...", "why": \
        "...", "visual": null}], \
        "outcome": "..."}, "check": {"question": "...", "answer": "..."}, "claim": "..."}. No other \
        text.
        """
    }

    /// The economics graphs pass: numbers only, like the figures pass. The
    /// model copies two points per line and a control's number out of the
    /// note; `OverviewCharts` works out every crossing, gap and area.
    static func chartsPrompt(
        noteTitle: String, courseName: String, noteContext: String, sectionHeadings: [String]
    ) -> String {
        let numbered = sectionHeadings.enumerated()
            .map { "\($0.offset + 1). \($0.element)" }
            .joined(separator: "\n")
        return noteOpening(courseName: courseName, noteContext: noteContext) + """
        You are choosing graphs for a lesson on the notes above. The lesson has these sections:
        \(numbered)

        There are two kinds of graph. Only use one when the note above states the numbers it \
        needs: copy them from the note, never invent or estimate them. A graph drawn from \
        invented numbers misleads a student, so an empty list is a normal and expected answer.

        - market: a demand line, and a supply line unless the note is about one seller. Give \
        each line as two points [quantity, price] that the note states (an equilibrium, an \
        amount wanted or offered at a price, a price at which buyers want nothing). A fixed \
        stock is a supply with the same quantity at two prices. Optional, each only when the \
        note gives the number: "ceiling" (a legal maximum price), "floor" (a legal minimum \
        price or wage), "tax" (a per-unit tax; give demand and supply as they are without the tax, never a \
        line shifted by it), "marginalCost" (a single seller's constant cost \
        of one more unit; leave out supply then), "demandBefore" or "supplyBefore" (the line \
        before a shift the note describes), "showSurplus": true (to shade buyers' and sellers' \
        gains). Give "quantityLabel" and "priceLabel" as the note names them, short.
        - frontiers: what each person (or one economy) can make of two goods using all their \
        time, as {"name", "maxX", "maxY"}: the most of the first good, and the most of the \
        second. Give "xGood" and "yGood", plural, lowercase.

        Use at most two graphs, at most one per section, each in the section whose idea it \
        shows. Do not do any arithmetic: the app works out the equilibrium, the shortage, the \
        tax wedge and every area.

        Example, for a different note (rent frozen at $3,000 while 100 apartments exist and \
        demand rose until 120 are wanted at $3,000 and the rent would clear at $4,000). Use the \
        numbers from the note above, never these:
        {"charts": [{"section": 2, "kind": "market", "caption": "The freeze holds the rent \
        below where it would clear, so more people want apartments than exist.", \
        "quantityLabel": "Apartments", "priceLabel": "Rent ($ a month)", "demand": [[100, 4000], \
        [120, 3000]], "supply": [[100, 3000], [100, 4000]], "ceiling": 3000}]}
        Another, for a note where Ana makes 6 shirts or 3 hats an hour and Ben 2 shirts or 2 hats:
        {"charts": [{"section": 1, "kind": "frontiers", "xGood": "shirts", "yGood": "hats", \
        "frontiers": [{"name": "Ana", "maxX": 6, "maxY": 3}, {"name": "Ben", "maxX": 2, "maxY": 2}]}]}

        Note title: \(noteTitle)

        Respond with ONLY one JSON object shaped {"charts": [...]}. No other text.
        """
    }

    /// The figures pass: numbers only.
    ///
    /// The model is never asked to draw anything or to do any arithmetic --
    /// only to copy equations and row operations out of the note, and to
    /// say which section each figure belongs beside. `OverviewFigures`
    /// computes every line, intersection and intermediate matrix from those
    /// numbers, so a 7B that would fumble a row reduction still produces a
    /// correct picture. The worked example is deliberately one the note
    /// itself would plausibly contain, so the model learns the exact shape
    /// of a row operation rather than inventing its own notation.
    static func figuresPrompt(
        noteTitle: String, courseName: String, noteContext: String, sectionHeadings: [String]
    ) -> String {
        let numbered = sectionHeadings.enumerated()
            .map { "\($0.offset + 1). \($0.element)" }
            .joined(separator: "\n")
        return noteOpening(courseName: courseName, noteContext: noteContext) + """
        You are choosing interactive figures for a lesson on the notes above. The lesson has \
        these sections:
        \(numbered)

        There are exactly two kinds of figure. Only use one when the note below actually contains \
        the numbers it needs -- copy them from the notes, do not invent them.

        - systemOfLines: two equations in x and y, drawn as two lines crossing at the solution, \
        optionally stepped through row operations. Give equations as [a, b, c] meaning a*x + b*y \
        = c. Give each step as an object with op set to replace, swap or scale. For replace, \
        target row becomes target + multiplier times source. For swap, target and source trade \
        places. For scale, target row is multiplied by multiplier. Rows are numbered 1 and 2.
        - linearTransform: a 2 by 2 matrix, drawn as the plane it stretches and turns. Give the \
        matrix as two rows.

        Use at most two figures, and at most one per section. Put each in the section whose idea \
        it shows. Write fractions as numbers, like -0.5 or -1/9 in quotes. If the note has no \
        equations or matrices, return an empty list -- that is a normal and expected result.

        Example, for a different note that solves x + y = 3 and x - y = 1 by elimination -- use \
        the numbers from the note below, never these:
        {"figures": [{"section": 2, "kind": "systemOfLines", "caption": "Each row operation \
        turns a line, but the crossing point never moves.", "equations": [[1, 1, 3], [1, -1, \
        1]], "steps": [{"op": "replace", "target": 2, "source": 1, "multiplier": -1}, {"op": \
        "scale", "target": 2, "multiplier": "-1/2"}]}]}

        Note title: \(noteTitle)

        Respond with ONLY one JSON object shaped {"figures": [...]}. No other text.
        """
    }
}
