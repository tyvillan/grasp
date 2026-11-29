import Foundation

public struct GeneratedCard: Sendable, Equatable {
    public let front: String
    public let back: String

    public init(front: String, back: String) {
        self.front = front
        self.back = back
    }
}

public struct GeneratedTestQuestion: Sendable, Equatable {
    public let prompt: String
    public let correctAnswer: String
    /// One to three sentences on why the answer is right, written in the
    /// same call as the question. Nil from a model that left it out.
    public let explanation: String?

    public init(prompt: String, correctAnswer: String, explanation: String? = nil) {
        self.prompt = prompt
        self.correctAnswer = correctAnswer
        self.explanation = explanation
    }
}

/// One figure a generator proposed, and which section (0-based, in the
/// order the headings were given) it belongs beside.
/// An economics graph proposed for one section, by its index.
public struct GeneratedChart: Sendable, Equatable {
    public let sectionIndex: Int
    public let chart: OverviewChart

    public init(sectionIndex: Int, chart: OverviewChart) {
        self.sectionIndex = sectionIndex
        self.chart = chart
    }
}

public struct GeneratedFigure: Sendable, Equatable {
    public let sectionIndex: Int
    public let figure: OverviewFigure

    public init(sectionIndex: Int, figure: OverviewFigure) {
        self.sectionIndex = sectionIndex
        self.figure = figure
    }
}

/// A whole-note study overview, before it is merged, linked or persisted.
/// Mirrors `GeneratedCard`/`GeneratedTestQuestion`: a plain value the
/// generator produces and the caller decides what to do with.
public struct GeneratedOverview: Sendable, Equatable {
    public let document: OverviewDocument

    public init(document: OverviewDocument) { self.document = document }

    /// The fail-soft result for no model, no note, or a response that
    /// couldn't be read. Deliberately not an optional or a thrown error:
    /// `generateAdditional` already established that "nothing came back"
    /// and "there was nothing to say" are the same answer to a caller.
    public static let empty = GeneratedOverview(document: .empty)

    public var isEmpty: Bool { document.isEmpty }
}

/// The outcome of checking one card's definition against its term and
/// source note -- see `CardGenerator.validateContext`.
public struct ContextValidation: Sendable, Equatable {
    public enum Verdict: Sendable, Equatable {
        /// The term is a real course concept and the definition already
        /// states it accurately. No change.
        case valid
        /// The term is a real course concept, but its extracted
        /// definition doesn't state it -- a brand-new, general definition
        /// written from the model's own subject knowledge, not a
        /// summary/paraphrase of the flawed extracted text.
        case refine(newBack: String)
        /// The *term itself* isn't a real, general course concept at
        /// all -- a label specific to one document (an essay draft's own
        /// section heading, an assignment instruction, a personal
        /// reference, a stray fragment) that the deterministic parser's
        /// own filters didn't catch. Judged independently of how good or
        /// bad its extracted definition happens to be.
        case reject
    }
    public let verdict: Verdict
    public init(_ verdict: Verdict) { self.verdict = verdict }
}

/// A pluggable upgrade path over the deterministic parser: takes its raw
/// candidate pairs and produces cleaner cards, or generates distractors for
/// multiple-choice questions. Every implementation must fail soft --
/// `refine` returning the untouched candidates and `distractors` returning
/// fewer (or zero) options are both valid outcomes a caller can act on,
/// never a thrown error the UI has to handle specially. Nothing a
/// generator produces skips the review queue: it always lands as
/// `status: .draft`, same as parser output.
public protocol CardGenerator: Sendable {
    var isAvailable: Bool { get async }

    func refine(_ candidates: [CandidatePair], noteContext: String) async -> [GeneratedCard]

    func distractors(for correctAnswer: String, deckContext: [String], count: Int) async -> [String]

    /// Proposes up to `maxCount` *additional* cards for concepts a note's
    /// own text implies but the parser's fixed shapes didn't happen to
    /// capture -- a term used in passing but never given its own
    /// definition line, a listed item without an example. `noteContext`
    /// is the only source of truth: every implementation must be grounded
    /// to it and must not introduce a fact the note doesn't support.
    /// `existing` (the cards already made from this same note) is there so
    /// the model doesn't propose a near-duplicate of one already covered.
    /// An empty result is a valid, expected outcome -- most notes don't
    /// have an obvious gap worth filling, and fabricating one to hit
    /// `maxCount` would be worse than proposing nothing. `topic`, when
    /// non-nil and non-empty, steers *which* gap to look for (e.g. "mitosis
    /// phases") without loosening the grounding requirement -- it narrows
    /// the search, it never licenses adding a fact the note doesn't support.
    func generateAdditional(
        existing: [CandidatePair], noteContext: String, maxCount: Int, topic: String?
    ) async -> [GeneratedCard]

