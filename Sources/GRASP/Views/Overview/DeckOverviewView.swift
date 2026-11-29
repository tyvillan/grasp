import SwiftUI
import GRASPCore

/// What the deck toolbar asked the Overview to rewrite.
enum OverviewRewriteRequest: Equatable {
    /// Notes changed since their overview was written.
    case stale
    /// Every note in scope, written or not.
    case all
}

/// The Overview half of the deck view: every note behind this deck,
/// summarised, in reading order.
struct DeckOverviewView: View {
    @Environment(AppStore.self) private var store
    let scope: AppStore.DeckScope
    /// Set from the deck toolbar ("Rewrite with AI", "Rewrite out-of-date
    /// overviews"): asks before writing, then clears itself.
    @Binding var rewriteRequest: OverviewRewriteRequest?
    /// Hands a card back to `DeckDetailView`, which switches to Cards and
    /// selects it.
    let onOpenCard: (String) -> Void

    @State private var overview: DeckOverview?
    /// The lesson being read: the last one whose top has scrolled past the
    /// top of the page. The contents list expands only this one.
    @State private var currentLesson: String?
    @State private var isGeneratorAvailable = false
    /// The run in progress, owned by the store so it survives a switch to
    /// the Cards tab and back (which rebuilds this view) with its Stop
    /// button intact -- and so a second run can't start over the same
    /// notes while it goes.
    private var jobKey: String { store.overviewJobKey(courseId: courseId) }
    private var activity: AIActivity? { store.aiJob(jobKey)?.activity }
    private var isWriting: Bool { activity != nil }
    private var courseId: String? { store.courseId(of: scope) }
    /// The "write these overviews?" sheet, and everything it shows, as one
    /// value: a sheet opened by a flag plus separate state can come up with
    /// the state from before the click (it once said "0 notes" over a deck
    /// with two).
    @State private var confirmation: OverviewRun?
    private struct OverviewRun: Identifiable {
        let id = UUID()
        let materialIds: [String]
        let mentionsMath: Bool
        let generator: OverviewOrigin?
        let cloudModel: String?
        let quotaWarning: String?
    }
    /// Set when a run ends with notes it couldn't write. Every AI action in
    /// this app fails soft by design, and a note that silently didn't
    /// appear looks exactly like one that was never attempted -- a run once
    /// skipped two lectures in the middle of a course with nothing on
    /// screen to say so.
    @State private var failure: Failure?
    /// The same guard, for the same reason, as `DeckDetailView`'s: `scope`
    /// is a `let`, so a `Task` started from the write button holds whichever
    /// deck was open when it was pressed, while this counter read back after
    /// an await always sees the live one. Nothing in the app can cancel an
    /// AI call, so this is the only thing standing between a slow run and
    /// one deck's content appearing under another deck's name.
    @State private var scopeGeneration = 0

    private struct Failure: Equatable {
        var message: String
        /// The notes to try again, in their original order.
        var retry: [String]
    }

    private var deckIds: [String] { store.deckIds(in: scope) }

