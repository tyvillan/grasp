import SwiftUI
import GRASPCore

/// A deck's Questions tab: the deck's saved questions, each with where it
/// came from, what kind it is, and how it did lately. Questions are for
/// practicing like the exam; cards are for remembering. No Learn ladder or
/// meter here. AI-written questions arrive as drafts under "To review", and
/// stay on this device until approved. Shared by the Mac and the iPhone.
struct QuestionsTab: View {
    @Environment(AppStore.self) private var store
    let deckIds: [String]
    let courseId: String?
    var query = ""
    /// Opens the editor for a new question (the Add menu sets it).
    @Binding var isWriting: Bool
    /// Opens "Generate questions with AI" (the Add menu sets it).
    @Binding var isGenerating: Bool
    /// Opens "From a photo" (the Add menu sets it).
    @Binding var isImportingPhoto: Bool
    /// The decks a new question can go in.
    let decks: [Deck]
    var scopeName = ""
    /// When the screen puts its own Select button in its toolbar (the Mac
    /// deck page), it owns the select-mode flag and this tab hides its own.
    var externalSelecting: Binding<Bool>?

    private enum Filter: Hashable { case all, review }

    @State private var questions: [TestQuestion] = []
    @State private var history: [String: QuestionHistory] = [:]
    @State private var states: [String: UnderstandingState] = [:]
    @State private var noteTitles: [String: String] = [:]
    @State private var hasLoaded = false
    @State private var filter: Filter = .all
    @State private var editing: TestQuestion?
    @State private var pendingDelete: TestQuestion?
    @State private var approveMessage: String?
    /// Why a draft stayed under To review after Approve all or Approve.
    @State private var notApproved: [String: String] = [:]
    @State private var showingDrops = false
    /// Select mode: tick several questions, then move, copy, suspend or delete them together.
    @State private var localSelecting = false
    private var selecting: Bool {
        get { externalSelecting?.wrappedValue ?? localSelecting }
        nonmutating set {
            if let externalSelecting { externalSelecting.wrappedValue = newValue } else { localSelecting = newValue }
        }
    }
    @State private var selectedIds: Set<String> = []
    @State private var pick: DeckPick?
    /// Every deck of this course, for moving and copying.
    @State private var courseDecks: [Deck] = []
    /// The pictures of photo questions, by image id, and the one being looked at.
    @State private var photos: [String: Data] = [:]
    @State private var viewingPhoto: ViewedPhoto?
    /// A question's thumbnail: its own part of the page when the reader found where it is.
    @State private var thumbs: [String: Data] = [:]
    @State private var pendingBulkDelete = false

    #if DEBUG
    private var debugShow: String? { ProcessInfo.processInfo.environment["GRASP_QUESTIONS_SHOW"] }
    #endif

    /// On the Mac the bar stays put while the list scrolls under it. On the iPhone
    /// the tab sits inside a List row, where a pinned header has nothing to pin to.
    private static var pinnedBar: PinnedScrollableViews {
        #if os(macOS)
        [.sectionHeaders]
        #else
        []
        #endif
    }

    private var drafts: [TestQuestion] { questions.filter { $0.statusKind == .draft } }
    private var jobKey: String { store.questionDraftJobKey(courseId: courseId) }
    /// The writing or photo-reading job running for this course, if any.
    private var runningJob: (String, AppStore.AIJob)? {
        for key in [jobKey, store.photoImportJobKey(courseId: courseId)] {
            if let job = store.aiJob(key) { return (key, job) }
        }
        return nil
    }
    private var run: AppStore.QuestionDraftRunResult? {
        store.lastQuestionDraftRun.flatMap { Set($0.deckIds) == Set(deckIds) ? $0 : nil }
    }