    /// `generateAdditional`, saying how the one note went: `.cards([])` is
    /// the model reading the note and finding nothing to add, `.failed` is
    /// no usable answer at all (unreachable, an error, a reply that could
    /// not be read). A requirement in the protocol body, so a generator
    /// that overrides it is called through any `CardGenerator`; the default
    /// below wraps `generateAdditional` and can't tell the two apart.
    func generateAdditionalResult(
        existing: [CandidatePair], noteContext: String, maxCount: Int, topic: String?
    ) async -> AdditionalNoteResult

    /// Proposes up to `maxCount` fresh, written/free-response practice
    /// questions grounded in `noteContext`, for a test-only question that
    /// is never saved as a `Card` and never enters the draft review queue
    /// -- unlike `generateAdditional`, nothing this returns is persisted;
    /// a test asks for a fresh batch every time it starts. `existing` (the
    /// cards already made from this note) steers the model away from
    /// asking something that just restates a card the deck already tests
    /// directly. Same grounding contract as `generateAdditional`: every
    /// fact must come from `noteContext`, an empty result is a normal,
    /// expected outcome, and every implementation must fail soft.
    func generateTestQuestions(
        existing: [CandidatePair], noteContext: String, maxCount: Int
    ) async -> [GeneratedTestQuestion]

    /// Judges a card two ways, kept deliberately separate (see
    /// `ContextValidation.Verdict`): first whether `front` names a real,
    /// general concept for `courseName` at all (independent of how good
    /// `back` is), then -- only for a term that passes that bar -- whether
    /// `back` already states it accurately. Unlike `generateAdditional`,
    /// a `.refine` result is NOT restricted to what `noteContext` happens
    /// to say: it's a brand-new definition from the model's own subject
    /// knowledge, because the whole point is correcting a term whose
    /// extracted text is wrong or off-topic -- restating that same flawed
    /// text more smoothly (what an earlier version of this prompt did)
    /// isn't a fix. `noteContext` is still passed as grounding/reference,
    /// just not as a hard boundary the way it is for `generateAdditional`.
    /// `.valid` is the fail-soft default: no generator available, an
    /// empty `noteContext`, or any error all look the same to a caller --
    /// keep the card exactly as parsed rather than risk rejecting
    /// something real on a shaky signal.
    func validateContext(
        front: String, back: String, noteContext: String, courseName: String
    ) async -> ContextValidation

    /// Teaches one note as a short lesson: a claim-style title, an opening
    /// question, objectives, claim-headed sections with inline key terms and
    /// self-checks, and takeaways. Unlike every card-facing method here this
    /// is *not* grounded to the note's wording -- a lesson that stays inside
    /// the note's own sentences reads as a copy of the student's notes. The
    /// boundary is topical instead: explain the concepts the note raises as
    /// well as possible, without wandering onto concepts it doesn't raise.
    /// An empty result is still a normal, expected outcome.
    ///
    /// `noteContext` is NOT truncated by the implementation, unlike every
    /// other method here. The caller has already cut the note into pieces
    /// that fit `overviewContextWordBudget`, because a whole-note summary
    /// silently cut off at 3,000 characters is a *wrong* answer rather than
    /// a slightly thinner one -- it describes the first third of a lecture
    /// while presenting itself as describing the lecture.
    ///
    /// `includeFormulas` comes from `NoteText.hasMath`: a note with no
    /// math shouldn't be shown a formulas section at all, because a model
    /// shown an empty section fills it. `partLabel`, when non-nil, tells
    /// the model it is seeing one piece of a longer note so it summarises
    /// only that piece.
    ///
    func generateOverview(
        noteTitle: String, courseName: String, noteContext: String,
        includeFormulas: Bool, partLabel: String?
    ) async -> GeneratedOverview

