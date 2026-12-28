import Foundation
import GRASPCore
import SwiftCrossUI

/// A test, after the Mac's `TestFlowView`: choose how many questions and
/// which kinds, answer them one by one, then see the score and every
/// question with its answer. Cards answered right move further out in the
/// flashcard schedule; a missed card keeps its own. With "AI test questions" on
/// in Settings, the local model adds written questions from the notes.
/// Every answer is saved as it's given, so a test can be left and picked up
/// at the next question, and the missed ones can be asked again.
struct TestSession: View {
    let library: Library
    let deckName: String
    let deckIds: [String]
    let finish: () -> Void

    @State var phase: Phase

    init(library: Library, deckName: String, deckIds: [String], phase: Phase = .setup, finish: @escaping () -> Void) {
        self.library = library
        self.deckName = deckName
        self.deckIds = deckIds
        self.finish = finish
        _phase = State(wrappedValue: phase)
    }

    enum Phase {
        case setup
        case running(attemptId: String, questions: [LearnEngine.RoundQuestion], warning: String?,
                     answered: [GradedQuestion] = [])
        case results(attemptId: String, graded: [GradedQuestion])

        /// An unfinished test, ready to run from its next unanswered question.
        @MainActor
        static func resuming(_ attemptId: String, library: Library) -> Phase? {
            guard let saved = library.resumeTest(attemptId: attemptId) else { return nil }
            let answered = saved.answers.enumerated().map { index, answer in
                GradedQuestion(question: saved.questions[index], ordinal: index,
                               givenAnswer: answer.given, isCorrect: answer.isCorrect)
            }
            return .running(attemptId: attemptId, questions: saved.questions, warning: nil, answered: answered)
        }
    }

    var body: some View {
        switch phase {
        case .setup:
            TestSetup(library: library, deckName: deckName, deckIds: deckIds, cancel: finish, resume: { attemptId in
                if let resumed = Phase.resuming(attemptId, library: library) { phase = resumed }
            }) { attemptId, questions, warning in
                phase = .running(attemptId: attemptId, questions: questions, warning: warning)
            }
        case .running(let attemptId, let questions, let warning, let answered):
            TestRun(library: library, deckName: deckName, attemptId: attemptId, questions: questions,
                    warning: warning, answered: answered, close: finish) { graded in
                library.finishTest(attemptId: attemptId)
                FeedbackService.shared.noteTestFinished()
                phase = .results(attemptId: attemptId, graded: graded)
            }
        case .results(let attemptId, let graded):
            TestResults(library: library, deckName: deckName, attemptId: attemptId, graded: graded, close: finish) { missed in
                guard let retryId = library.startRetryTest(questions: missed, deckIds: deckIds) else { return }
                phase = .running(attemptId: retryId, questions: missed, warning: nil)
            }
        }
    }
}

struct GradedQuestion {
    let question: LearnEngine.RoundQuestion
    let ordinal: Int
    var givenAnswer: String
    var isCorrect: Bool
}

/// "Skip" while AI questions are being written: read from the writing task.
nonisolated final class SkipFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    private var left = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
    /// The setup screen went away: stop writing, and don't start the test.
    var isAbandoned: Bool { lock.withLock { left } }
    func abandon() { lock.withLock { value = true; left = true } }
}

struct SkipBox {
    var flag = SkipFlag()
}

// MARK: - Setup

private struct TestSetup: View {
    let library: Library
    let deckName: String
    let deckIds: [String]
    let cancel: () -> Void
    let resume: (String) -> Void
    let start: (String, [LearnEngine.RoundQuestion], String?) -> Void

    @State var questionCount = 20
    @State var multipleChoice = true
    @State var written = true
    @State var trueFalse = true
    @State var shuffle = true
    @State var excludeKnown = false
    @State var noQuestions = false
    /// "Include questions" for a deck with no cards, on until turned off here.
    @State var questionsWithoutCards = true
    /// While the model writes questions: what it's doing, and how far along.
    @State var writing: String?
    @State var writingFraction = 0.0
    /// A struct around the flag: SwiftCrossUI state must not be a plain class.
    @State var skip = SkipBox()

    private var anyType: Bool { multipleChoice || written || trueFalse }
    /// The deck's approved cards: with none, a test comes from its saved
    /// questions alone.
    private var hasCards: Bool { library.cards(inDecks: deckIds).contains { $0.status == .active } }
    /// What the test will really use, whatever the saved switches say.
    private var useFlashcards: Bool { hasCards && library.settings.testFlashcards }
    private var useQuestions: Bool { hasCards ? library.settings.testQuestions : questionsWithoutCards }
    /// Fresh AI questions go with the flashcard side, as on the Mac.
    private var usesAI: Bool { library.settings.aiTestQuestions && written && useFlashcards }
    private var sourcesProblem: String? {
        Study.testSourcesProblem(includeFlashcards: useFlashcards, includeQuestions: useQuestions)
    }