    private var shown: [TestQuestion] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        var matching = needle.isEmpty ? questions : questions.filter { $0.promptText.lowercased().contains(needle) }
        if filter == .review { matching = matching.filter { $0.statusKind == .draft } }
        // Drafts first, then the rest; suspended questions sink to the bottom.
        let order: (TestQuestion) -> Int = { $0.statusKind == .draft ? 0 : ($0.statusKind == .active ? 1 : 2) }
        return matching.enumerated().sorted { (order($0.element), $0.offset) < (order($1.element), $1.offset) }.map(\.element)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let (key, job) = runningJob {
                AIProgressStrip(activity: job.activity, onStop: { store.stopAIJob(key) },
                                stopHelp: "Stops now. Questions already written are kept as drafts.")
                    .padding(.horizontal, 18).padding(.top, 12)
            }
            if let run { runBanner(run).padding(.horizontal, 18).padding(.top, 12) }
            if let approveMessage {
                notice(approveMessage, icon: "checkmark.circle", tint: GRASPColor.success) { self.approveMessage = nil }
                    .padding(.horizontal, 18).padding(.top, 12)
            }
            if hasLoaded && questions.isEmpty {
                QuestionsEmptyState { isWriting = true }
            } else if hasLoaded {
                // The bar stays at the top while a long list scrolls under it.
                LazyVStack(spacing: 0, pinnedViews: Self.pinnedBar) {
                    Section {
                        ForEach(shown) { question in
                            QuestionRow(
                                question: question, history: history[question.id], state: states[question.id],
                                noteTitle: question.materialId.flatMap { noteTitles[$0] },
                                notApprovedReason: notApproved[question.id],
                                photo: thumbs[question.id] ?? question.imageId.flatMap { photos[$0] },
                                photoIsCrop: thumbs[question.id] != nil,
                                onOpenPhoto: {
                                    if let data = question.imageId.flatMap({ photos[$0] }) {
                                        viewingPhoto = ViewedPhoto(data: data, box: PhotoBox(encoded: question.imageCrop))
                                    }
                                },
                                selecting: selecting, isSelected: selectedIds.contains(question.id),
                                onToggle: { toggle(question.id) },
                                onEdit: { editing = question },
                                onApprove: { approve(question) },
                                onSetStatus: { store.setQuestionStatus(question.id, to: $0) },
                                onMove: { pick = DeckPick(mode: .move, ids: [question.id]) },
                                onCopy: { pick = DeckPick(mode: .copy, ids: [question.id]) },
                                onDelete: {
                                    // A draft was never approved: deleting it needs no second question.
                                    if question.statusKind == .draft { store.deleteCodeQuestion(question.id) } else { pendingDelete = question }
                                }
                            )
                            Rectangle().fill(GRASPColor.hairline).frame(height: 1)
                        }
                    } header: {
                        listBar
                    }
                }
            }
        }
        .task(id: "\(store.revision)-\(deckIds.joined())") { load() }
        .task { store.addMissingChoicesInBackground() }
        .onChange(of: store.lastQuestionDraftRun) { _, new in
            if let new, new.outcome.saved > 0 { filter = .review }
            #if DEBUG
            if new != nil, debugShow == "drops" || ProcessInfo.processInfo.environment["GRASP_SHOW_DROPS"] == "1" { showingDrops = true }
            #endif
        }
        #if DEBUG
        .task(id: deckIds.joined()) {
            // Screenshots only, with the canned writer on. It starts over when the decks
            // arrive, so it never acts on a copy of this view made before they were known.
            guard !deckIds.isEmpty, StubHooks.enabled("GRASP_STUB_QUESTIONS"), ["approveall", "editdraft", "select", "pick", "editphoto", "viewphoto", "photoimport"].contains(debugShow ?? "") else { return }
            try? await Task.sleep(for: .milliseconds(900))
            if debugShow == "select" || debugShow == "pick" {
                selecting = true
                selectedIds = Set(shown.prefix(2).map(\.id))
                if debugShow == "pick" { pick = DeckPick(mode: .move, ids: Array(selectedIds)) }
                return
            }
            if debugShow == "photoimport" { isImportingPhoto = true; return }
            if debugShow == "editphoto" || debugShow == "viewphoto" {
                filter = .review
                let wanted = ProcessInfo.processInfo.environment["GRASP_PHOTO_QUESTION"] ?? ""
                guard let question = questions.first(where: { $0.imageId != nil && $0.promptText.contains(wanted) }) else { return }
                if debugShow == "editphoto" { editing = question } else if let data = question.imageId.flatMap({ photos[$0] }) {
                    viewingPhoto = ViewedPhoto(data: data, box: PhotoBox(encoded: question.imageCrop))
                }
                return
            }
            if debugShow == "editdraft" {
                filter = .review
                editing = questions.first { $0.statusKind == .draft }
                return
            }
            filter = .review
            approveAll()
        }
        #endif
        .sheet(isPresented: $isWriting) { QuestionEditorSheet(decks: decks) }
        .sheet(isPresented: $isImportingPhoto) {
            PhotoImportSheet(decks: decks, defaultDeckId: deckIds.first, courseId: courseId)
        }
        .sheet(isPresented: $isGenerating) {
            GenerateQuestionsSheet(deckIds: deckIds, courseId: courseId, scopeName: scopeName)
        }
        .sheet(isPresented: $showingDrops) {
            if let run { DroppedQuestionsSheet(drops: run.outcome.drops) }
        }
        .sheet(item: $editing, onDismiss: { notApproved = [:] }) { question in
            if CodeQuestionDraft(question) != nil {
                CodeQuestionEditorSheet(editing: question)
            } else {
                QuestionEditorSheet(decks: decks, editing: question)
            }
        }
        .sheet(item: $viewingPhoto) { viewed in
            QuestionPhotoSheet(data: viewed.data, box: viewed.box)
        }
        .sheet(item: $pick) { pick in
            QuestionDeckPickerSheet(mode: pick.mode, count: pick.ids.count, decks: courseDecks,
                                    excluding: pick.mode == .move ? currentDeckIds(of: pick.ids) : []) { deck in
                finishPick(pick, deck: deck)
            }
        }
        .sheet(isPresented: $pendingBulkDelete) {
            ConfirmationSheet(
                icon: "trash", title: "Delete \(selectedIds.count) Questions?",
                message: "They will no longer appear in tests. Past test results are kept.",
                confirmTitle: "Delete"
            ) {
                store.deleteCodeQuestions(Array(selectedIds))
                endSelecting()
            }
        }
        .sheet(item: $pendingDelete) { question in
            ConfirmationSheet(
                icon: "trash", title: "Delete This Question?",
                message: "It will no longer appear in tests. Past test results are kept.",
                confirmTitle: "Delete"
            ) {
                CodeQuestionBankDeleter.delete(question.id, store: store)
            }
        }
    }

    // MARK: Filter and approving

    /// The bar above the list: the filter pills and Select, or, while selecting, the count and Actions.
    private var listBar: some View {
        HStack(spacing: 8) {
            if selecting {
                Button("Done") { endSelecting() }.buttonStyle(GRASPQuietButton())
                Text(selectedIds.isEmpty ? "Tick questions" : "\(selectedIds.count) selected")
                    .graspType(.meta).foregroundStyle(GRASPColor.textSecondary).monospacedDigit()
                Spacer(minLength: 8)
                Button(selectedIds.count == shown.count ? "None" : "All") {
                    selectedIds = selectedIds.count == shown.count ? [] : Set(shown.map(\.id))
                }
                .buttonStyle(.plain).font(.graspUI(size: 12, weight: .semibold)).foregroundStyle(GRASPColor.textSecondary)
                actionsMenu
            } else {
                // One line when it fits; on a narrow screen the buttons drop under the pills.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { filterPills; Spacer(minLength: 8); barButtons }
                    VStack(alignment: .leading, spacing: 8) {
                        filterPills
                        HStack(spacing: 8) { Spacer(minLength: 0); barButtons }
                    }
                }
            }
        }
        .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(GRASPColor.canvas)
    }

    private var filterPills: some View {
        HStack(spacing: 8) {
            if !drafts.isEmpty {
                pill("All \(questions.count)", selected: filter == .all) { filter = .all }
                pill("To review \(drafts.count)", selected: filter == .review) { filter = .review }
            }
        }
    }

    private var barButtons: some View {
        HStack(spacing: 8) {
            if filter == .review, !drafts.isEmpty {
                Button("Approve all") { approveAll() }
                    .buttonStyle(GRASPQuietButton())
                    .lineLimit(1).fixedSize()
                    .help("Approves every draft that passes its checks. A draft that fails one stays here.")
            }
            if externalSelecting == nil {
                Button("Select") { selecting = true }
                    .buttonStyle(GRASPQuietButton())
                    .lineLimit(1).fixedSize()
                    .help("Pick several questions to move, copy, suspend or delete")
            }
        }
    }

    private var actionsMenu: some View {
        let chosen = questions.filter { selectedIds.contains($0.id) }
        return Menu {
            if chosen.contains(where: { $0.statusKind == .draft }) {
                Button { approveSelected(chosen) } label: { Label("Approve", systemImage: "checkmark.circle") }
            }
            if courseDecks.count > 1 {
                Button { pick = DeckPick(mode: .move, ids: Array(selectedIds)) } label: { Label("Move to deck…", systemImage: "arrow.right.circle") }
                Button { pick = DeckPick(mode: .copy, ids: Array(selectedIds)) } label: { Label("Copy to deck…", systemImage: "doc.on.doc") }
            }
            if chosen.contains(where: { $0.statusKind == .active }) {
                Button { store.setQuestionStatus(chosen.filter { $0.statusKind == .active }.map(\.id), to: .suspended) } label: {
                    Label("Suspend", systemImage: "pause.circle")
                }
            }
            if chosen.contains(where: { $0.statusKind == .suspended }) {
                Button { store.setQuestionStatus(chosen.filter { $0.statusKind == .suspended }.map(\.id), to: .active) } label: {
                    Label("Reactivate", systemImage: "play.circle")
                }
            }
            Button(role: .destructive) { pendingBulkDelete = true } label: { Label("Delete…", systemImage: "trash") }
        } label: {
            Text("Actions")
                .font(.graspUI(size: 13, weight: .semibold))
                .foregroundStyle(GRASPColor.textPrimary)
                .padding(.horizontal, 14).frame(height: 30)
                .overlay(Capsule().strokeBorder(GRASPColor.hairlineStrong))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .fixedSize()
        .disabled(selectedIds.isEmpty)
    }

    // MARK: Selecting, moving and copying

    private func toggle(_ id: String) {
        if selectedIds.contains(id) { selectedIds.remove(id) } else { selectedIds.insert(id) }
    }

    private func endSelecting() {
        selecting = false
        selectedIds = []
    }

    private func currentDeckIds(of ids: [String]) -> Set<String> {
        Set(questions.filter { ids.contains($0.id) }.map(\.deckId))
    }

    private func approveSelected(_ chosen: [TestQuestion]) {
        var reasons: [String: String] = [:]
        var approved = 0
        for question in chosen where question.statusKind == .draft {
            if QuestionBank.needsAnswerCheck(question) {
                reasons[question.id] = QuestionBank.checkReason(question)
                continue
            }
            if let why = store.approveQuestion(question.id) { reasons[question.id] = why } else { approved += 1 }
        }
        notApproved = reasons
        approveMessage = "Approved \(approved) question\(approved == 1 ? "" : "s")."
            + (reasons.isEmpty ? "" : " \(reasons.count) stayed under To review because \(reasons.count == 1 ? "it" : "they") failed a check.")
        selectedIds = Set(reasons.keys)
    }

    private func finishPick(_ pick: DeckPick, deck: Deck) {
        let noun = pick.ids.count == 1 ? "question" : "questions"
        switch pick.mode {
        case .move:
            let result = store.moveQuestions(pick.ids, toDeck: deck.id)
            approveMessage = result.map { "Moved \($0.changed) \(noun) to \(deck.name)." } ?? "That deck is gone."
        case .copy:
            let result = store.copyQuestions(pick.ids, toDeck: deck.id)
            approveMessage = result.map {
                "Copied \($0.changed) \(noun) to \(deck.name)."
                    + ($0.skippedRepeats > 0 ? " \($0.skippedRepeats) already there." : "")
            } ?? "That deck is gone."
        }
        endSelecting()
    }

    private func pill(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.graspUI(size: 13, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1).fixedSize()
                .foregroundStyle(selected ? GRASPColor.textPrimary : GRASPColor.textSecondary)
                .padding(.horizontal, 12).frame(height: 28)
                .background(selected ? GRASPColor.surfaceRaised : GRASPColor.inset, in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? GRASPColor.hairlineStrong : GRASPColor.hairline))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .graspTypeCap()
    }

    private func approve(_ question: TestQuestion) {
        if let why = store.approveQuestion(question.id) {
            // The reason sits on the row itself, the same as after Approve all.
            notApproved[question.id] = why
        } else {
            notApproved[question.id] = nil
        }
    }

    private func approveAll() {
        let result = store.approveAllQuestions(inDecks: deckIds)
        notApproved = Dictionary(uniqueKeysWithValues: result.skipped.map { ($0.id, $0.reason) })
        var text = "Approved \(result.approved) question\(result.approved == 1 ? "" : "s")."
        if !result.skipped.isEmpty {
            text += " \(result.skipped.count) stayed under To review because \(result.skipped.count == 1 ? "it" : "they") failed a check."
        }
        approveMessage = text
    }

    // MARK: Banners

    private func runBanner(_ run: AppStore.QuestionDraftRunResult) -> some View {
        let failed = run.failure != nil
        let outcome = run.outcome
        let text: String = run.failure ?? ("Wrote \(outcome.saved) draft question\(outcome.saved == 1 ? "" : "s"). They're under To review."
                                          + (outcome.wasCancelled ? " Stopped early." : ""))
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: failed ? "exclamationmark.triangle" : "checkmark.circle")
                    .foregroundStyle(failed ? GRASPColor.rejected : GRASPColor.success)
                Text(text)
                    .graspType(.body).foregroundStyle(GRASPColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button { store.lastQuestionDraftRun = nil } label: {
                    Image(systemName: "xmark").accessibilityLabel("Dismiss").font(.graspUI(size: 10, weight: .bold))
                }
                .buttonStyle(.plain).foregroundStyle(GRASPColor.textTertiary).help("Dismiss")
            }
            if let summary = outcome.droppedSummary {
                HStack(spacing: 8) {
                    Text(summary).graspType(.meta).foregroundStyle(GRASPColor.textSecondary)
                    Button("See why") { showingDrops = true }
                        .buttonStyle(.plain)
                        .font(.graspUI(size: 12, weight: .semibold))
                        .foregroundStyle(GRASPColor.textPrimary)
                        .underline()
                }
                .padding(.leading, 24)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(failed ? GRASPColor.rejectedSoft : GRASPColor.successSoft,
                    in: RoundedRectangle(cornerRadius: GRASPRadius.inner, style: .continuous))
    }

    private func notice(_ text: String, icon: String, tint: Color, dismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).graspType(.body).foregroundStyle(GRASPColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: dismiss) { Image(systemName: "xmark").font(.graspUI(size: 10, weight: .bold)) }
                .buttonStyle(.plain).foregroundStyle(GRASPColor.textTertiary).help("Dismiss")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(GRASPColor.surface, in: RoundedRectangle(cornerRadius: GRASPRadius.inner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: GRASPRadius.inner, style: .continuous).strokeBorder(GRASPColor.hairline))
    }

    private func load() {
        questions = store.savedQuestions(inDecks: deckIds)
        history = store.questionHistory(of: questions.map(\.id))
        states = store.questionStates(of: questions)
        noteTitles = store.noteTitles(forMaterials: Array(Set(questions.compactMap(\.materialId))))
        if let courseId { courseDecks = (try? store.decks(inCourse: courseId)) ?? [] }
        var loaded: [String: Data] = [:]
        for id in Set(questions.compactMap(\.imageId)) {
            if let data = photos[id] ?? store.questionImage(id)?.jpegData { loaded[id] = data }
        }
        photos = loaded
        var cropped: [String: Data] = [:]
        for question in questions {
            if let imageId = question.imageId, let data = loaded[imageId], let box = PhotoBox(encoded: question.imageCrop),
               let part = thumbs[question.id] ?? PhotoSupport.cropJPEG(data, to: box) { cropped[question.id] = part }
        }
        thumbs = cropped
        if drafts.isEmpty, filter == .review { filter = .all }
        hasLoaded = true
    }
}