    /// Chooses interactive figures for a lesson that has already been
    /// written, from the fixed set `OverviewFigure.Kind` names, and supplies
    /// only their *numbers* -- the equations the note contains, the row
    /// operations it performs, a matrix it discusses. `sectionHeadings` are
    /// the lesson's headings in order, so each figure can say which section
    /// it belongs beside.
    ///
    /// A separate pass from `generateOverview` so the lesson prompt can stay
    /// about writing well, and so a model that fumbles this narrower,
    /// numbers-only question costs the lesson its pictures and nothing else.
    /// Everything drawn is recomputed from these numbers by
    /// `OverviewFigures`; nothing here is trusted to be arithmetic. `[]` is
    /// the fail-soft empty result, and the honest one for any note with no
    /// equations or matrices in it.
    func generateFigures(
        noteTitle: String, courseName: String, noteContext: String, sectionHeadings: [String]
    ) async -> [GeneratedFigure]

    /// Economics graphs for a lesson's sections (`OverviewChart`): numbers
    /// copied from the note, everything drawn computed from them. `[]` for a
    /// generator that can't, and for any note with nothing to graph.
    func generateCharts(
        noteTitle: String, courseName: String, noteContext: String, sectionHeadings: [String]
    ) async -> [GeneratedChart]

    /// One part of a practice study guide, written from one deck's notes:
    /// skills to master, practice problems with worked steps and answers,
    /// sample test questions, key terms and common traps. `GeneratedGuidePart.
    /// empty` when the model has nothing usable -- the caller skips that
    /// deck rather than saving an empty part.
    ///
    /// Declared here, not only in the extension below: a requirement is
    /// dispatched to each generator's own version, whereas a method that
    /// exists only in an extension always runs the default, whichever
    /// generator the call goes through.
    func generateStudyGuidePart(
        deckName: String, courseName: String, noteContext: String, cardTerms: [String], problemCount: Int
    ) async -> GeneratedGuidePart

    /// Code questions written from one deck's notes (see
    /// `CodeQuestionBuilder`, which runs them before keeping any). Declared
    /// here, like `generateStudyGuidePart`, so each generator's own version
    /// is the one called.
    func generateCodeQuestions(
        deckName: String, courseName: String, noteContext: String, cardTerms: [String],
        language: CodeLanguage, kinds: [CodeQuestionKind], count: Int
    ) async -> [GeneratedCodeQuestion]

    /// Worked problems that aren't code (matrices, calculations, scenario
    /// questions), checked afterwards by `ProblemBuilder`. Requirements,
    /// not extension-only methods, so each generator's own is called.
    func generateProblems(
        deckName: String, courseName: String, noteContext: String, cardTerms: [String],
        subject: ProblemSubject, kinds: [ProblemKind], count: Int
    ) async -> [GeneratedProblem]

    /// A cold answer to a multiple-choice problem (0-based), the second
    /// opinion on its answer key; nil when this generator can't say.
    func solveMultipleChoice(prompt: String, choices: [String]) async -> Int?

    /// Photo import: one question as the page printed it, written out clean
    /// (a requirement, with a default that answers nil, so each generator's
    /// own is called). Nil when this generator can't say.
    func structurePhotoQuestion(text: String, courseName: String) async -> GeneratedProblem?

    /// A plain explanation of one study-guide skill ("loops (for, while)"):
    /// what it is and what the student would be asked to do. nil when this
    /// generator can't say.
    func explainSkill(_ skill: String, subject: String, context: String) async -> String?

    /// Whether a typed answer means what the card says: lenient about
    /// wording, strict about facts. Sees only the question, the expected
    /// answer and the student's answer. nil when this generator can't say.
    func judgeAnswer(question: String, expected: String, given: String) async -> AIAnswerVerdict?

    /// Why a student's answer was wrong, in a few sentences: what the
    /// correct answer is and why, where their answer went off, and a small
    /// code snippet when it helps. nil when this generator can't say.
    func explainWrongAnswer(prompt: String, correctAnswer: String, givenAnswer: String, context: String) async -> String?

    /// Several skills explained in one request, which is much faster than
    /// one request each. Keyed by the skill text; skills it couldn't
    /// explain are left out.
    func explainSkills(_ skills: [String], subject: String, context: String) async -> [String: String]

    /// A study-guide part's raw notes rewritten as titled, explained blocks.
    /// Empty when this generator can't, or the reply was unusable.
    func rewritePart(title: String, subject: String, text: String) async -> [RewrittenBlock]

    /// Roughly how many words of note text this generator can be handed in
    /// one call and still answer well -- what `OverviewChunker` sizes its
    /// chunks against. Words rather than tokens because nothing in this
    /// codebase has a tokenizer, and `NoteText.wordCount` is already stored.
    var overviewContextWordBudget: Int { get }