    private var config: TestBuilder.Config {
        TestBuilder.Config(
            questionCount: questionCount, allowMultipleChoice: multipleChoice, allowWritten: written,
            allowTrueFalse: trueFalse, shuffle: shuffle, excludeMastered: excludeKnown,
            includeFlashcards: useFlashcards
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            StudyHeader(deckName: deckName, mode: "Test", counter: nil, fraction: 0, close: cancel)
            // Scrolls under the header: with an unfinished test's card on it,
            // this is taller than the smallest window.
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("New test").font(Font.system(size: 22, weight: .semibold)).foregroundColor(GRASPColor.textPrimary)
                    if writing == nil, let unfinished = library.unfinishedTest(inDecks: deckIds) {
                        unfinishedBanner(unfinished)
                    }
                    row("Questions") {
                        HStack(spacing: 10) {
                            GRASPButton("\u{2212}") { questionCount = max(5, questionCount - 5) }
                            Text("\(questionCount)").font(GRASPFont.title).foregroundColor(GRASPColor.textPrimary)
                                .frame(width: 40.0)
                            GRASPButton("+") { questionCount = min(100, questionCount + 5) }
                        }
                    }
                    row("Question types") {
                        HStack(spacing: 6) {
                            Pill(title: "Multiple choice", isOn: multipleChoice) { multipleChoice.toggle() }
                            Pill(title: "Written", isOn: written) { written.toggle() }
                            Pill(title: "True / False", isOn: trueFalse) { trueFalse.toggle() }
                        }
                    }
                    row("Sources") { sources }
                    row("Options") {
                        HStack(spacing: 6) {
                            Pill(title: "Shuffle order", isOn: shuffle) { shuffle.toggle() }
                            Pill(title: "Only cards I haven't marked as known", isOn: excludeKnown) { excludeKnown.toggle() }
                        }
                    }
                    if usesAI {
                        Text("AI test questions are on (Settings): about \(Study.aiQuestionBudget(for: questionCount)) of these will be written questions the local model writes from your notes.")
                            .font(GRASPFont.meta)
                            .foregroundColor(GRASPColor.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let sourcesProblem {
                        Text(sourcesProblem).font(GRASPFont.meta).foregroundColor(GRASPColor.rejected)
                    } else if !anyType {
                        Text("Pick at least one question type.").font(GRASPFont.meta).foregroundColor(GRASPColor.rejected)
                    } else if noQuestions {
                        Text(useFlashcards && excludeKnown
                             ? "No cards match. Every card here is marked as known. Turn off \"Only cards I haven't marked as known\" to test on them anyway."
                             : useFlashcards ? "No cards or saved questions match these settings, so there's nothing to test."
                             : "No saved questions match these settings, so there's nothing to test.")
                            .font(GRASPFont.meta)
                            .foregroundColor(GRASPColor.rejected)
                    } else {
                        matchingLine
                    }
                    if let writing {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                Text(writing).font(GRASPFont.body).foregroundColor(GRASPColor.textSecondary)
                                Spacer()
                                GRASPButton("Skip") { skip.flag.set() }
                            }
                            ProgressBar(fraction: writingFraction)
                        }
                        .padding(12)
                        .background(GRASPColor.accentSoft)
                        .cornerRadius(8)
                    }
                    HStack(spacing: 8) {
                        Spacer()
                        GRASPButton("Cancel") { cancel() }.disabled(writing != nil)
                        // The screen's one yellow button, as on the Mac.
                        GRASPButton("Start test", kind: .primary) { begin() }
                            .disabled(!anyType || writing != nil || sourcesProblem != nil)
                    }
                }
                .frame(maxWidth: 560.0)
                .padding(32)
            }
        }
        // The X, another deck or another page, while questions are being
        // written: the test would otherwise be saved with nobody taking it.
        .onDisappear { skip.flag.abandon() }
        #if os(Windows)
        // Return is Start test, the yellow button.
        .onAppear {
            KeyCommands.set(owner: "testSetup") { key in
                guard key == .enter, anyType, writing == nil, sourcesProblem == nil else { return false }
                begin()
                return true
            }
        }
        .onDisappear { KeyCommands.clear(owner: "testSetup") }
        #endif
    }

    /// The Mac's card for a test that was left partway. Its buttons are quiet
    /// ones: Start test keeps the screen's one yellow button.
    private func unfinishedBanner(_ unfinished: Study.UnfinishedTest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Unfinished test")
            HStack(spacing: 8) {
                Text("\(unfinished.answered) of \(unfinished.total) answered, started \(started(unfinished.startedAt))")
                    .font(GRASPFont.body)
                    .foregroundColor(GRASPColor.textPrimary)
                Spacer()
                GRASPButton("Discard", kind: .destructive) { library.discardTest(attemptId: unfinished.attemptId) }
                GRASPButton("Continue test") { resume(unfinished.attemptId) }
            }
        }
        .padding(12)
        .background(GRASPColor.accentSoft)
        .cornerRadius(8)
    }

    private func started(_ date: Date) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: Date())).day ?? 0
        return days <= 0 ? "today" : days == 1 ? "yesterday" : "\(days) days ago"
    }

    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(label)
            content()
        }
    }

    /// How many questions these settings can really ask, when it's fewer
    /// than asked for.
    @ViewBuilder
    private var matchingLine: some View {
        let matching = library.matchingTestQuestionCount(deckIds: deckIds, config: config, includeQuestions: useQuestions)
        if matching < questionCount {
            Text(matching == 0 ? "No questions match these types."
                 : "\(matching) question\(matching == 1 ? " matches" : "s match") these types. The test will have \(matching).")
                .font(GRASPFont.meta)
                .foregroundColor(matching == 0 ? GRASPColor.rejected : GRASPColor.textTertiary)
        }
    }

    /// The Mac's two independent sources: the deck's flashcards, and the
    /// questions saved on its Questions tab.
    private var sources: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Pill(title: "Quiz me on flashcards", isOn: useFlashcards) {
                    if hasCards { library.settings.testFlashcards.toggle() }
                }
                Text(hasCards ? "Questions made from this deck's cards." : "This deck has no cards.")
                    .font(GRASPFont.meta)
                    .foregroundColor(GRASPColor.textTertiary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Pill(title: "Include questions", isOn: useQuestions) {
                    if hasCards { library.settings.testQuestions.toggle() } else { questionsWithoutCards.toggle() }
                }
                Text(savedQuestionsCaption)
                    .font(GRASPFont.meta)
                    .foregroundColor(GRASPColor.textTertiary)
            }
        }
    }

    /// What "Include questions" will do, in a line.
    private var savedQuestionsCaption: String {
        let saved = library.questionCounts(inDecks: deckIds).active
        guard saved > 0 else { return "No saved questions yet. Add some on the deck's Questions tab." }
        let noun = "\(saved) saved question\(saved == 1 ? "" : "s")"
        return useFlashcards
            ? "\(noun) from this deck's Questions tab. About a third of the test."
            : "\(noun) from this deck's Questions tab. The whole test comes from them."
    }

    private func begin() {
        let config = self.config
        noQuestions = false
        // Saved questions come first, as on the Mac: they were checked, or
        // written by hand. With flashcards on they are about a third of the
        // test; with questions alone, all of it. Fresh AI questions only
        // fill the room left in the usual third.
        let saved = useQuestions ? library.savedQuestionsForTest(inDecks: deckIds, config: config) : []
        let budget = Study.aiQuestionBudget(for: questionCount) - saved.count
        guard usesAI, budget > 0 else {
            launch(config, aiQuestions: saved, warning: nil)
            return
        }
        writing = "Writing questions from your notes…"
        writingFraction = 0
        let flag = SkipFlag()
        skip = SkipBox(flag: flag)
        Task {
            let generator = await CardGenerators.select()
            let progress = AIProgress { snapshot in
                Task { @MainActor in
                    writingFraction = snapshot.fraction
                    if let step = snapshot.step { writing = step }
                }
            }
            let (questions, warning) = await AIProgress.$current.withValue(progress) {
                await CardAI.generateTestQuestions(inDecks: deckIds, maxCount: budget, using: generator,
                                                   database: library.database, skipped: { flag.isSet })
            }
            guard !flag.isAbandoned else { return }
            writing = nil
            launch(config, aiQuestions: saved + questions, warning: warning)
        }
    }

    private func launch(_ config: TestBuilder.Config, aiQuestions: [LearnEngine.RoundQuestion], warning: String?) {
        guard let (attemptId, questions) = library.startTest(inDecks: deckIds, config: config, aiQuestions: aiQuestions) else {
            noQuestions = true
            return
        }
        start(attemptId, questions, warning)
    }
}