/// Soft delete through the bank; the questions' test history stays.
enum CodeQuestionBankDeleter {
    @MainActor static func delete(_ id: String, store: AppStore) { store.deleteCodeQuestion(id) }
}

// MARK: - Dropped items

/// Every question the last run threw away, and why.
struct DroppedQuestionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let drops: [DraftDrop]

    /// A long list scrolls inside the sheet instead of growing past the
    /// window it opened over.
    private var sheetHeight: CGFloat? {
        #if os(macOS)
        let parent = NSApp.mainWindow?.contentLayoutRect.height ?? 820
        return min(640, max(360, parent - 40))
        #else
        return nil
        #endif
    }

    var body: some View {
        GRASPSheet(eyebrow: "Questions", title: "What was dropped",
                   message: "These were not kept. Each failed a check, repeated a question you already have, or needs something from you.",
                   icon: "tray", width: 520, height: sheetHeight) {
            #if os(macOS)
            ScrollView { dropList }
            #else
            dropList
            #endif
        } footer: {
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
    }

    private var dropList: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(drops) { drop in
                VStack(alignment: .leading, spacing: 4) {
                    Text(drop.text).graspType(.body).foregroundStyle(GRASPColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(reasonLine(drop))
                        .graspType(.meta).foregroundStyle(GRASPColor.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .popupGroup(padding: 12)
            }
        }
    }

    private func reasonLine(_ drop: DraftDrop) -> String {
        let label = drop.reason.label(1)
        return label.prefix(1).uppercased() + label.dropFirst() + ". " + drop.detail
    }
}

// MARK: - Empty state

private struct QuestionsEmptyState: View {
    let onWrite: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "list.bullet.clipboard")
                .font(.graspUI(size: 26))
                .foregroundStyle(GRASPColor.textTertiary)
            Text("Cards are for remembering. Questions are for practicing like the exam.")
                .graspType(.body)
                .foregroundStyle(GRASPColor.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 360)
            Button("Write a question", action: onWrite)
                .buttonStyle(GRASPQuietButton())
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 56)
    }
}