    /// How many cards one context-check call may carry. 1 asks about one
    /// card per call, which is what a small local model is trusted with;
    /// the cloud model takes several at once, so the note is sent once
    /// per call instead of once per card.
    var contextCheckBatchSize: Int { get }

    /// How many independent calls the caller may have in flight at once.
    /// 1 on a local model and on a free cloud plan, where requests are
    /// paced one at a time anyway.
    var maxConcurrentCalls: Int { get }

    /// The context check for several cards of one note in one call.
    /// Returns a verdict only for the cards the reply answered validly;
    /// a card missing from the result was not judged, and the caller asks
    /// about it on its own. Empty when the reply was unusable.
    func validateContextBatch(
        items: [ContextCheckItem], noteContext: String, courseName: String
    ) async -> [String: ContextValidation]

    /// Whether the second pass over an overview can be one call over the
    /// whole lesson. A cloud model reads all sections and the note at once;
    /// a small local model needs one section at a time to catch errors.
    var reviewsWholeOverview: Bool { get }

    /// Corrections for every section of one lesson, in one call: element
    /// `i` belongs to `sections[i]`. Nil when the reply was unusable, so
    /// the caller reviews section by section instead.
    func reviewOverview(noteContext: String, sections: [OverviewSection]) async -> [[OverviewFix]]?

    /// The second pass over one written section: corrections for
    /// statements the note contradicts or that are simply wrong. A
    /// requirement, not only an extension default: declared in an
    /// extension alone, a call through `any CardGenerator` ran the empty
    /// default and never reached a generator's own version.
    func reviewSection(noteContext: String, section: OverviewSection) async -> [OverviewFix]

    /// The second pass over a whole lesson: sections that repeat an
    /// earlier one. Also a requirement, for the same reason.
    func findRepetition(in document: OverviewDocument) async -> OverviewRepetition
}

/// One card in a batched context check.
public struct ContextCheckItem: Sendable, Equatable {
    public var id: String
    public var front: String
    public var back: String

    public init(id: String, front: String, back: String) {
        self.id = id; self.front = front; self.back = back
    }
}

/// How one note's "additional cards" request ended.
public enum AdditionalNoteResult: Sendable {
    /// The model answered. An empty list means it found nothing worth adding.
    case cards([GeneratedCard])
    /// The model gave no usable answer; `reason` is plain words for the student.
    case failed(String)
}

public extension CardGenerator {
    func generateCharts(
        noteTitle: String, courseName: String, noteContext: String, sectionHeadings: [String]
    ) async -> [GeneratedChart] {
        []
    }

    func generateAdditionalResult(
        existing: [CandidatePair], noteContext: String, maxCount: Int, topic: String?
    ) async -> AdditionalNoteResult {
        .cards(await generateAdditional(existing: existing, noteContext: noteContext, maxCount: maxCount, topic: topic))
    }

    func generateProblems(
        deckName: String, courseName: String, noteContext: String, cardTerms: [String],
        subject: ProblemSubject, kinds: [ProblemKind], count: Int
    ) async -> [GeneratedProblem] { [] }

    func solveMultipleChoice(prompt: String, choices: [String]) async -> Int? { nil }

    func structurePhotoQuestion(text: String, courseName: String) async -> GeneratedProblem? { nil }

    func explainSkill(_ skill: String, subject: String, context: String) async -> String? { nil }

    func explainWrongAnswer(prompt: String, correctAnswer: String, givenAnswer: String, context: String) async -> String? { nil }

    func judgeAnswer(question: String, expected: String, given: String) async -> AIAnswerVerdict? { nil }

    func rewritePart(title: String, subject: String, text: String) async -> [RewrittenBlock] { [] }


    func explainSkills(_ skills: [String], subject: String, context: String) async -> [String: String] {
        var result: [String: String] = [:]
        for skill in skills {
            if let text = await explainSkill(skill, subject: subject, context: context) { result[skill] = text }
        }
        return result
    }

    /// A generator that can't write code questions says so with nothing.
    func generateCodeQuestions(
        deckName: String, courseName: String, noteContext: String, cardTerms: [String],
        language: CodeLanguage, kinds: [CodeQuestionKind], count: Int
    ) async -> [GeneratedCodeQuestion] { [] }

    /// A generator that can't write study guides says so with nothing.
    func generateStudyGuidePart(
        deckName: String, courseName: String, noteContext: String, cardTerms: [String], problemCount: Int
    ) async -> GeneratedGuidePart { .empty }