    var body: some View {
        VStack(spacing: 0) {
            if let activity {
                AIProgressStrip(
                    activity: activity,
                    onStop: { store.stopAIJob(jobKey) },
                    stopHelp: "Stops now. Notes already written are kept; the one in progress is discarded."
                )
            } else if let failure {
                failureNotice(failure)
            }
            // Staleness isn't a pinned banner any more: the card list's
            // status strip counts it, More rewrites it, and each changed
            // note's header carries an "Out of date" chip.
            // Fills what's left under the strip, so a short empty state sits
            // in the middle of that space, not the whole group in the middle of the pane.
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: scope) {
            scopeGeneration += 1
            load()
            isGeneratorAvailable = await isAnyGeneratorAvailable()
        }
        .onChange(of: store.revision) { _, _ in load() }
        .onChange(of: rewriteRequest, initial: true) { _, request in
            guard let request else { return }
            rewriteRequest = nil
            if overview == nil { load() }
            guard let overview, !isWriting else { return }
            let ids: [String]
            switch request {
            case .stale: ids = overview.staleEntries.map(\.materialId)
            case .all: ids = overview.entries.map(\.materialId) + overview.writable.map(\.materialId)
            }
            if !ids.isEmpty { prepare(ids) }
        }
        .sheet(item: $confirmation) { run in
            WriteOverviewsSheet(
                noteCount: run.materialIds.count,
                mentionsMath: run.mentionsMath,
                generator: run.generator,
                cloudModel: run.cloudModel,
                quotaWarning: run.quotaWarning,
                onConfirm: {
                    confirmation = nil
                    write(run.materialIds)
                },
                onCancel: { confirmation = nil }
            )
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if let overview, !overview.entries.isEmpty {
            GeometryReader { proxy in
                // The contents rail only appears when there's room for it
                // beside a full-measure column. Below that the column simply
                // fills the pane -- a squeezed column plus a squeezed rail
                // is worse than either on its own. Above it the rail widens
                // into the spare space (up to a limit), so lesson titles
                // aren't cut short beside empty space.
                let spare = proxy.size.width - OverviewMetrics.measure - OverviewMetrics.contentsGap - 64
                let showsContents = spare >= OverviewMetrics.contentsWidth
                let railWidth = min(OverviewMetrics.contentsMaxWidth, max(OverviewMetrics.contentsWidth, spare))
                let unitWidth = OverviewMetrics.measure + OverviewMetrics.contentsGap + railWidth
                // Column and rail are centred *together*, so on a wide
                // window the spare space splits evenly either side instead
                // of piling up on the right the way it used to.
                let leading = showsContents
                    ? max(32, (proxy.size.width - unitWidth) / 2)
                    : max(24, (proxy.size.width - OverviewMetrics.measure) / 2)
                ScrollViewReader { reader in
                    ZStack(alignment: .topLeading) {
                        ScrollView {
                            lessonColumn(overview)
                                .frame(width: min(OverviewMetrics.measure, proxy.size.width - 48),
                                       alignment: .leading)
                                .padding(.leading, leading)
                                .padding(.vertical, 32)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .coordinateSpace(name: Self.scrollSpace)
                        .onPreferenceChange(LessonTops.self) { tops in
                            // Only a change of lesson redraws the rail, not every scrolled point.
                            let reading = tops.filter { $0.value <= 140 }.max { $0.value < $1.value }?.key
                                ?? overview.entries.first?.id
                            if reading != currentLesson { currentLesson = reading }
                        }
                        // Outside the scroll view, so it stays put while the
                        // lesson scrolls beside it -- a contents list that
                        // scrolls away is only useful at the top of the page.
                        if showsContents {
                            LessonContents(entries: overview.entries,
                                           current: currentLesson ?? overview.entries.first?.id) { anchor in
                                jump(to: anchor, in: overview, reader: reader)
                            }
                            .frame(width: railWidth, alignment: .leading)
                            .padding(.leading, leading + OverviewMetrics.measure + OverviewMetrics.contentsGap)
                            .padding(.top, 36)
                        }
                    }
                }
            }
        } else if overview == nil {
            Color.clear
        } else {
            emptyState
        }
    }

    /// Every note's lesson in reading order, with a rule between them so a
    /// multi-note deck reads as a sequence of lessons rather than one run of
    /// unrelated sections.
    ///
    /// Lazy, so only the lessons near the screen are built: a course or
    /// All Cards page holds a dozen or more lessons with charts and
    /// diagrams, and laying them all out at once made scrolling choppy.
    private func lessonColumn(_ overview: DeckOverview) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            creditLine(overview)
                .padding(.bottom, 12)
            if !overview.writable.isEmpty {
                missingStrip(overview)
                    .padding(.bottom, overview.staleEntries.isEmpty ? 28 : 10)
            }
            if !overview.staleEntries.isEmpty {
                staleStrip(overview)
                    .padding(.bottom, 28)
            }
            ForEach(Array(overview.entries.enumerated()), id: \.element.id) { index, entry in
                // One child per lesson, so the lazy stack can build each on its own.
                VStack(alignment: .leading, spacing: 0) {
                    if index > 0 {
                        Rectangle()
                            .fill(GRASPColor.hairline)
                            .frame(height: 1)
                            .padding(.vertical, 40)
                    }
                    // Staleness is said once, by `staleNotice` above the
                    // lessons, with each changed note's own header carrying a
                    // small "Out of date" chip -- not a third banner per note.
                    OverviewSectionsView(overview: entry) { cardIds in
                        if let first = cardIds.first { onOpenCard(first) }
                    }
                }
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: LessonTops.self,
                                           value: [entry.id: geometry.frame(in: .named(Self.scrollSpace)).minY])
                })
                .id(entry.id)
            }
            footer(overview)
                .padding(.top, 32)
        }
    }

    private static let scrollSpace = "overviewScroll"

    /// A contents link inside a lesson the lazy column hasn't built yet
    /// can't be scrolled to directly: go to its lesson first, which builds
    /// it, then to the section.
    private func jump(to anchor: String, in overview: DeckOverview, reader: ScrollViewProxy) {
        let lesson = overview.entries.first { entry in
            entry.id == anchor || anchor.hasPrefix(entry.materialId + "#") || entry.sections.contains { $0.id == anchor }
        }
        // Lessons the column hasn't built yet are laid out at an estimated
        // height, so one jump can land short. Go to the lesson, then to the
        // target, and settle on it again once the lessons around it exist.
        if let lesson { reader.scrollTo(lesson.id, anchor: .top) }
        Task { @MainActor in
            for delay in [60, 140, 260] {
                try? await Task.sleep(for: .milliseconds(delay))
                reader.scrollTo(anchor, anchor: .top)
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        let writable = overview?.writable ?? []
        if !isGeneratorAvailable {
            // A deliberate deviation from this app's usual "hide the AI
            // affordance" rule. The refine button can vanish silently
            // because there are cards around it; here the pane would just
            // be blank behind a tab the user only just clicked.
            ContentUnavailableView {
                Label("Overviews need an AI model", systemImage: "sparkles")
            } description: {
                Text("Writing an overview takes an AI model, Ollama or Apple's on-device "
                     + "model on this Mac, or Google Gemini in the cloud. None is set up right "
                     + "now. Settings → AI has the setup, and everything else in GRASP works "
                     + "without it.")
            }
        } else if isWriting {
            // The strip above says which note and how far along; this says what to expect.
            ContentUnavailableView {
                Label("Writing your overview", systemImage: "text.book.closed")
            } description: {
                Text("Each note's overview appears here as soon as it's written. "
                     + "You can keep using GRASP while it works.")
            }
        } else if writable.isEmpty, let overview, !overview.missing.isEmpty {
            ContentUnavailableView {
                Label("Nothing to summarise", systemImage: "text.book.closed")
            } description: {
                Text(missingExplanation(overview))
            }
        } else {
            ContentUnavailableView {
                Label("No overview yet", systemImage: "text.book.closed")
            } description: {
                Text("GRASP can read the \(writable.count) note\(writable.count == 1 ? "" : "s") "
                     + "behind this deck and write a study overview for each: key takeaways, "
                     + "the definitions worth knowing, worked examples, and an outline.")
            } actions: {
                Button("Write Overview\(writable.count == 1 ? "" : "s")…") {
                    prepare(writable.map(\.materialId))
                }
                .buttonStyle(GRASPProminentButton())
                .disabled(isWriting || writable.isEmpty)
            }
        }
    }

    private func missingExplanation(_ overview: DeckOverview) -> String {
        let tooShort = overview.missing.filter { if case .tooShort = $0.reason { return true } else { return false } }
        let tooLong = overview.missing.filter { if case .tooLong = $0.reason { return true } else { return false } }
        var parts: [String] = []
        if !tooShort.isEmpty {
            parts.append("\(tooShort.count) note\(tooShort.count == 1 ? " is" : "s are") too short "
                         + "to be worth summarising")
        }
        if !tooLong.isEmpty {
            parts.append("\(tooLong.count) note\(tooLong.count == 1 ? " is" : "s are") long enough "
                         + "to be reference material rather than a lecture")
        }
        return parts.isEmpty
            ? "There are no source notes behind this deck."
            : parts.joined(separator: ", and ") + "."
    }

    /// What a downloaded overview is called: the deck, the course, or the
    /// exam it was opened from.
    private var scopeTitle: String {
        switch scope {
        case .deck(let id):
            return ((try? store.deck(id)) ?? nil)?.name ?? "Overview"
        case .course(let id):
            return store.coursesBySemester.values.joined().first { $0.id == id }?.name ?? "Overview"
        case .exam(_, let examEventId):
            return store.calendarEvent(examEventId)?.title ?? "Overview"
        }
    }

    private func footer(_ overview: DeckOverview) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if overview.handTypedCardCount > 0 {
                Text("\(overview.handTypedCardCount) card"
                     + "\(overview.handTypedCardCount == 1 ? " in this deck was" : "s in this deck were") "
                     + "typed by hand and aren't covered here.")
            }
            ExportMenu(title: "Download Overview") {
                OverviewExport.document(entries: overview.entries, title: scopeTitle)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.bottom, 6)
            let writable = overview.writable
            if !writable.isEmpty, isGeneratorAvailable {
                Button("Write \(writable.count) more overview\(writable.count == 1 ? "" : "s")…") {
                    prepare(writable.map(\.materialId))
                }
                .buttonStyle(GRASPQuietButton())
                .disabled(isWriting)
                .padding(.top, 6)
            }
        }
        .graspType(.meta)
        .foregroundStyle(GRASPColor.textTertiary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Notices

    private func failureNotice(_ failure: Failure) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.graspUI(size: 12))
                .foregroundStyle(GRASPColor.rejected)
            Text(failure.message)
                .graspType(.body)
                .foregroundStyle(GRASPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if !failure.retry.isEmpty, isGeneratorAvailable {
                Button("Try Again") { write(failure.retry) }
                    .buttonStyle(GRASPQuietButton())
                    .disabled(isWriting)
            }
            Button("Dismiss") { self.failure = nil }
                .buttonStyle(GRASPQuietButton())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(GRASPColor.rejectedSoft.opacity(0.55))
        .background(alignment: .bottom) {
            Rectangle().fill(GRASPColor.hairline).frame(height: 1)
        }
    }

    /// "Written by AI from 4 notes", plus how many are out of date.
    private func creditLine(_ overview: DeckOverview) -> some View {
        let notes = overview.entries.count
        return HStack(spacing: 6) {
            Image(systemName: AIGlyph.symbol)
                .font(.graspUI(size: 10, weight: .semibold))
                .foregroundStyle(GRASPColor.accent)
            // How many are out of date is the strip's to say, once.
            Text("Written by AI from \(notes) note\(notes == 1 ? "" : "s")")
                .graspType(.meta)
                .foregroundStyle(GRASPColor.textTertiary)
        }
    }

    /// The Overview's status strip -- at the top of the lessons, scrolling
    /// with them, not pinned -- with its one action.
    /// Notes behind this deck with no overview yet -- after a run that was
    /// stopped or interrupted, or a note added later. One click writes them.
    private func missingStrip(_ overview: DeckOverview) -> some View {
        let missing = overview.writable
        let names = missing.prefix(2).map(\.title).joined(separator: ", ")
        let more = missing.count > 2 ? " and \(missing.count - 2) more" : ""
        return HStack(spacing: 10) {
            Image(systemName: "text.badge.plus")
                .font(.graspUI(size: 12))
                .foregroundStyle(GRASPColor.textTertiary)
            Text(missing.count == 1
                 ? "1 note has no overview yet: \(names)"
                 : "\(missing.count) notes have no overview yet: \(names)\(more)")
                .graspType(.body)
                .foregroundStyle(GRASPColor.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                prepare(missing.map(\.materialId))
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: AIGlyph.symbol)
                        .font(.graspUI(size: 11, weight: .semibold))
                        .foregroundStyle(GRASPColor.accent)
                    Text(missing.count == 1 ? "Write it" : "Write them")
                }
            }
            .buttonStyle(GRASPQuietButton())
            .disabled(isWriting || !isGeneratorAvailable)
            .help("Write overviews for just the notes that don't have one")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(GRASPColor.surface, in: RoundedRectangle(cornerRadius: GRASPRadius.inner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: GRASPRadius.inner, style: .continuous).strokeBorder(GRASPColor.hairline))
    }

    private func staleStrip(_ overview: DeckOverview) -> some View {
        let stale = overview.staleEntries
        return HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.graspUI(size: 12))
                .foregroundStyle(GRASPColor.textTertiary)
            Text(stale.count == 1
                 ? "1 overview out of date: \(stale[0].title) changed since it was written"
                 : "\(stale.count) overviews out of date")
                .graspType(.body)
                .foregroundStyle(GRASPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                prepare(stale.map(\.materialId))
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: AIGlyph.symbol)
                        .font(.graspUI(size: 11, weight: .semibold))
                        .foregroundStyle(GRASPColor.accent)
                    Text("Rewrite all")
                }
            }
            .buttonStyle(GRASPQuietButton())
            .disabled(isWriting || !isGeneratorAvailable)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(GRASPColor.surface, in: RoundedRectangle(cornerRadius: GRASPRadius.inner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: GRASPRadius.inner, style: .continuous).strokeBorder(GRASPColor.hairline))
    }

    // MARK: - Loading and writing

    private func load() {
        overview = try? store.deckOverview(inDecks: deckIds)
    }

    private func isAnyGeneratorAvailable() async -> Bool {
        await CardGenerators.select().isAvailable
    }

    private func prepare(_ materialIds: [String]) {
        guard !materialIds.isEmpty else { return }
        let mentionsMath = (try? store.overviewMaterials(inDecks: deckIds))?
            .contains { (try? store.noteText(forMaterial: $0.id))??.hasMath == true } ?? false
        Task {
            let generator = await CardGenerators.select()
            let origin = OverviewOrigin.of(generator)
            confirmation = OverviewRun(
                materialIds: materialIds,
                mentionsMath: mentionsMath,
                generator: origin?.origin,
                cloudModel: origin?.origin == .cloud ? origin?.model : nil,
                quotaWarning: AIQuotaEstimate.warning(
                    needed: AIQuotaEstimate.overviewRequests(notes: materialIds.count), mode: AIPreferences.mode))
        }
    }

    /// The loop lives here rather than in the store so each note's section
    /// lands in the reader as it finishes. That incremental arrival is the
    /// real progress indicator; the bar just says how much is left.
    private func write(_ materialIds: [String]) {
        guard !materialIds.isEmpty else { return }
        failure = nil
        let generation = scopeGeneration
        let run = AIActivity(headline: "Writing overviews", units: materialIds.count, unitName: "Note")
        let titles = Dictionary(uniqueKeysWithValues: materialIds.map { ($0, title(of: $0)) })

        store.runAIJob(jobKey, activity: run) { [store] run in
            var failed: [(materialId: String, title: String, outcome: AppStore.OverviewOutcome)] = []
            var wroteAny = false
            for (index, materialId) in materialIds.enumerated() {
                if Task.isCancelled { break }
                let title = titles[materialId] ?? "note"
                run.headline = materialIds.count == 1
                    ? "Writing overview · \(title)"
                    : "Writing overview \(index + 1) of \(materialIds.count) · \(title)"

                let reporter = run.reporter(forUnit: index)
                let outcome = await AIProgress.$current.withValue(reporter) {
                    await store.writeOverview(forMaterial: materialId, force: true)
                }
                run.completeUnit(index)
                switch outcome {
                case .written: wroteAny = true
                case .empty, .unavailable: failed.append((materialId, title, outcome))
                case .unchanged, .tooShort, .tooLong, .cancelled: break
                }

                // Carries on through a deck switch -- the store persists each
                // note as it lands -- but only refreshes this view while it's
                // still showing the deck the run started on.
                if generation == scopeGeneration { load() }
            }
            guard generation == scopeGeneration else { return }
            load()
            // A stop is the student's own choice, not a failure to explain.
            if !run.stopRequested, !failed.isEmpty {
                failure = Failure(
                    message: explanation(failed: failed, wroteAny: wroteAny, slept: run.sleptDuringRun),
                    retry: failed.map(\.materialId)
                )
            }
        }
    }

    private func title(of materialId: String) -> String {
        overview?.missing.first { $0.materialId == materialId }?.title
            ?? overview?.entries.first { $0.materialId == materialId }?.title
            ?? "note"
    }

    /// Names the notes, because "2 notes failed" in a deck of eight leaves
    /// the student hunting for which two.
    private func explanation(
        failed: [(materialId: String, title: String, outcome: AppStore.OverviewOutcome)],
        wroteAny: Bool,
        slept: Bool
    ) -> String {
        let names = failed.map(\.title)
        let list: String
        switch names.count {
        case 1: list = names[0]
        case 2: list = "\(names[0]) and \(names[1])"
        case 3...4: list = names.dropLast().joined(separator: ", ") + ", and " + names.last!
        default: list = "\(names.count) notes"
        }
        let what = "\(list) couldn't be written" + (wroteAny ? "; the rest were." : ".")

        if slept {
            return what + " Your Mac went to sleep during the run, which stops the model "
                 + "mid-answer. Keep the lid open until it finishes."
        }
        // In Cloud/Automatic the reason is usually Google's own message.
        if AIPreferences.mode.usesCloud, let reason = CloudUsage.shared.lastTransportError {
            // A transport error's own text can be a system dump.
            let technical = reason.contains("Error Domain=") || reason.contains("(code ") || reason.contains("UserInfo=")
            return what + (technical ? " Google couldn't be reached. Check your connection and try again." : " \(reason)")
        }
        if failed.allSatisfy({ $0.outcome == .empty }) {
            return what + " The model ran but came back with nothing usable."
        }
        return what + " The model stopped responding partway. Settings → AI shows "
             + "whether it's reachable."
    }
}