// MARK: - Row

private struct QuestionRow: View {
    let question: TestQuestion
    let history: QuestionHistory?
    /// Where the question stands on the understanding meter, the same
    /// three steps as a card.
    var state: UnderstandingState? = nil
    let noteTitle: String?
    var notApprovedReason: String? = nil
    /// The photo this question was read from, when this device has it.
    var photo: Data? = nil
    /// The thumbnail is one question's part of the page, wider than tall.
    var photoIsCrop = false
    var onOpenPhoto: () -> Void = {}
    var selecting = false
    var isSelected = false
    var onToggle: () -> Void = {}
    let onEdit: () -> Void
    let onApprove: () -> Void
    let onSetStatus: (QuestionStatus) -> Void
    var onMove: () -> Void = {}
    var onCopy: () -> Void = {}
    let onDelete: () -> Void

    private var canEdit: Bool { UserQuestionInput(question) != nil || CodeQuestionDraft(question) != nil }
    /// Narrower on the iPhone, where the text needs the room.
    private static func thumbWidth(crop: Bool) -> CGFloat {
        #if os(iOS)
        return crop ? 64 : 46
        #else
        return crop ? 92 : 46
        #endif
    }

    private var isSuspended: Bool { question.statusKind == .suspended }
    private var isDraft: Bool { question.statusKind == .draft }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if selecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.graspUI(size: 18))
                    .foregroundStyle(isSelected ? GRASPColor.textPrimary : GRASPColor.textTertiary)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
            }
            if let photo {
                Button(action: onOpenPhoto) {
                    DataImage(data: photo, contentMode: photoIsCrop ? .fit : .fill)
                        .frame(width: Self.thumbWidth(crop: photoIsCrop), height: photoIsCrop ? 50 : 60)
                        .background(GRASPColor.inset)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(GRASPColor.hairlineStrong))
                }
                .buttonStyle(.plain)
                .help("See the photo this was read from")
                .accessibilityLabel("Photo this question was read from")
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(question.listText.isEmpty ? "(No text)" : question.listText)
                    .font(.graspUI(size: 14, weight: .medium))
                    .foregroundStyle(isSuspended ? GRASPColor.textTertiary : GRASPColor.textPrimary)
                    // A draft is read in full before it is approved.
                    .lineLimit(isDraft ? nil : 2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                // The same two lines for every row, at any width: where it
                // came from and what kind it is, then how it did lately (a
                // draft shows the note it was written from instead).
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        SourceBadge(source: question.sourceKind)
                        Text(question.summaryLine)
                            .font(.graspUI(size: 12))
                            .foregroundStyle(GRASPColor.textTertiary)
                            .lineLimit(1)
                    }
                    if isDraft, QuestionBank.needsAnswerCheck(question) {
                        Label(QuestionBank.checkLabel(question) ?? "Check it", systemImage: "exclamationmark.circle")
                            .font(.graspUI(size: 12, weight: .medium))
                            .foregroundStyle(GRASPColor.textSecondary)
                            .help("Check this against its photo before you approve it")
                    }
                    if isDraft, let notApprovedReason {
                        Label("Not approved. " + notApprovedReason, systemImage: "exclamationmark.circle")
                            .font(.graspUI(size: 12, weight: .medium))
                            .foregroundStyle(GRASPColor.rejected)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    #if os(iOS)
                    if isDraft, !selecting {
                        Button("Approve", action: onApprove)
                            .buttonStyle(GRASPQuietButton())
                            .lineLimit(1).fixedSize()
                    }
                    #endif
                    HStack(spacing: 8) {
                        if isDraft {
                            Text(noteTitle.map { "From \($0)" } ?? "Draft")
                                .font(.graspUI(size: 12))
                                .foregroundStyle(GRASPColor.textTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            if let state {
                                PipMeter(state: state, isSuspended: isSuspended)
                            }
                            Text(history?.line ?? "Not asked yet")
                                .font(.graspUI(size: 12))
                                .foregroundStyle(GRASPColor.textTertiary)
                                .monospacedDigit()
                        }
                        if isSuspended {
                            Label("Suspended", systemImage: "pause.circle")
                                .font(.graspUI(size: 12, weight: .medium))
                                .foregroundStyle(GRASPColor.rejected)
                        }
                    }
                }
            }
            Spacer(minLength: 4)
            if !selecting {
                #if os(macOS)
                if isDraft {
                    Button("Approve", action: onApprove)
                        .buttonStyle(GRASPQuietButton())
                        .help("Approve this question so tests can ask it")
                }
                #endif
                QuestionRowMenu(
                    canEdit: canEdit, isSuspended: isSuspended, isDraft: isDraft, onEdit: onEdit, onApprove: onApprove,
                    onSuspend: { onSetStatus(.suspended) }, onReactivate: { onSetStatus(.active) },
                    onMove: onMove, onCopy: onCopy, onDelete: onDelete
                )
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onTapGesture { if selecting { onToggle() } }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selecting && isSelected ? .isSelected : [])
        .accessibilityActions {
            if selecting { Button(isSelected ? "Deselect" : "Select", action: onToggle) }
        }
    }
}