    /// ~1,200 words is roughly 1,600 tokens of English prose, leaving a
    /// 7-8B model's 8k window comfortable room for the prompt and a full
    /// answer. `FoundationModelsGenerator` overrides this downward.
    var overviewContextWordBudget: Int { 1_200 }

    var contextCheckBatchSize: Int { 1 }

    var maxConcurrentCalls: Int { 1 }

    var reviewsWholeOverview: Bool { false }

    func reviewOverview(noteContext: String, sections: [OverviewSection]) async -> [[OverviewFix]]? { nil }

    func validateContextBatch(
        items: [ContextCheckItem], noteContext: String, courseName: String
    ) async -> [String: ContextValidation] { [:] }

    /// The second pass over a written section: corrections for statements
    /// the note contradicts or that are simply wrong. Empty by default --
    /// a generator that can't check reliably shouldn't pretend to.
    func reviewSection(noteContext: String, section: OverviewSection) async -> [OverviewFix] { [] }

    /// The second pass over a whole lesson: sections and takeaways that
    /// repeat an earlier one.
    func findRepetition(in document: OverviewDocument) async -> OverviewRepetition { .none }
}

/// One correction from the review pass: `original` is text the section
/// contains; `corrected` replaces it, or nil removes it.
public struct OverviewFix: Sendable, Equatable {
    public let original: String
    public let corrected: String?
    public init(original: String, corrected: String?) {
        self.original = original
        self.corrected = corrected
    }
}

/// What the lesson-level review found repeated, as 0-based indices.
public struct OverviewRepetition: Sendable, Equatable {
    /// Each repeated section, and the earlier one that already teaches it.
    public let sections: [(repeated: Int, original: Int)]
    public let takeaways: [Int]
    public init(sections: [(repeated: Int, original: Int)], takeaways: [Int]) {
        self.sections = sections
        self.takeaways = takeaways
    }
    public static let none = OverviewRepetition(sections: [], takeaways: [])
    public static func == (a: Self, b: Self) -> Bool {
        a.takeaways == b.takeaways && a.sections.map(\.repeated) == b.sections.map(\.repeated)
            && a.sections.map(\.original) == b.sections.map(\.original)
    }
}

/// The v1 default: no model, no network, no framework check. Candidates
/// pass through untouched (the deterministic parser already did the real
/// work), and distractors are a plain random sample of the deck's other
/// answers -- the same fallback `LearnEngine`/`TestBuilder` already use on
/// their own, kept here only so every `CardGenerator` responds to the same
/// two calls.
public struct NoGenerator: CardGenerator {
    public init() {}

    public var isAvailable: Bool { get async { false } }

    public func refine(_ candidates: [CandidatePair], noteContext: String) async -> [GeneratedCard] {
        candidates.map { GeneratedCard(front: $0.front, back: $0.back) }
    }

    public func distractors(for correctAnswer: String, deckContext: [String], count: Int) async -> [String] {
        Array(deckContext.filter { $0 != correctAnswer }.shuffled().prefix(count))
    }

    /// No model means no proposal -- an empty array, never a fabricated
    /// one, matching `refine`'s "candidates pass through untouched" spirit.
    public func generateAdditional(
        existing: [CandidatePair], noteContext: String, maxCount: Int, topic: String?
    ) async -> [GeneratedCard] {
        []
    }

    /// No model means no proposal -- same "nothing fabricated" spirit as
    /// `generateAdditional`.
    public func generateTestQuestions(
        existing: [CandidatePair], noteContext: String, maxCount: Int
    ) async -> [GeneratedTestQuestion] {
        []
    }

    /// No model means no opinion -- always `.valid`, i.e. leave the card
    /// exactly as the deterministic parser produced it.
    public func validateContext(
        front: String, back: String, noteContext: String, courseName: String
    ) async -> ContextValidation {
        ContextValidation(.valid)
    }

    /// No model means no overview -- the empty document, never a fabricated
    /// one, matching `generateAdditional`'s "nothing invented" spirit. An
    /// empty document is never persisted, so this writes no row.
    public func generateOverview(
        noteTitle: String, courseName: String, noteContext: String,
        includeFormulas: Bool, partLabel: String?
    ) async -> GeneratedOverview {
        .empty
    }


    public func generateFigures(
        noteTitle: String, courseName: String, noteContext: String, sectionHeadings: [String]
    ) async -> [GeneratedFigure] {
        []
    }
}