/// An on/off pill, instead of WinUI's toggle, which draws in Windows'
/// accent colour. On is the raised surface with a hairline and a yellow
/// check (selection checks are one of the places yellow is allowed).
struct Pill: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if isOn {
                Text("✓").font(GRASPFont.rowTitle).foregroundColor(GRASPColor.accent)
            }
            Text(title)
                .font(GRASPFont.rowTitle)
                .foregroundColor(isOn ? GRASPColor.textPrimary : GRASPColor.textSecondary)
        }
        .fixedSize()
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .edged(fill: isOn ? GRASPColor.surfaceRaised : GRASPColor.inset,
               edge: isOn ? GRASPColor.hairlineStrong : GRASPColor.hairline,
               radius: GRASPRadius.inner)
        .onTapGesture(perform: action)
    }
}

// MARK: - Running

private struct TestRun: View {
    let library: Library
    let deckName: String
    let attemptId: String
    let questions: [LearnEngine.RoundQuestion]
    let warning: String?
    let close: () -> Void
    let done: ([GradedQuestion]) -> Void

    @State var index: Int
    @State var answer = AnswerState()
    @State var graded: [GradedQuestion]
    @State var warningDismissed = false
    @State var leaving = false

    /// `answered` holds the answers already given, when this is an
    /// unfinished test picked up again.
    init(library: Library, deckName: String, attemptId: String, questions: [LearnEngine.RoundQuestion],
         warning: String?, answered: [GradedQuestion], close: @escaping () -> Void,
         done: @escaping ([GradedQuestion]) -> Void) {
        self.library = library
        self.deckName = deckName
        self.attemptId = attemptId
        self.questions = questions
        self.warning = warning
        self.close = close
        self.done = done
        _index = State(wrappedValue: answered.count)
        _graded = State(wrappedValue: answered)
    }