private extension TestQuestion {
    /// The question as the list shows it. Code questions often share one
    /// prompt, so they add what tells them apart: what the program prints,
    /// or the first line of its code.
    var listText: String {
        guard let code = question else { return promptText }
        let one: (String) -> String = { $0.split(whereSeparator: \.isNewline).prefix(2).joined(separator: " ") }
        // Many prompts already end with what the program prints.
        if code.kind == .codeBlanks, let out = code.expectedOutput, !out.isEmpty {
            return code.prompt.contains(one(out)) || code.prompt.contains(out) ? code.prompt : code.prompt + " " + one(out)
        }
        let skip = ["#include", "using namespace", "int main", "{", "}"]
        let first = code.code.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .first { line in !line.isEmpty && !skip.contains { line.hasPrefix($0) } }
        return first.map { code.prompt + " " + $0 } ?? code.prompt
    }

    /// "Multiple choice", "Fill in the blanks · C++": the kind, in words.
    /// A concepts question needs no subject beside its kind.
    var summaryLine: String {
        if let code = question { return "\(code.kind.label) · \(code.language.label)" }
        if let problem {
            return problem.subject == .concepts ? problem.kind.label : "\(problem.kind.label) · \(problem.subject.label)"
        }
        return kind
    }
}

/// Where a question came from. The sparkle means AI, and only AI.
struct SourceBadge: View {
    let source: QuestionSource