/// Picks the best generator available on this machine, in the order the
/// design calls for: a local Ollama server first (highest quality), then
/// Apple's on-device Foundation Models (zero setup but weaker), then no
/// generator at all. Every candidate is checked for real -- a network
/// probe for Ollama, a framework availability check for Foundation
/// Models -- rather than assumed from what's installed.
public enum CardGenerators {
    /// The generator for the student's AI mode (see `AIPreferences`).
    public static func select() async -> any CardGenerator {
        var mode = AIPreferences.mode
        var stubKey: String?
        #if DEBUG
        if CloudStub.isActive { mode = .cloud; stubKey = "stub" }
        #endif
        let local: any CardGenerator = mode == .cloud ? NoGenerator() : await localGenerator()
        let model = AIPreferences.resolvedCloudModel
        return select(mode: mode, cloudKey: mode.usesCloud ? (stubKey ?? AIKeyStore.read()) : nil, cloudModel: model,
                      alternates: AIPreferences.alternateCloudModels(besides: model), local: local)
    }

    /// The decision itself, with the probing done: testable without a
    /// server, a key or a Keychain. Cloud with no key is no generator at
    /// all -- running locally there would hide that the cloud isn't set up.
    public static func select(mode: AIMode, cloudKey: String?, cloudModel: String,
                              alternates: [String] = [], local: any CardGenerator) -> any CardGenerator {
        guard mode.usesCloud else { return local }
        guard let key = cloudKey, !key.isEmpty else { return mode == .cloud ? NoGenerator() : local }
        switch mode {
        case .local:
            return local
        case .cloud:
            return CloudGenerator(apiKey: key, model: cloudModel, alternates: alternates)
        case .automatic:
            if let ollama = local as? OllamaGenerator {
                return CloudGenerator(apiKey: key, model: cloudModel, alternates: alternates, fallingBackTo: ollama)
            }
            if local is NoGenerator { return CloudGenerator(apiKey: key, model: cloudModel, alternates: alternates) }
            return FallbackGenerator(cloud: CloudGenerator(apiKey: key, model: cloudModel, alternates: alternates),
                                     local: local, localName: "Apple's on-device model")
        }
    }

    /// The best model on this device: Ollama, then Apple's, then none.
    public static func localGenerator() async -> any CardGenerator {
        // Ollama runs on a computer -- Mac, Windows or Linux -- and GRASP
        // reaches it at this device's own address. On iPhone there's nothing
        // there -- and in the simulator, which shares the Mac's network, it
        // found the Mac's Ollama and claimed to be using it, which no real
        // phone could.
        #if !os(iOS)
        let probe = OllamaGenerator()
        if await probe.isAvailable {
            // A running server with the wrong model name answers every
            // request with a 404 that `try?` turns into silence -- so the
            // model is chosen from what's actually installed, never assumed.
            let installed = await probe.installedModels()
            let preferred = UserDefaults.standard.string(forKey: OllamaModelChoice.defaultsKey)
            if let model = OllamaModelChoice.resolve(preferred: preferred, installed: installed) {
                return OllamaGenerator(model: model)
            }
        }
        #endif

        if #available(macOS 26.0, iOS 26.0, *) {
            let foundationModels = FoundationModelsGenerator()
            if await foundationModels.isAvailable { return foundationModels }
        }

        return NoGenerator()
    }
}

/// Which installed Ollama model GRASP talks to.
public enum OllamaModelChoice {
    /// Machine-wide rather than per profile: models are installed on this
    /// Mac, not in anyone's account.
    public static let defaultsKey = "GRASP.ollamaModel"

    /// Best first, for when the student hasn't chosen. Ordered by how each
    /// did on the same real lecture note -- following the lesson's style
    /// rules and keeping its math straight -- not by size or reputation.
    /// qwen3.5:9b wrote claim headings, covered every part of the lecture
    /// and stated no false math; qwen2.5:7b titled the same lesson "Every
    /// system of linear equations has a solution", which is the opposite of
    /// what the lecture teaches. gemma4:12b is deliberately absent: on a
    /// 16 GB laptop it made the whole machine lag.
    public static let recommended = ["qwen3.5:9b", "qwen2.5:7b-instruct"]

    /// The student's choice if it's installed; otherwise the best installed
    /// recommended model; otherwise whatever is installed. nil only when
    /// nothing is -- a server with no models can't answer anything.
    public static func resolve(preferred: String?, installed: [String]) -> String? {
        if let preferred, !preferred.isEmpty, installed.contains(preferred) { return preferred }
        if let best = recommended.first(where: installed.contains) { return best }
        return installed.first
    }
}