    var body: some View {
        VStack(spacing: 0) {
            StudyHeader(deckName: deckName, mode: "Test",
                        counter: (graded.isEmpty ? "" : "\(graded.filter(\.isCorrect).count) correct · ")
                            + "\(min(index + 1, questions.count)) / \(questions.count)",
                        fraction: Double(index) / Double(max(1, questions.count)),
                        close: askToLeave)
            if let warning, !warningDismissed {
                HStack(spacing: 10) {
                    Text(warning)
                        .font(GRASPFont.meta)
                        .foregroundColor(GRASPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    QuietLink(title: "Dismiss") { warningDismissed = true }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(GRASPColor.accentSoft)
            }
            if index < questions.count {
                QuestionView(
                    question: questions[index], answer: $answer, submitsOnChoice: true,
                    nextTitle: index == questions.count - 1 ? "Finish test" : "Next question",
                    onAnswered: { record(questions[index]) },
                    onOverride: { override(questions[index]) },
                    next: advance
                )
            }
        }
        .sheet(isPresented: $leaving) {
            GRASPSheet(eyebrow: "Test", title: "Leave this test?",
                       message: "Saved tests can be continued from the deck, on this device or another.",
                       width: 460, confirm: { leave(discarding: false) }) {
                EmptyView()
            } footer: {
                GRASPButton("Discard test", kind: .destructive) { leave(discarding: true) }
                Spacer()
                GRASPButton("Keep going") { leaving = false }
                GRASPButton("Save and exit", kind: .primary) { leave(discarding: false) }
            }
        }
    }

    /// The X. With the last question answered there is nothing to come back
    /// to, so the test is scored instead of being left without a result.
    private func askToLeave() {
        if graded.count >= questions.count { done(graded) } else { leaving = true }
    }

    /// The sheet closes first, then the screen under it.
    private func leave(discarding: Bool) {
        leaving = false
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            if discarding { library.discardTest(attemptId: attemptId) }
            close()
        }
    }

    private func record(_ question: LearnEngine.RoundQuestion) {
        let given = question.type == .written ? answer.written : (answer.selected ?? "")
        library.submitTestAnswer(attemptId: attemptId, ordinal: index, given: given, isCorrect: answer.wasCorrect)
        graded.append(GradedQuestion(question: question, ordinal: index, givenAnswer: given, isCorrect: answer.wasCorrect))
    }

    private func override(_ question: LearnEngine.RoundQuestion) {
        if let last = graded.indices.last { graded[last].isCorrect = true }
        library.overrideTestAnswer(attemptId: attemptId, ordinal: index, cardId: question.cardId)
    }

    private func advance() {
        index += 1
        answer = AnswerState()
        if index >= questions.count { done(graded) }
    }
}

// MARK: - Results

private struct TestResults: View {
    let library: Library
    let deckName: String
    let attemptId: String
    @State var graded: [GradedQuestion]
    let close: () -> Void
    /// Starts a new test over the misses.
    let retry: ([LearnEngine.RoundQuestion]) -> Void

