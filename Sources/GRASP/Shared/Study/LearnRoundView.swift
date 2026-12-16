import SwiftUI
import GRASPCore

/// One Quizlet-style Learn round: multiple choice / true-false / written
/// questions, escalating with each card's own ladder level. A miss doesn't
/// drop the card mid-round -- it's set aside and, once every card has been
/// asked once, retested in a short review pass at the end (missing a card
/// early in the round no longer costs it extra reps before the round is
/// even done). Answering is select-then-submit, not tap-to-grade: choosing
/// an option only highlights it (tap again to deselect, or pick a
/// different one) until Submit locks it in and reveals correctness. A
/// round-progress bar and a deck-wide mastery bar both track live, and
/// each round ends at a checkpoint -- a summary with the choice to keep
/// going or stop, rather than silently starting another round or ending
/// the session outright.
struct LearnRoundView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let deckIds: [String]
    let deckName: String
    /// When set, rounds are built from just these cards: "Learn the N you
    /// missed" from the end of a Study session.
    var focusCardIds: Set<String> = []

    @State private var queue: [LearnEngine.RoundQuestion] = []
    /// Missed during the main pass; asked again, once each, once `queue`
    /// runs out.
    @State private var missedQueue: [LearnEngine.RoundQuestion] = []
    @State private var isReviewingMisses = false
    @State private var roundTotal = 0
    @State private var mainAnswered = 0
    /// Fixed the moment the review pass starts, so its own "N of M" doesn't
    /// shrink as `missedQueue` is worked through.
    @State private var reviewTotal = 0
    @State private var reviewAnswered = 0
    @State private var roundCorrect = 0
    @State private var roundIncorrect = 0
    @State private var deckMastery: (mastered: Int, total: Int) = (0, 0)
    /// The deck's cards by stage, for the coloured progress bar.
    @State private var deckDistribution = DeckUnderstanding.Distribution()
    @State private var selectedChoice: String?
    /// Which multiple-choice option is picked, by position, so two options
    /// with the same text are never both shown as picked.
    @State private var selectedPosition: Int?
    @State private var writtenAnswer = ""
    @State private var verdict: AnswerGrading.Verdict?
    /// A typed answer's verdict by meaning, and whether the AI judge is
    /// still looking at it.
    @State private var judged: JudgedAnswer?
    @State private var isChecking = false
    @State private var isAnswered = false
    @State private var isAtCheckpoint = false
    @State private var isEmpty = false
    /// Right answers in a row, up to the question on screen. Saved and
    /// synced, so it carries over between visits and devices and only ends on a miss.
    @State private var streak = LearnStreak()
    /// Fixed when the round starts: every card was already marked
    /// understood, so Learn is reinforcing at random rather than teaching.
    @State private var isPracticeRound = false
    @FocusState private var writtenFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            if isEmpty {
                ContentUnavailableView(
                    "Nothing to learn", systemImage: "checkmark.circle",
                    description: Text("Every card in \(deckName) is already understood, or the deck has no active cards yet.")
                )
                .frame(maxHeight: .infinity)
            } else if isAtCheckpoint {
                checkpointView
            } else if !currentQueue.isEmpty {
                questionView(currentQueue[0])
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(GRASPColor.canvas)
        .adaptiveStudySheet()
        .dimsWindowBehind()
        .focusable()
        .focusEffectDisabled()
        .onKeyPress { handleChoiceKey($0) }
        .task {
            streak = store.learnStreak()
            startRound()
        }
    }

    /// One progress bar: how much of the deck is understood (the long
    /// arc). Where this round is -- "Question 2 of 7" -- is the text beside
    /// the title; a second, segmented bar for it read as the same thing
    /// drawn twice.
    ///
    /// The main pass and the review pass each have their own fixed total
    /// and their own answered count, so a card missed during the main pass
    /// doesn't grow the total mid-pass -- it's added to `missedQueue`
    /// instead and shows up once the review pass starts.
    private var header: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark").accessibilityLabel("Leave this round")
                        .font(.graspUI(size: 11, weight: .semibold))
                        .foregroundStyle(GRASPColor.textSecondary)
                        .frame(width: 22, height: 22)
                        .background(GRASPColor.surface, in: Circle())
                }
                .buttonStyle(.plain)
                .help("Leave this round")

                VStack(alignment: .leading, spacing: 1) {
                    Text(deckName)
                        .graspType(.title)
                        .foregroundStyle(GRASPColor.textPrimary)
                        .lineLimit(1)
                    Text(isPracticeRound ? "Practice round" : "Learn")
                        .graspType(.meta)
                        .textCase(.uppercase)
                        .tracking(0.7)
                        // One line at large text sizes: shrink a little rather than break a word.
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(GRASPColor.textTertiary)
                }

                Spacer(minLength: 12)

                if streak.isOn && !isEmpty {
                    StreakChip(streak: streak)
                        .transition(.opacity)
                }
                if !isEmpty && !isAtCheckpoint {
                    // Where you are, in full when it fits, else just the count,
                    // so it never breaks mid-word or squeezes out the deck's name.
                    let current = isReviewingMisses ? min(reviewAnswered + 1, reviewTotal) : min(mainAnswered + 1, roundTotal)
                    let total = isReviewingMisses ? reviewTotal : roundTotal
                    ViewThatFits(in: .horizontal) {
                        Text(isReviewingMisses ? "Reviewing missed \(current) of \(total)" : "Question \(current) of \(total)")
                            .lineLimit(1)
                        Text("\(current) of \(total)")
                            .lineLimit(1)
                    }
                    .graspType(.meta)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(GRASPColor.textSecondary)
                    .monospacedDigit()
                }
            }

            if !isEmpty {
                VStack(spacing: 8) {
                    if isReviewingMisses {
                        Text("Reviewing what you missed")
                            .graspType(.meta)
                            .foregroundStyle(GRASPColor.accent)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if isPracticeRound {
                        Text("Everything is marked understood. These questions keep it that way.")
                            .graspType(.meta)
                            .foregroundStyle(GRASPColor.textTertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack(spacing: 8) {
                        UnderstandingBar(distribution: deckDistribution, height: 5)
                        Text("\(deckMastery.mastered)/\(deckMastery.total) understood")
                            .graspType(.meta)
                            .foregroundStyle(GRASPColor.textTertiary)
                            .monospacedDigit()
                            .fixedSize()
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .background(alignment: .bottom) {
            Rectangle().fill(GRASPColor.hairline).frame(height: 1)
        }
    }

    private var checkpointView: some View {
        VStack(spacing: 0) {
            SectionLabel("Checkpoint")
            Text(checkpointHeadline)
                .font(.graspUI(size: 22, weight: .semibold))
                .tracking(-0.4)
                .foregroundStyle(GRASPColor.textPrimary)
                .padding(.top, 8)

            HStack(spacing: 0) {
                tally(roundCorrect, "correct", GRASPColor.success)
                Rectangle()
                    .fill(GRASPColor.hairline)
                    .frame(width: 1, height: 32)
                    .padding(.horizontal, 26)
                tally(roundIncorrect, "to revisit", GRASPColor.rejected)
            }
            .padding(.top, 26)

            VStack(spacing: 7) {
                UnderstandingBar(distribution: deckDistribution, height: 8)
                Text("\(deckMastery.mastered) of \(deckMastery.total) cards in this deck understood")
                    .graspType(.meta)
                    .foregroundStyle(GRASPColor.textTertiary)
            }
            .frame(maxWidth: 320)
            .padding(.top, 30)

            HStack(spacing: 8) {
                Button("Done for now") { dismiss() }
                    .buttonStyle(GRASPQuietButton())
                Button("Keep going") { startRound() }
                    .buttonStyle(GRASPProminentButton())
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 30)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Names what just happened rather than repeating the word already
    /// used as the section label above it.
    private var checkpointHeadline: String {
        if roundIncorrect == 0 { return "Clean round" }
        if roundCorrect == 0 { return "Rough round. Worth another pass" }
        return "Round complete"
    }

    private func tally(_ value: Int, _ label: String, _ tint: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(value)").graspType(.numeral).foregroundStyle(tint)
            Text(label).graspType(.meta).foregroundStyle(GRASPColor.textTertiary)
        }
    }

    private func startRound() {
        queue = (try? store.learnRound(deckIds: deckIds, focusCardIds: focusCardIds)) ?? []
        missedQueue = []
        isReviewingMisses = false
        roundTotal = queue.count
        mainAnswered = 0
        reviewTotal = 0
        reviewAnswered = 0
        roundCorrect = 0
        roundIncorrect = 0
        isAtCheckpoint = false
        isEmpty = queue.isEmpty
        resetAnswerState()
        refreshMastery()
        isPracticeRound = !queue.isEmpty && deckMastery.total > 0 && deckMastery.mastered == deckMastery.total
    }

    /// Whichever pass is live: the main run-through, or the review of what
    /// it missed.
    private var currentQueue: [LearnEngine.RoundQuestion] { isReviewingMisses ? missedQueue : queue }

    private func refreshMastery() {
        deckMastery = (try? store.deckMastery(deckIds: deckIds)) ?? (0, 0)
        deckDistribution = DeckUnderstanding.distribution(of: (try? store.understanding(forDecks: deckIds)) ?? [])
    }

    /// One centred column that starts at the top: the question, the answer
    /// controls directly under it, and Submit / Next just below those. It
    /// scrolls as a whole, so a long question or a short window or the
    /// keyboard never pushes the button away or off screen.
    @ViewBuilder
    private func questionView(_ question: LearnEngine.RoundQuestion) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                if question.isComeback {
                    // A card you understood, brought back to check it holds.
                    Text(question.comebackWasUnderstood ? "Checking a card you understood"
                                                        : "Coming back to a card you answered before")
                        .font(.graspUI(size: 12))
                        .foregroundStyle(GRASPColor.textTertiary)
                        .padding(.bottom, 10)
                }
                Text(question.prompt)
                    .graspType(.studyPrompt)
                    .foregroundStyle(GRASPColor.textPrimary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity)

                VStack(spacing: 14) {
                    switch question.type {
                    case .multipleChoice:
                        multipleChoiceBody(question)
                    case .trueFalse:
                        trueFalseBody(question)
                    case .written:
                        writtenBody(question)
                    }

                    if let judged {
                        judgedBanner(judged)
                    } else if let verdict {
                        verdictBanner(verdict)
                    }
                    if isAnswered, let before = feedbackState {
                        // Shown only after the answer, so it can't bias it:
                        // where the card stands after this answer, by the
                        // ladder's own rules; before and after only when
                        // the level changed.
                        PipChange(before: before, after: before.afterAnswer(correct: lastAnswerCorrect))
                            .id("\(question.id)-\(lastAnswerCorrect)")
                    }
                    if isAnswered {
                        let now = streak.after(correct: lastAnswerCorrect)
                        if now.isOn {
                            StreakBanner(streak: now).id("streak-\(now.count)")
                        } else if let ended = streak.endedCaption(afterMiss: !lastAnswerCorrect) {
                            Text(ended)
                                .font(.graspUI(size: 12))
                                .foregroundStyle(GRASPColor.textTertiary)
                        }
                    }
                    if isAnswered, let judged, judged.outcome == .notQuite, question.type == .written,
                       let cardId = question.cardId {
                        // The judge can be wrong about a loaded answer. Say
                        // so once and the card remembers this wording.
                        Button("I actually got this right") {
                            store.rememberAcceptedAnswer(writtenAnswer, forCard: cardId)
                            lastAnswerCorrect = true
                            self.judged = JudgedAnswer(outcome: .correct, source: .remembered)
                        }
                        .buttonStyle(GRASPQuietButton())
                    }
                    if isAnswered, !lastAnswerCorrect {
                        // On request only: one AI call about this answer.
                        ExplainThisBlock(question: question, given: selectedChoice ?? writtenAnswer)
                            .frame(maxWidth: 420, alignment: .leading)
                    }

                    actionButton(question)
                        .padding(.top, 6)
                }
                .padding(.top, 28)
            }
            .frame(maxWidth: 560)
            .padding(.horizontal, 32)
            .padding(.top, 44)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .onChange(of: isAnswered) { _, answered in
            feedbackState = answered ? question.cardId.map { store.understandingState(forCard: $0) } : nil
        }
    }

    @State private var lastAnswerCorrect = false
    /// The answered card's meter state, read when the answer is submitted.
    @State private var feedbackState: UnderstandingState?

    @ViewBuilder
    private func actionButton(_ question: LearnEngine.RoundQuestion) -> some View {
        if isAnswered {
            Button(currentQueue.count == 1 && (isReviewingMisses || missedQueue.isEmpty)
                   ? "Finish round" : "Next question") {
                advance(question, wasCorrect: lastAnswerCorrect)
            }
            .buttonStyle(GRASPProminentButton())
            .keyboardShortcut(.defaultAction)
        } else {
            Button("Submit") { trySubmit(question) }
                .buttonStyle(GRASPProminentButton())
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit(question))
        }
    }

    private func canSubmit(_ question: LearnEngine.RoundQuestion) -> Bool {
        switch question.type {
        case .multipleChoice, .trueFalse:
            return selectedChoice != nil
        case .written:
            return !isChecking && !writtenAnswer.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    private func trySubmit(_ question: LearnEngine.RoundQuestion) {
        guard canSubmit(question) else { return }
        switch question.type {
        case .multipleChoice:
            guard let selectedPosition else { return }
            submit(ChoiceSpeech.isCorrect(position: selectedPosition, in: ChoiceSpeech.distinct(question.choices), correct: question.correctAnswer),
                   question: question)
        case .trueFalse:
            guard let selectedChoice else { return }
            submit(selectedChoice == question.correctAnswer, question: question)
        case .written:
            guard !isChecking else { return }
            isChecking = true
            let given = writtenAnswer
            Task {
                let result = await store.judgeTypedAnswer(question: question, given: given)
                isChecking = false
                judged = result
                verdict = result.outcome.countsAsCorrect ? .correct : .incorrect
                submit(result.outcome.countsAsCorrect, question: question)
            }
        }
    }

    /// Each choice is lettered. The letter sits in a fixed slot so every
    /// answer's text starts on the same x, and once graded the slot swaps
    /// to a check or cross -- the row's state reads from its shape, not
    /// from a tint alone.
    private func multipleChoiceBody(_ question: LearnEngine.RoundQuestion) -> some View {
        VStack(spacing: 7) {
            let correct = ChoiceSpeech.correctPosition(in: ChoiceSpeech.distinct(question.choices), correct: question.correctAnswer)
            ForEach(Array(ChoiceSpeech.distinct(question.choices).enumerated()), id: \.offset) { index, choice in
                Button {
                    toggleSelection(choice, at: index)
                } label: {
                    HStack(alignment: .top, spacing: 11) {
                        choiceMarker(index: index, correct: correct)
                        Text(choice)
                            .graspType(.body)
                            .foregroundStyle(GRASPColor.textPrimary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(choiceBackground(index, correct: correct))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(
                                choiceBorder(index, correct: correct),
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
                .disabled(isAnswered)
                .choiceSpeech(position: index, text: choice, selected: selectedPosition,
                              correct: correct, answered: isAnswered)
            }
        }
        .frame(maxWidth: 560)
    }

    @ViewBuilder
    private func choiceMarker(index: Int, correct: Int?) -> some View {
        let letter = ChoiceSpeech.letter(index)
        Group {
            if isAnswered && index == correct {
                Image(systemName: "checkmark").foregroundStyle(GRASPColor.success)
            } else if isAnswered && index == selectedPosition {
                Image(systemName: "xmark").foregroundStyle(GRASPColor.rejected)
            } else {
                Text(letter)
                    .foregroundStyle(
                        isPendingSelection(index) ? GRASPColor.accent : GRASPColor.textTertiary
                    )
            }
        }
        .font(.graspUI(size: 11, weight: .semibold))
        // The box grows with the letter (it was clipped at accessibility
        // sizes), capped so it stays a marker beside the text.
        .dynamicTypeSize(...DynamicTypeSize.graspCap)
        .padding(.horizontal, 2)
        .frame(minWidth: 17, minHeight: 17)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isPendingSelection(index) ? GRASPColor.accentSoft : GRASPColor.inset)
        )
        .padding(.top, 1)
    }

    /// Tapping the already-selected choice deselects it -- picking an
    /// answer isn't a one-way commitment until Submit.
    /// A to E or 1 to 5 selects that choice of a multiple-choice question (Return
    /// then checks it). Typing into a written answer is left alone.
    private func handleChoiceKey(_ press: KeyPress) -> KeyPress.Result {
        guard !isAnswered, !isAtCheckpoint, !writtenFieldFocused, press.modifiers.isEmpty,
              let question = currentQueue.first, question.type == .multipleChoice else { return .ignored }
        let choices = ChoiceSpeech.distinct(question.choices)
        let key = press.characters.lowercased()
        let position: Int?
        if let n = Int(key), (1...9).contains(n) { position = n - 1 }
        else if key.count == 1, let ascii = key.unicodeScalars.first?.value, (97...105).contains(ascii) { position = Int(ascii) - 97 }
        else { position = nil }
        guard let position, position < choices.count else { return .ignored }
        selectedChoice = choices[position]
        selectedPosition = position
        return .handled
    }

    /// `position` is set for a multiple-choice option, nil for True or False.
    private func toggleSelection(_ choice: String, at position: Int? = nil) {
        guard !isAnswered else { return }
        if let position {
            let deselect = selectedPosition == position
            selectedPosition = deselect ? nil : position
            selectedChoice = deselect ? nil : choice
        } else {
            selectedChoice = (selectedChoice == choice) ? nil : choice
        }
    }

    private func isPendingSelection(_ position: Int) -> Bool {
        !isAnswered && selectedPosition == position
    }

    /// Correctness uses the palette's own success teal and coral rather
    /// than raw system green/red (never yellow or a course color), so a graded question still looks
    /// like it belongs to this app.
    private func choiceBackground(_ position: Int, correct: Int?) -> Color {
        if isAnswered {
            if position == correct { return GRASPColor.successSoft }
            if position == selectedPosition { return GRASPColor.rejectedSoft }
            return GRASPColor.surface
        }
        return position == selectedPosition ? GRASPColor.accentSoft : GRASPColor.surface
    }

    private func choiceBorder(_ position: Int, correct: Int?) -> Color {
        if isAnswered {
            if position == correct { return GRASPColor.success.opacity(0.55) }
            if position == selectedPosition { return GRASPColor.rejected.opacity(0.55) }
            return GRASPColor.hairline
        }
        return isPendingSelection(position) ? GRASPColor.accent : GRASPColor.hairline
    }

    private func trueFalseBody(_ question: LearnEngine.RoundQuestion) -> some View {
        VStack(spacing: 18) {
            Text(question.statement ?? "")
                .graspType(.studyAnswer)
                .foregroundStyle(GRASPColor.textSecondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .frame(maxWidth: 520)
            HStack(spacing: 10) {
                trueFalseButton("True")
                trueFalseButton("False")
            }
            .frame(maxWidth: 340)
        }
    }

    private func trueFalseButton(_ label: String) -> some View {
        Button(label) { toggleSelection(label) }
            .buttonStyle(
                GRASPVerdictButton(
                    tint: (!isAnswered && selectedChoice == label) ? GRASPColor.accent : GRASPColor.textSecondary
                )
            )
            .disabled(isAnswered)
    }

    private func writtenBody(_ question: LearnEngine.RoundQuestion) -> some View {
        VStack(spacing: 10) {
            TextField("Type the answer", text: $writtenAnswer)
                .textFieldStyle(.plain)
                .font(.graspUI(size: 15))
                .padding(.horizontal, 13)
                .frame(height: 38)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(GRASPColor.inset)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            writtenFieldFocused ? GRASPColor.accent : GRASPColor.hairlineStrong,
                            lineWidth: 1
                        )
                )
                .focused($writtenFieldFocused)
                .disabled(isAnswered || isChecking)
                .onSubmit { trySubmit(question) }
                .frame(maxWidth: 420)
            if isChecking {
                CheckingAnswerLabel()
                    .frame(maxWidth: 420, alignment: .leading)
            }
            if isAnswered, let judged, judged.outcome != .correct {
                TypedAnswerFeedback(judged: judged, given: writtenAnswer, expected: question.correctAnswer)
                    .frame(maxWidth: 420, alignment: .leading)
            }
        }
        .task { writtenFieldFocused = true }
    }

    @ViewBuilder
    private func verdictBanner(_ verdict: AnswerGrading.Verdict) -> some View {
        switch verdict {
        case .correct:
            verdictLabel("Correct", "checkmark.circle.fill", GRASPColor.success)
        case .close:
            verdictLabel("Close. Check your spelling", "checkmark.circle", GRASPColor.accent)
        case .incorrect:
            verdictLabel("Not quite", "xmark.circle.fill", GRASPColor.rejected)
        }
    }

    @ViewBuilder
    private func judgedBanner(_ judged: JudgedAnswer) -> some View {
        switch judged.outcome {
        case .correct:
            verdictLabel(judged.source == .remembered ? "Marked correct" : "Correct",
                         "checkmark.circle.fill", GRASPColor.success)
        case .closeEnough:
            verdictLabel("Close enough", "checkmark.circle", GRASPColor.success)
        case .notQuite:
            verdictLabel("Not quite", "xmark.circle.fill", GRASPColor.rejected)
        }
    }

    private func verdictLabel(_ text: String, _ symbol: String, _ tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.graspUI(size: 12))
            Text(text).graspType(.body)
        }
        .foregroundStyle(tint)
    }

    private func submit(_ correct: Bool, question: LearnEngine.RoundQuestion) {
        lastAnswerCorrect = correct
        if verdict == nil { verdict = correct ? .correct : .incorrect }
        isAnswered = true
    }

    private func resetAnswerState() {
        selectedChoice = nil
        selectedPosition = nil
        writtenAnswer = ""
        verdict = nil
        judged = nil
        isChecking = false
        isAnswered = false
    }

    private func advance(_ question: LearnEngine.RoundQuestion, wasCorrect: Bool) {
        // Learn mode never produces a card-less question -- every
        // `RoundQuestion` here has a real backing card.
        guard let cardId = question.cardId else { return }
        try? store.recordLearnAnswer(cardId: cardId, wasCorrect: wasCorrect)
        streak = streak.after(correct: wasCorrect)
        store.saveLearnStreak(streak)
        if wasCorrect { roundCorrect += 1 } else { roundIncorrect += 1 }
        refreshMastery()

        if isReviewingMisses {
            missedQueue.removeFirst()
            reviewAnswered += 1
        } else {
            queue.removeFirst()
            mainAnswered += 1
            // Set aside for the review pass rather than requeued here --
            // every card gets asked once before any of them get asked
            // twice, the way Quizlet retests what you missed at the end
            // instead of resurfacing it mid-round.
            if !wasCorrect { missedQueue.append(question) }
        }
        resetAnswerState()

        if !isReviewingMisses, queue.isEmpty {
            if missedQueue.isEmpty {
                isAtCheckpoint = true
            } else {
                isReviewingMisses = true
                reviewTotal = missedQueue.count
                reviewAnswered = 0
            }
        } else if isReviewingMisses, missedQueue.isEmpty {
            isAtCheckpoint = true
        }
    }
}