/// Explains what a run will produce and roughly how long it will take.
/// This is the one action in the app long enough that the estimate can
/// change the decision, which is why it states one.
struct WriteOverviewsSheet: View {
    let noteCount: Int
    let mentionsMath: Bool
    let generator: OverviewOrigin?
    /// The cloud model's name, when the cloud is writing.
    var cloudModel: String? = nil
    /// Set when today's free allowance probably won't cover the run.
    var quotaWarning: String? = nil
    let onConfirm: () -> Void
    let onCancel: () -> Void

    private var estimate: String {
        // Measured, not hoped: qwen3.5 on an M-series laptop took three to
        // five minutes a note -- a plan, then a call per section. The old
        // "30 seconds a note" promised a two-minute run that took forty. On
        // Gemini each call is quick, and the pacing that keeps the free tier
        // happy (one request every six seconds) is what sets the pace.
        let seconds = noteCount * (generator == .cloud ? 90 : 240)
        let minutes = seconds / 60
        if minutes < 90 { return "roughly \(minutes) minutes" }
        let hours = (Double(minutes) / 60 * 2).rounded() / 2
        return "roughly \(hours.formatted(.number.precision(.fractionLength(0...1)))) hours"
    }

    var body: some View {
        GRASPSheet(
            eyebrow: "Overview",
            title: noteCount == 1 ? "Write an overview?" : "Write overviews for \(noteCount) notes?",
            icon: AIGlyph.symbol, width: 480, showsClose: false
        ) {
            VStack(alignment: .leading, spacing: 10) {
                effect("list.bullet", "Key takeaways, the definitions worth knowing, worked "
                                     + "examples, and the note's own outline.")
                if generator == .cloud {
                    effect("cloud", "Written by \(cloudModel ?? CloudProvider.name) in the cloud. Your notes "
                                    + "are sent to Google, and its free tier may use them to improve "
                                    + "Google's products.")
                }
                if let quotaWarning {
                    effect("gauge.with.dots.needle.67percent", quotaWarning)
                }
                effect("clock", "Takes \(estimate). You can keep using the rest of GRASP while "
                                + "it runs, and stop it at any time.")
                effect("laptopcomputer", "Keep the lid open. GRASP stops your Mac from dozing off "
                                         + "while it works, but closing the lid still puts it to "
                                         + "sleep and interrupts the model.")
                if mentionsMath {
                    effect("function", "Some of these notes contain formulas. They'll be shown as "
                                       + "written rather than typeset.")
                }
                if generator == .appleOnDevice {
                    // Said before the run, not after. The on-device model is
                    // a genuine fallback rather than an equal one, and
                    // finding that out from a thin result is worse than
                    // being told while the choice is still open.
                    effect("exclamationmark.triangle",
                           "Using Apple's on-device model, which writes noticeably thinner "
                           + "overviews and splits long notes into more pieces. Starting Ollama, "
                           + "or a cloud model in Settings → AI, gives markedly better results.")
                }
            }
            .popupGroup(padding: 14)
        } footer: {
            Button("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
            Button(noteCount == 1 ? "Write it" : "Write them", action: onConfirm)
                .buttonStyle(GRASPProminentButton())
                .keyboardShortcut(.defaultAction)
        }
    }

    private func effect(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.graspUI(size: 12))
                .foregroundStyle(GRASPColor.accent)
                .frame(width: 16)
            Text(text)
                .graspType(.body)
                .foregroundStyle(GRASPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

/// "On this page": every lesson's section headings, as jump links.
///
/// Because the headings are claims, this list doubles as a one-glance
/// summary of the whole deck -- reading down it is reading the argument of
/// the lecture. That's the other reason the headings are written as
/// sentences rather than topics.
/// Where each built lesson's top sits in the scroll view, by lesson id.
private struct LessonTops: PreferenceKey {
    static let defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The "On this page" rail: every lesson under its lecture tag ("MODULE 2 ·
/// SEP 3"), with only the lesson being read opened to its sections, so a
/// course of a dozen lessons reads as a list of lectures, not a wall of
/// headings. It keeps the open lesson in view as the page scrolls.
private struct LessonContents: View {
    let entries: [RenderedOverview]
    let current: String?
    let onJump: (String) -> Void

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("On this page")
                        .graspType(.eyebrow)
                        .textCase(.uppercase)
                        .foregroundStyle(GRASPColor.textTertiary)

                    ForEach(entries) { entry in
                        let isOpen = entries.count == 1 || entry.id == current
                        VStack(alignment: .leading, spacing: 7) {
                            if entries.count > 1 {
                                lessonLink(entry, isOpen: isOpen)
                            }
                            if isOpen {
                                VStack(alignment: .leading, spacing: 7) {
                                    ForEach(entry.sections) { section in
                                        link(section.heading, anchor: section.id)
                                    }
                                    if !entry.takeaways.isEmpty {
                                        link("Key takeaways", anchor: "\(entry.materialId)#takeaways")
                                    }
                                }
                                .padding(.leading, entries.count > 1 ? 10 : 0)
                                .overlay(alignment: .leading) {
                                    if entries.count > 1 {
                                        Rectangle().fill(GRASPColor.accent.opacity(0.6)).frame(width: 2)
                                    }
                                }
                            }
                        }
                        .id(entry.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.never)
            .onChange(of: current) { _, open in
                guard let open else { return }
                withAnimation(Motion.glide) { reader.scrollTo(open, anchor: .center) }
            }
        }
    }

    private func lessonLink(_ entry: RenderedOverview, isOpen: Bool) -> some View {
        Button {
            onJump(entry.id)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                if let kicker = entry.kicker {
                    Text(kicker)
                        .font(.graspUI(size: 10, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(isOpen ? GRASPColor.accent : GRASPColor.textTertiary)
                }
                Text(entry.title)
                    .font(.graspUI(size: 12.5, weight: .semibold))
                    .foregroundStyle(isOpen ? GRASPColor.textPrimary : GRASPColor.textSecondary)
                    .lineLimit(isOpen ? 3 : 2)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(entry.title)
    }

    private func link(_ text: String, anchor: String) -> some View {
        Button {
            onJump(anchor)
        } label: {
            Text(text)
                .font(.graspUI(size: 12))
                .foregroundStyle(GRASPColor.textSecondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(text)
    }
}