    init(library: Library, deckName: String, attemptId: String, graded: [GradedQuestion], close: @escaping () -> Void,
         retry: @escaping ([LearnEngine.RoundQuestion]) -> Void) {
        self.library = library
        self.deckName = deckName
        self.attemptId = attemptId
        self.close = close
        self.retry = retry
        _graded = State(wrappedValue: graded)
    }

    var body: some View {
        let correct = graded.filter(\.isCorrect).count
        let missed = graded.filter { !$0.isCorrect }.map(\.question)
        VStack(spacing: 0) {
            StudyHeader(deckName: deckName, mode: "Test results", counter: nil, fraction: 1, close: close)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // The Mac's score: cream unless every answer was right,
                    // the bar in the brand yellow until then.
                    HStack(spacing: 4) {
                        Text("\(correct)").font(Font.system(size: 44, weight: .semibold))
                            .foregroundColor(correct == graded.count ? GRASPColor.success : GRASPColor.textPrimary)
                        Text("/ \(graded.count)").font(Font.system(size: 20, weight: .medium)).foregroundColor(GRASPColor.textTertiary)
                    }
                    ProgressBar(fraction: graded.isEmpty ? 0 : Double(correct) / Double(graded.count),
                                tint: correct == graded.count ? GRASPColor.success : GRASPColor.brand)
                        .frame(width: 260.0)
                    // The Mac's words. A miss never touches a card's schedule.
                    Text((graded.contains { $0.question.cardId != nil }
                          ? "Cards you got right just earned a longer flashcard interval. " : "")
                         + "A miss here doesn't change anything. It just tells you where to focus.")
                        .font(GRASPFont.meta)
                        .foregroundColor(GRASPColor.textTertiary)
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(graded.enumerated()), id: \.offset) { position, item in
                            ResultRow(item: item) { override(position) }
                        }
                    }
                    .background(GRASPColor.surface)
                    .cornerRadius(10)
                    HStack {
                        Spacer()
                        if !missed.isEmpty {
                            GRASPButton("Retry \(missed.count) missed") { retry(missed) }
                        }
                        GRASPButton("Done", kind: .primary) { close() }
                    }
                }
                .frame(maxWidth: 640.0)
                .padding(28)
            }
        }
    }

    private func override(_ position: Int) {
        graded[position].isCorrect = true
        let item = graded[position]
        library.overrideTestAnswer(attemptId: attemptId, ordinal: item.ordinal, cardId: item.question.cardId)
    }
}

private struct ResultRow: View {
    let item: GradedQuestion
    let override: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                Text(item.isCorrect ? "✓" : "✕")
                    .font(GRASPFont.rowTitle.weight(.bold))
                    .foregroundColor(item.isCorrect ? GRASPColor.success : GRASPColor.rejected)
                VStack(alignment: .leading, spacing: 4) {
                    Text(MathNotation.prettify(item.question.prompt))
                        .font(GRASPFont.rowTitle)
                        .foregroundColor(GRASPColor.textPrimary)
                    if let code = item.question.code {
                        CodeBlockView(code: code.code)
                    }
                    if item.question.type == .trueFalse, let statement = item.question.statement {
                        Text("Statement shown: \(MathNotation.prettify(statement))")
                            .font(GRASPFont.meta)
                            .foregroundColor(GRASPColor.textTertiary)
                    }
                    if !item.isCorrect {
                        Text("You answered: \(item.question.code?.givenText(item.givenAnswer) ?? item.givenAnswer)")
                            .font(GRASPFont.meta)
                            .foregroundColor(GRASPColor.textTertiary)
                        // A missed row always says which answer was right.
                        Text("CORRECT ANSWER")
                            .font(GRASPFont.eyebrow)
                            .foregroundColor(GRASPColor.textTertiary)
                            .padding(.top, 2)
                    }
                    Text(MathNotation.prettify(item.question.code?.answerText ?? item.question.correctAnswer))
                        .font(GRASPFont.body)
                        .foregroundColor(item.isCorrect ? GRASPColor.textSecondary : GRASPColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !item.isCorrect && item.question.allowsMarkCorrect {
                        Text("I actually got this right")
                            .font(Font.system(size: 12, weight: .medium))
                            .foregroundColor(GRASPColor.accent)
                            .onTapGesture(perform: override)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Rectangle().fill(GRASPColor.hairline).frame(height: 1.0)
        }
    }
}