    var body: some View {
        HStack(spacing: 4) {
            if source == .ai {
                AIGlyph.image
                    .font(.graspUI(size: 9, weight: .semibold))
                    .foregroundStyle(GRASPColor.accent)
            }
            Text(source.label)
                .lineLimit(1).fixedSize()
                .font(.graspUI(size: 11, weight: .semibold))
                .foregroundStyle(GRASPColor.textSecondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(GRASPColor.inset, in: Capsule())
        .overlay(Capsule().strokeBorder(GRASPColor.hairline, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Source: \(source.label)")
    }
}

private struct QuestionRowMenu: View {
    let canEdit: Bool
    let isSuspended: Bool
    let isDraft: Bool
    let onEdit: () -> Void
    let onApprove: () -> Void
    let onSuspend: () -> Void
    let onReactivate: () -> Void
    var onMove: () -> Void = {}
    var onCopy: () -> Void = {}
    let onDelete: () -> Void

    var body: some View {
        #if os(macOS)
        IconMenu(help: "Question actions") {
            var items: [PillMenuItem] = []
            if isDraft { items.append(.action("Approve", systemImage: "checkmark.circle") { onApprove() }) }
            if canEdit { items.append(.action("Edit…", systemImage: "pencil") { onEdit() }) }
            if !isDraft {
                items.append(isSuspended
                    ? .action("Reactivate", systemImage: "play.circle") { onReactivate() }
                    : .action("Suspend", systemImage: "pause.circle",
                              help: "Keeps it, but it won't come up in tests") { onSuspend() })
            }
            items.append(.action("Move to deck…", systemImage: "arrow.right.circle") { onMove() })
            items.append(.action("Copy to deck…", systemImage: "doc.on.doc") { onCopy() })
            items.append(.divider)
            items.append(.action(isDraft ? "Delete" : "Delete…", systemImage: "trash", destructive: true) { onDelete() })
            return items
        }
        #else
        Menu {
            if isDraft { Button { onApprove() } label: { Label("Approve", systemImage: "checkmark.circle") } }
            if canEdit { Button { onEdit() } label: { Label("Edit", systemImage: "pencil") } }
            if !isDraft {
                if isSuspended {
                    Button { onReactivate() } label: { Label("Reactivate", systemImage: "play.circle") }
                } else {
                    Button { onSuspend() } label: { Label("Suspend", systemImage: "pause.circle") }
                }
            }
            Button { onMove() } label: { Label("Move to deck", systemImage: "arrow.right.circle") }
            Button { onCopy() } label: { Label("Copy to deck", systemImage: "doc.on.doc") }
            Button(role: .destructive) { onDelete() } label: { Label("Delete", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis")
                .font(.graspUI(size: 13, weight: .bold))
                .foregroundStyle(GRASPColor.textSecondary)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Question actions")
        #endif
    }
}


// MARK: - Moving and copying

enum DeckPickMode { case move, copy }

struct DeckPick: Identifiable {
    let id = UUID()
    let mode: DeckPickMode
    let ids: [String]
}

/// Which deck to move or copy questions to, within the same course.
struct QuestionDeckPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let mode: DeckPickMode
    let count: Int
    let decks: [Deck]
    /// Decks that make no sense to pick (the one a moved question is already in).
    let excluding: Set<String>
    let onPick: (Deck) -> Void

    private var choices: [Deck] { decks.filter { !excluding.contains($0.id) } }

    var body: some View {
        GRASPSheet(
            eyebrow: "Questions",
            title: mode == .move ? "Move to Deck" : "Copy to Deck",
            message: mode == .move
                ? "\(count) question\(count == 1 ? "" : "s") will move, keeping their history."
                : "\(count) question\(count == 1 ? "" : "s") will be copied. The copies start with no history.",
            icon: mode == .move ? "arrow.right.circle" : "doc.on.doc", width: 420
        ) {
            if choices.isEmpty {
                Text("There is no other deck in this course.")
                    .graspType(.body).foregroundStyle(GRASPColor.textSecondary)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                    ForEach(choices) { deck in
                        Button {
                            onPick(deck)
                            dismiss()
                        } label: {
                            HStack {
                                Text(deck.name).graspType(.body).foregroundStyle(GRASPColor.textPrimary)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right").font(.graspUI(size: 11, weight: .semibold))
                                    .foregroundStyle(GRASPColor.textTertiary)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 11)
                            .background(GRASPColor.inset, in: RoundedRectangle(cornerRadius: GRASPRadius.inner, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    }
                }
                .frame(maxHeight: 360)
            }
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }
        }
    }
}


struct ViewedPhoto: Identifiable {
    let id = UUID()
    let data: Data
    let box: PhotoBox?
}

/// The photo a question was read from, the whole page with the question framed.
struct QuestionPhotoSheet: View {
    @Environment(\.dismiss) private var dismiss
    let data: Data
    var box: PhotoBox?

    var body: some View {
        GRASPSheet(eyebrow: "Question", title: "Photo", icon: "camera", width: 520) {
            ScrollView {
                MarkedPhoto(data: data, box: box)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: GRASPRadius.inner, style: .continuous))
            }
            .frame(maxHeight: 520)
        } footer: {
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
    }
}
