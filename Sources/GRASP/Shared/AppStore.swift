import Foundation
import Observation
import EventKit
import GRASPCore
import GRDB

/// The app's single source of truth for everything the UI reads. Owns the
/// database and the scanner, and re-reads from GRDB after any write rather
/// than mutating view state by hand -- the store is small enough (a few
/// thousand rows) that a full reload per action is simpler than incremental
/// diffing and cheap enough not to matter.
@MainActor
@Observable
final class AppStore {
    private(set) var database: GRASPDatabase
    private let scanner: VaultScanner

    private(set) var semesters: [Semester] = []
    private(set) var coursesBySemester: [String?: [Course]] = [:]
    private(set) var deckCounts: [String: (cardCount: Int, dueCount: Int)] = [:]
    /// Each deck's cards by understanding stage, for the coloured bar on
    /// its row. Recomputed with `deckCounts`.
    private(set) var deckUnderstanding: [String: DeckUnderstanding.Distribution] = [:]
    /// Which courses have at least one live deck -- computed for free from
    /// the same `decks` fetch `reload()` already does for `deckCounts`, so
    /// the layout can tell "no deck selected yet" apart from "this course
    /// structurally has none" without a second query.
    private(set) var coursesWithDecks: Set<String> = []
    /// Hidden from every normal view (`coursesBySemester` already excludes
    /// them at the query level) but not gone -- Settings' "Archived
    /// Courses" list is the one place they're still visible and
    /// reversible, since there's otherwise no way back to a course once
    /// it's archived from the sidebar or dashboard.
    private(set) var archivedCourses: [Course] = []
    /// Vault folders `scan(vaultRoot:)` must never walk into or turn back
    /// into a course -- see `ExcludedFolder`. Settings' "Excluded Folders"
    /// list is where these are surfaced and reversed.
    private(set) var excludedFolders: [String] = []

    /// Bumped at the end of every `reload()`. A view watching for change
    /// needs this rather than a proxy like `deckCounts.count` -- a deck
    /// rename or a card moving between decks changes no counts at all, so
    /// that proxy misses exactly the mutations this batch of features
    /// introduces.
    private(set) var revision = 0
    /// Full-size study sheets (flashcards, Learn, Test) currently open. The
    /// Mac window dims the page behind them while this is above zero.
    var presentedStudySheets = 0


    /// Parsed and laid-out diagrams, keyed on material id plus the
    /// overview's `generatedAt` (see `DeckOverviewReader`). Not observed:
    /// it's a memo, and filling it must never invalidate a view that is in
    /// the middle of reading from it.

    var vaultPath: String {
        didSet { UserDefaults.standard.set(vaultPath, forKey: Self.vaultPathKey(for: profile)) }
    }

    /// How the notes folder is read: a vault laid out under `College`, any ordinary folder
    /// (each folder inside is a course), or whichever of the two the folder looks like.
    enum NotesLayout: String, CaseIterable, Identifiable {
        case automatic, vault, folders, none
        var id: String { rawValue }
        var title: String {
            switch self {
            case .automatic: return "Automatic"
            case .vault: return "Obsidian vault"
            case .folders: return "Any folder"
            case .none: return "None"
            }
        }
    }

    var notesLayout: NotesLayout {
        didSet { UserDefaults.standard.set(notesLayout.rawValue, forKey: "notesLayout.\(profile.id)") }
    }

    /// The term a plain folder's new courses are filed under ("Fall 2026"); empty for none.
    var notesTimeframe: String {
        didSet { UserDefaults.standard.set(notesTimeframe, forKey: "notesTimeframe.\(profile.id)") }
    }

    /// Global, per-profile: when on, `startTest` mixes a few ephemeral,
    /// AI-generated written questions in alongside a test's real cards.
    /// Defaults off -- a new AI-mixing behavior shouldn't silently turn on
    /// for existing users.
    var isAITestQuestionsEnabled: Bool {
        didSet { UserDefaults.standard.set(isAITestQuestionsEnabled, forKey: Self.aiTestQuestionsKey(for: profile)) }
    }

    /// Test setup's two sources, per profile and kept on this device.
    /// "Quiz me on flashcards" (default on) and "Include questions": the
    /// questions saved on each deck's Questions tab. A profile that had
    /// "Include AI-written questions" on gets both on (see `init`).
    var isFlashcardQuizEnabled: Bool {
        didSet { UserDefaults.standard.set(isFlashcardQuizEnabled, forKey: Self.flashcardQuizKey(for: profile)) }
    }
    var isSavedQuestionsEnabled: Bool {
        didSet { UserDefaults.standard.set(isSavedQuestionsEnabled, forKey: Self.savedQuestionsKey(for: profile)) }
    }

    private(set) var lastImportSummary: ImportSummary?
    private(set) var isImporting = false
    private(set) var importError: String?

    /// Populated automatically after every import/rescan (`runImport`,
    /// `importFiles`) by a vault-wide duplicate scan -- continuous, not
    /// something you have to remember to trigger by hand in Settings. The
    /// UI (`ContentView`) presents the same `DuplicateReviewSheet` as the
    /// manual scan whenever this is non-empty, then clears it via
    /// `clearPendingDuplicates()` so it doesn't reappear until the next
    /// import actually changes something.
    private(set) var pendingDuplicateGroups: [DuplicateGroup] = []

    func clearPendingDuplicates() {
        markDuplicateGroupsSeen(pendingDuplicateGroups)
        pendingDuplicateGroups = []
    }

    /// Offers the review sheet only when the import turned up a group the
    /// student hasn't already been shown. It used to reappear after every
    /// import with the same groups -- including ones deliberately kept.
    private func scanForDuplicatesAfterImport() {
        let groups = (try? duplicateGroupsAcrossAllCourses()) ?? []
        let seen = Set(UserDefaults.standard.stringArray(forKey: seenDuplicatesKey) ?? [])
        let fresh = groups.filter { !seen.contains(Self.signature(of: $0)) }
        pendingDuplicateGroups = fresh.isEmpty ? [] : groups
    }

    /// Records the groups on screen as seen, whatever was decided about them.
    func markDuplicateGroupsSeen(_ groups: [DuplicateGroup]) {
        var seen = Set(UserDefaults.standard.stringArray(forKey: seenDuplicatesKey) ?? [])
        seen.formUnion(groups.map(Self.signature))
        UserDefaults.standard.set(Array(seen), forKey: seenDuplicatesKey)
    }

    private var seenDuplicatesKey: String { "seenDuplicateGroups.\(profile.id)" }

    private static func signature(of group: DuplicateGroup) -> String {
        group.cards.map(\.id).sorted().joined(separator: ",")
    }

    /// Human-readable name of whichever generator `CardGenerators.select()`
    /// last resolved to, refreshed on demand (Settings, and before a
    /// refine action) rather than kept continuously up to date -- Ollama
    /// starting or stopping between checks is expected and fine to miss
    /// until the next check.
    private(set) var generatorStatus = "Checking..."
    private(set) var isGeneratorAvailable = false

    /// The Ollama server specifically, distinct from `generatorStatus`
    /// above (which answers "which generator will actually be used" --
    /// Ollama, Apple's on-device model, or none). Settings' "Ollama Local
    /// Server" section needs the narrower fact: is the server itself
    /// reachable right now, and what does it have pulled, so it can offer
    /// a setup path when the answer is no regardless of what
    /// `CardGenerators.select()` fell back to.
    struct OllamaStatus: Sendable, Equatable {
        var isRunning = false
        var models: [String] = []
    }
    private(set) var ollamaStatus = OllamaStatus()
    private(set) var isCheckingOllama = false

    /// Every check here keeps its own short, hard timeout (see
    /// `OllamaGenerator`), so this never blocks Settings from rendering
    /// even when nothing is listening on the port at all.
    func refreshOllamaStatus() async {
        isCheckingOllama = true
        let generator = OllamaGenerator()
        let isRunning = await generator.isAvailable
        let models = isRunning ? await generator.installedModels() : []
        ollamaStatus = OllamaStatus(isRunning: isRunning, models: models)
        isCheckingOllama = false
    }

    let profile: Profile
    /// Set when the profile's database couldn't be opened and the app is
    /// running on a throwaway in-memory one instead.
    let databaseOpenError: String?

    /// Sync with the profile's account, when it has one. Set at the end of
    /// `init` because it calls back into the store.
    private(set) var sync: SyncController!

    /// This profile's own preferences, which every `@AppStorage` under the
    /// profile's window reads (see `GRASPApp`). They used to live in the
    /// shared defaults, so one person's daily goal, focus timer and sort
    /// order were everyone's.
    let preferences: UserDefaults

    /// The first-run tutorial. It only navigates and highlights; the one thing
    /// it saves is its own "seen" flag, in `preferences`.
    let tutorial: TutorialFlow

    private static let perProfilePreferenceKeys = [
        "dailyCardGoal", "focusWorkMinutes", "focusBreakMinutes", "focusCardTarget",
        "deckSortOption", "cardSortOption", "deckListCollapsed",
    ]

    private static func preferences(for profile: Profile) -> UserDefaults {
        guard profile.id != Profile.previewID,
              let suite = UserDefaults(suiteName: "com.tyvillan.grasp.profile.\(profile.id)")
        else { return .standard }
        // Once: a profile that was already in use keeps the settings it had
        // when they were shared. A brand-new profile starts from defaults.
        if !suite.bool(forKey: "migratedSharedPreferences") {
            let shared = UserDefaults.standard
            if shared.object(forKey: vaultPathKey(for: profile)) != nil {
                for key in perProfilePreferenceKeys {
                    if let value = shared.object(forKey: key) { suite.set(value, forKey: key) }
                }
            }
            suite.set(true, forKey: "migratedSharedPreferences")
        }
        return suite
    }

    private static let vaultPathKey = "vaultPath"

    /// Per-profile UserDefaults key so switching profiles doesn't leak
    /// one person's vault path into another's settings.
    private static func vaultPathKey(for profile: Profile) -> String { "\(vaultPathKey).\(profile.id)" }

    private static let flashcardQuizKey = "testFlashcardsEnabled"
    private static func flashcardQuizKey(for profile: Profile) -> String { "\(flashcardQuizKey).\(profile.id)" }
    private static let savedQuestionsKey = "testQuestionsEnabled"
    private static func savedQuestionsKey(for profile: Profile) -> String { "\(savedQuestionsKey).\(profile.id)" }

    private static let aiTestQuestionsKey = "aiTestQuestionsEnabled"
    private static func aiTestQuestionsKey(for profile: Profile) -> String { "\(aiTestQuestionsKey).\(profile.id)" }

    /// - Parameter profile: whose database this store opens. `.preview`
    ///   (an ephemeral in-memory profile) is used by SwiftUI previews and
    ///   the design-time default; real launches always pass a profile the
    ///   user picked or that migration produced.
    init(profile: Profile) {
        self.profile = profile
        let db: GRASPDatabase
        var openError: String?
        if profile.id == Profile.previewID {
            db = try! GRASPDatabase.inMemory()
        } else {
            let support = (try? GRASPDatabase.supportDirectory()) ?? FileManager.default.temporaryDirectory
            do {
                db = try GRASPDatabase(path: profile.databaseURL(supportDirectory: support))
            } catch {
                // Still falls back so the app can open at all, but says so:
                // silently studying into a scratch database meant every
                // import and review was thrown away on quit.
                db = try! GRASPDatabase.inMemory()
                openError = "GRASP couldn't open this profile's library. "
                    + "Nothing you do now will be saved. Quit and reopen, or switch profiles."
            }
        }
        self.database = db
        self.databaseOpenError = openError
        self.preferences = Self.preferences(for: profile)
        #if os(macOS)
        self.tutorial = TutorialFlow(seen: TutorialSeenStore(defaults: self.preferences), platform: .mac)
        #else
        self.tutorial = TutorialFlow(seen: TutorialSeenStore(defaults: self.preferences), platform: .phone)
        #endif
        self.scanner = VaultScanner(database: db)
        // A new profile starts with no vault. Defaulting to this Mac owner's
        // vault meant a second person's first Import pulled the owner's
        // notes into their profile -- the mixing profiles exist to prevent.
        self.vaultPath = UserDefaults.standard.string(forKey: Self.vaultPathKey(for: profile)) ?? ""
        self.notesLayout = NotesLayout(rawValue: UserDefaults.standard.string(forKey: "notesLayout.\(profile.id)") ?? "") ?? .automatic
        self.notesTimeframe = UserDefaults.standard.string(forKey: "notesTimeframe.\(profile.id)") ?? ""
        let oldAIToggle = UserDefaults.standard.bool(forKey: Self.aiTestQuestionsKey(for: profile))
        self.isAITestQuestionsEnabled = oldAIToggle
        // The two switches are new. Until one has been set, it reads from
        // what the old toggle did: flashcards were always on; saved
        // questions were mixed in only when the old toggle was on.
        let defaults = UserDefaults.standard
        self.isFlashcardQuizEnabled = defaults.object(forKey: Self.flashcardQuizKey(for: profile)) as? Bool ?? true
        self.isSavedQuestionsEnabled = defaults.object(forKey: Self.savedQuestionsKey(for: profile)) as? Bool ?? oldAIToggle
        // The same guide imported twice (e.g. from the Desktop and again from
        // the vault) is one guide.
        _ = try? db.queue.write { try StudyGuideActions.mergeDuplicateGuides(db: $0) }
        reload()
        sync = SyncController(database: db, profile: profile) { [weak self] in self?.reload() }
        sync.start()
        observeCloudUsage()
        Task { await refreshGeneratorStatus() }
    }

    func refreshGeneratorStatus() async {
        let generator = await CardGenerators.select()
        isGeneratorAvailable = !(generator is NoGenerator)
        #if DEBUG
        // Screenshots only: `GRASP_STUB_NO_MODEL=1` shows the no-model wording.
        if StubHooks.enabled("GRASP_STUB_NO_MODEL") { isGeneratorAvailable = false }
        #endif
        let keyState = AIKeyStore.state()
        hasCloudKey = keyState == .ready
        cloudKeyProblem = Self.describe(keyState)
        var status: String
        switch generator {
        case let cloud as CloudGenerator:
            status = "Gemini (\(cloud.modelName))"
            if let local = cloud.localModelName { status += ", falling back to \(local)" }
        case let automatic as FallbackGenerator:
            status = "Gemini (\(automatic.cloud.modelName)), falling back to Apple's on-device model"
        case let ollama as OllamaGenerator:
            status = "Ollama (\(ollama.modelName))"
            if aiMode == .automatic && !hasCloudKey { status += ". Add a Gemini key to use the cloud" }
        case is NoGenerator:
            status = aiMode == .cloud && !hasCloudKey
                ? "None. Add a Gemini API key to use the cloud"
                : "None. Cards come from the parser only"
        default:
            status = "Apple on-device model"
        }
        if aiMode.usesCloud, hasCloudKey, CloudUsage.shared.pausedUntil != nil {
            status += aiMode == .automatic
                ? " (cloud limit reached; local until midnight Pacific)"
                : " (cloud limit reached until midnight Pacific)"
        }
        generatorStatus = status
    }

    // MARK: - AI settings

    /// Mirrors `AIPreferences.mode`, which is machine-wide, so the AI tab
    /// and every status line update together.
    private(set) var aiMode: AIMode = AIPreferences.mode
    private(set) var hasCloudKey = false
    /// Set when a key is stored but unusable, so Settings can say why.
    private(set) var cloudKeyProblem: String?

    private static func describe(_ state: AIKeyStore.KeyState) -> String? {
        switch state {
        case .missing, .ready:
            return nil
        case .empty:
            return "A Gemini key entry exists in your Keychain, but it's empty. Paste your key below to replace it."
        case .unreadable(let code):
            return "A Gemini key is saved, but macOS wouldn't let GRASP read it (error \(code)). "
                + "Paste your key below to save it again, and choose Always Allow if macOS asks."
        }
    }
    private(set) var cloudCheck: CloudGenerator.ConnectionCheck?
    private(set) var isCheckingCloud = false
    /// The text models the key can use, best first; empty until checked.
    private(set) var cloudModels: [String] = []
    /// Bumped whenever `CloudUsage` changes, so views reading it redraw.
    private(set) var cloudUsageRevision = 0
    @ObservationIgnored private var cloudUsageObserver: NSObjectProtocol?

    func setAIMode(_ mode: AIMode) {
        AIPreferences.mode = mode
        aiMode = mode
        Task { await refreshGeneratorStatus() }
    }

    /// Stores the key and checks it at once, so a typo shows up here
    /// rather than as a silent failure in the middle of a job.
    func saveCloudKey(_ pasted: String) async {
        let (key, problem) = AIKeyStore.sanitize(pasted)
        if let problem {
            cloudKeyProblem = problem
            return
        }
        guard AIKeyStore.save(key) else {
            cloudKeyProblem = "macOS wouldn't let GRASP save the key to your Keychain."
            return
        }
        cloudKeyProblem = nil
        CloudUsage.shared.recordTransportError(nil)
        CloudUsage.shared.clearPause()
        cloudCheck = nil
        await testCloudConnection()
    }

    func removeCloudKey() async {
        AIKeyStore.delete()
        cloudCheck = nil
        cloudModels = []
        await refreshGeneratorStatus()
    }

    func testCloudConnection() async {
        guard let key = AIKeyStore.read() else {
            cloudCheck = .badKey
            await refreshGeneratorStatus()
            return
        }
        isCheckingCloud = true
        let report = await CloudGenerator.check(apiKey: key)
        cloudCheck = report.status
        if !report.models.isEmpty {
            cloudModels = report.models
            AIPreferences.cachedCloudModels = report.models
            if let best = report.models.first { AIPreferences.bestKnownCloudModel = best }
        }
        isCheckingCloud = false
        await refreshGeneratorStatus()
    }

    func setCloudModel(_ model: String) {
        AIPreferences.cloudModel = model
        Task { await refreshGeneratorStatus() }
    }

    private func observeCloudUsage() {
        cloudUsageObserver = NotificationCenter.default.addObserver(
            forName: CloudUsage.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cloudUsageRevision += 1 }
        }
    }

    // MARK: - AI card actions
    //
    // GRASPCore's `CardAI` does the work, shared with Windows; the store
    // picks the generator and reloads afterwards.

    typealias ContextCheckEntry = CardAI.ContextCheckEntry
    typealias ContextCheckSummary = CardAI.ContextCheckSummary
    typealias RefineDeckSummary = CardAI.RefineDeckSummary
    typealias CardRefineOutcome = CardAI.CardRefineOutcome

    /// Rewords every draft in a deck, note by note. Returns how many changed;
    /// 0 is the expected outcome when no model is available.
    func refineDraftCards(inDeck deckId: String) async -> Int {
        await refineDraftCards(inDecks: [deckId])
    }

    func refineDraftCards(inDecks deckIds: [String]) async -> Int {
        let count = await CardAI.refineDraftCards(inDecks: deckIds, using: await CardGenerators.select(),
                                                  database: database)
        reload()
        return count
    }

    /// The draft-time context check: every still-unapproved card in scope,
    /// checked against its note before it's ever approved.
    func verifyCardContext(inDecks deckIds: [String]) async -> ContextCheckSummary {
        let drafts = await CardAI.draftCards(inDecks: deckIds, database: database)
        let summary = await CardAI.verifyContext(of: drafts, using: await CardGenerators.select(), database: database)
        reload()
        return summary
    }

    /// The one-time sweep: every live card in the library, approved or not,
    /// checked against its own note.
    func sweepAllCardsForContext() async -> ContextCheckSummary {
        let summary = await CardAI.sweepAllCards(using: await CardGenerators.select(), database: database)
        reload()
        return summary
    }

    /// The same check on the chosen courses only.
    func sweepCardsForContext(inCourses courseIds: Set<String>) async -> ContextCheckSummary {
        let summary = await CardAI.sweepCards(inCourses: courseIds, using: await CardGenerators.select(), database: database)
        reload()
        return summary
    }

    /// How many cards each course has, and how many the off-topic check would look at.
    func courseCardCounts() async -> (all: [String: Int], unchecked: [String: Int]) {
        (await CardAI.cardCountsByCourse(database: database), await CardAI.cardCountsByCourse(unchecked: true, database: database))
    }

    /// "Refine Deck with AI": the context check on every draft first (which
    /// removes or rewrites what isn't a real definition), then wording
    /// cleanup on what survives -- in that order, so an off-topic card isn't
    /// just polished.
    func refineDeckWithAI(inDecks deckIds: [String], includeApproved: Bool = false) async -> RefineDeckSummary {
        let summary = await CardAI.refineDeck(inDecks: deckIds, includeApproved: includeApproved, using: await CardGenerators.select(),
                                              database: database)
        reload()
        return summary
    }

    /// "Refine with AI" on one card, draft or approved: the same two passes.
    @discardableResult
    func refineCard(_ cardId: String) async -> CardRefineOutcome {
        let outcome = await CardAI.refineCard(cardId, using: await CardGenerators.select(), database: database)
        reload()
        return outcome
    }

    /// New draft cards, marked AI-generated, for what a note implies but its
    /// cards miss -- grounded in that note's own text.
    func generateAdditionalCards(
        inDecks deckIds: [String], maxPerNote: Int = CardAI.defaultMaxGeneratedPerNote, topic: String? = nil
    ) async -> Int {
        let count = await CardAI.generateAdditionalCards(
            inDecks: deckIds, maxPerNote: maxPerNote, topic: topic,
            using: await CardGenerators.select(), database: database
        )
        reload()
        return count
    }

    /// `generateAdditionalCards`, but saying why it came back empty: nothing
    /// to add, or what went wrong.
    func addCards(
        inDecks deckIds: [String], maxPerNote: Int = CardAI.defaultMaxGeneratedPerNote, topic: String? = nil
    ) async -> CardAI.AdditionalCardsOutcome {
        let outcome = await CardAI.generateAdditionalCardsOutcome(
            inDecks: deckIds, maxPerNote: maxPerNote, topic: topic,
            using: await CardGenerators.select(), database: database
        )
        reload()
        return outcome
    }

    /// What to tell the student when `addCards` failed.
    static func message(for failure: CardAI.AdditionalCardsFailure) -> String {
        switch failure {
        case .generatorUnavailable:
            return "No AI model is reachable. Check Settings → AI, then retry."
        case .readFailed:
            return "GRASP couldn't read this deck's cards. Try again."
        case .noSourceNotes:
            return "None of these cards came from a note, so there is nothing to write new cards from."
        case .modelGaveNoAnswer(let reason):
            // A cloud failure already says what happened and what to do.
            if CloudFailureText.isOwn(reason) { return reason }
            return "The AI model didn't give a usable answer. \(reason) Try again, or check Settings → AI."
        case .writeFailed(let created, _):
            return (created > 0 ? "Stopped after \(created) card\(created == 1 ? "" : "s"). " : "")
                + "Couldn't save the cards. Try again, and restart GRASP if it keeps happening."
        }
    }

    /// Drafts from a course's own notes into one deck -- for a deck with no
    /// cards yet, which `generateAdditionalCards` has nothing to read from.
    /// Throws for anything that went wrong; `.generated(created: 0, ...)`
    /// only ever means the model found nothing to add.
    func generateCards(
        fromCourse courseId: String, intoDeck deckId: String,
        maxPerNote: Int = CardAI.defaultMaxGeneratedPerNote, topic: String? = nil,
        onlyMaterialIds: Set<String>? = nil
    ) async throws -> CardAI.CourseGenerationOutcome {
        defer { reload() }
        return try await CardAI.generateCards(
            fromCourse: courseId, intoDeck: deckId, maxPerNote: maxPerNote, topic: topic,
            onlyMaterialIds: onlyMaterialIds,
            using: await CardGenerators.select(), database: database
        )
    }

    /// Cards and due cards per deck, in one grouped query. Suspended cards
    /// are not counted; drafts are.
    /// One grouped query: active, non-deleted cards by deck and learn level.
    nonisolated static func deckDistributions(_ db: Database) throws -> [String: DeckUnderstanding.Distribution] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT deckCard.deckId AS deckId, COALESCE(learnState.level, 0) AS level, COUNT(DISTINCT card.id) AS n
            FROM card
            JOIN deckCard ON deckCard.cardId = card.id
            LEFT JOIN learnState ON learnState.cardId = card.id
            WHERE card.deletedAt IS NULL AND card.status = 'active'
            GROUP BY deckCard.deckId, COALESCE(learnState.level, 0)
            """)
        var result: [String: DeckUnderstanding.Distribution] = [:]
        for row in rows {
            let id: String = row["deckId"], level: Int = row["level"], n: Int = row["n"]
            var d = result[id] ?? DeckUnderstanding.Distribution()
            switch LearnEngine.Level(rawValue: level) ?? .new {
            case .new: d.notAsked += n
            case .recognition: d.recognition += n
            case .recall: d.recall += n
            case .mastered: d.solid += n
            case .familiar: d.selfRated += n
            }
            result[id] = d
        }
        return result
    }

    nonisolated static func deckCounts(for decks: [Deck], _ db: Database) throws -> [String: (cardCount: Int, dueCount: Int)] {
        var counts = Dictionary(uniqueKeysWithValues: decks.map { ($0.id, (0, 0)) })
        let rows = try Row.fetchAll(db, sql: """
            SELECT deckCard.deckId AS deckId,
                   COUNT(*) AS cards,
                   SUM(CASE WHEN card.status = ? AND card.due <= ? THEN 1 ELSE 0 END) AS due
            FROM deckCard
            JOIN card ON card.id = deckCard.cardId
            WHERE card.deletedAt IS NULL AND card.status != ?
            GROUP BY deckCard.deckId
            """, arguments: [CardStatus.active.rawValue, Date(), CardStatus.suspended.rawValue])
        for row in rows {
            let deckId: String = row["deckId"]
            guard counts[deckId] != nil else { continue }
            counts[deckId] = (row["cards"], row["due"])
        }
        return counts
    }

    /// Re-reads only the per-deck card counts. A generation run calls this as
    /// each batch lands, so the deck list keeps pace without the full
    /// `reload()` (which also re-reads courses and wakes sync).
    func refreshDeckCounts() {
        let fresh = try? database.queue.read { db -> ([String: (cardCount: Int, dueCount: Int)], [String: DeckUnderstanding.Distribution]) in
            let decks = try Deck.filter(Column("deletedAt") == nil).fetchAll(db)
            return (try Self.deckCounts(for: decks, db), try Self.deckDistributions(db))
        }
        if let fresh { deckCounts = fresh.0; deckUnderstanding = fresh.1 }
    }

    func reload() {
        do {
            try database.queue.read { db in
                semesters = try Semester.order(Column("sortKey")).fetchAll(db)
                let courses = try Course
                    .filter(Column("isArchived") == false)
                    .order(Column("sortIndex"), Column("name"))
                    .fetchAll(db)
                coursesBySemester = Dictionary(grouping: courses, by: \.semesterId)
                archivedCourses = try Course
                    .filter(Column("isArchived") == true)
                    .order(Column("updatedAt").desc)
                    .fetchAll(db)
                excludedFolders = try ExcludedFolder
                    .order(Column("excludedAt").desc)
                    .fetchAll(db)
                    .map(\.folderPath)

                let decks = try Deck.filter(Column("deletedAt") == nil).fetchAll(db)
                coursesWithDecks = Set(decks.map(\.courseId))
                // One grouped query. This runs after every card graded or
                // edited, and it used to be two queries per deck -- over a
                // hundred for this vault -- loading full card rows each time.
                deckCounts = try Self.deckCounts(for: decks, db)
                deckUnderstanding = try Self.deckDistributions(db)
            }
        } catch {
            NSLog("GRASP: couldn't read the database: %@", String(describing: error))
            importError = "GRASP couldn't read the library. Restart GRASP and try again."
        }
        revision += 1
        // Every local change comes through here; sync pushes it shortly.
        sync?.noteLocalChange()
        WidgetPublisher.shared.schedule(from: self)
    }

    /// A course's display name straight from the already-loaded in-memory
    /// lists -- no query, since the callers are rendering one row each and
    /// a fetch per row is exactly the pattern `dashboardDecks` exists to
    /// avoid. Archived courses are included: an exam on the calendar
    /// shouldn't lose its course label just because the course was filed
    /// away.
    func courseName(_ courseId: String) -> String? {
        coursesBySemester.values.joined().first { $0.id == courseId }?.name
            ?? archivedCourses.first { $0.id == courseId }?.name
    }

    func hasDecks(inCourse courseId: String) -> Bool {
        coursesWithDecks.contains(courseId)
    }

    /// What `DeckDetailView` and the study/learn/test flows are scoped to:
    /// one real deck, or the "All Cards" master category spanning every
    /// deck in a course. The plural `AppStore` methods above
    /// (`cards(inDecks:)`, `dueCards(inDecks:)`, etc.) are what make the
    /// `.course` case possible without a parallel set of course-wide
    /// models -- it's the same data, just queried across more decks.
    ///
    /// `.exam` is one exam's study set: the decks its study guides map
    /// their parts to (see `StudyGuideActions.examDeckIds`).
    enum DeckScope: Hashable, Sendable {
        case deck(String)
        case course(String)
        case exam(courseId: String, examEventId: String)
    }

    /// One group of two or more near-duplicate cards already sitting in a
    /// deck, for the "Remove Duplicates" review flow -- the backlog
    /// counterpart to `VaultScanner`'s import-time suppression, which only
    /// prevents *new* duplicates going forward.
    typealias DuplicateGroup = CardAI.DuplicateGroup

    func duplicateGroups(inDeck deckId: String) throws -> [DuplicateGroup] {
        try duplicateGroups(inDecks: [deckId])
    }

    func duplicateGroups(inDecks deckIds: [String]) throws -> [DuplicateGroup] {
        CardAI.duplicateGroups(try cards(inDecks: deckIds))
    }

    /// Within each course, across every course.
    func duplicateGroupsAcrossAllCourses() throws -> [DuplicateGroup] {
        try database.queue.read { db in try CardAI.duplicateGroupsAcrossAllCourses(db: db) }
    }

    func courses(inSemester semesterId: String?) -> [Course] {
        coursesBySemester[semesterId] ?? []
    }

    /// Every course with no timeline assigned, vault-imported or manually
    /// added alike -- the explicit "No Timeline" destination, not a
    /// leftover bucket for manually-added courses only. A folder-backed
    /// course with no semester used to be filtered out of this list even
    /// though it still showed on the dashboard, which made it invisible in
    /// the sidebar entirely; this keeps the two views in agreement.
    var unfiledCourses: [Course] {
        semesters.filter(Self.isUnnamed).reduce(coursesBySemester[nil] ?? []) { $0 + courses(inSemester: $1.id) }
    }

    /// A deck's Home figures -- the core's `Dashboard.DeckSummary`.
    typealias DeckSummary = Dashboard.DeckSummary

    /// Every deck with its card/due counts, course name, and last-studied
    /// timestamp in one query -- the Home dashboard's entire data need,
    /// since it ranks across every course at once (see `Dashboard.decks`).
    func dashboardDecks(now: Date = Date()) throws -> [DeckSummary] {
        try database.queue.read { db in try Dashboard.decks(now: now, db: db) }
    }

    func deck(_ id: String) throws -> Deck? {
        try database.queue.read { db in try Deck.fetchOne(db, key: id) }
    }

    func course(_ id: String) throws -> Course? {
        try database.queue.read { db in try Course.fetchOne(db, key: id) }
    }

    /// In `Deck.ordered` order, so "Lecture 10" follows "Lecture 9". Every
    /// deck list and picker reads this, so they all agree.
    func decks(inCourse courseId: String) throws -> [Deck] {
        Deck.ordered(try database.queue.read { db in
            try Deck
                .filter(Column("courseId") == courseId)
                .filter(Column("deletedAt") == nil)
                .fetchAll(db)
        })
    }

    /// Each deck's lecture date (e.g. "AUG 27", or "AUG 27–29" / "AUG 30 –
    /// SEP 2" when its notes span several class days), for `DeckListView`'s
    /// sidebar rows -- just the date, not the full "LECTURE 2 · AUG 27"
    /// kicker the Overview tab and source-note viewers show, since the
    /// deck's own name already says which lecture it is. A date or range the
    /// student set (`deck.manualLessonDate`/`manualLessonDateEnd`) wins; else
    /// the earliest-to-latest date across every note linked to the deck, when
    /// that's extractable; else none at all.
    func deckKickers(for decks: [Deck]) -> [String: String] {
        let extracted = (try? database.queue.read { db -> [String: (start: Date, end: Date)] in
            var result: [String: (start: Date, end: Date)] = [:]
            for deck in decks {
                let dates = try OverviewQueries.materials(forDecks: [deck.id], db: db).compactMap { material -> Date? in
                    let parsed = FilenameParsing.parse(fileNameWithoutExtension: material.title)
                    return material.noteDate ?? parsed.dateFromFilename
                }
                guard let start = dates.min(), let end = dates.max() else { continue }
                result[deck.id] = (start, end)
            }
            return result
        }) ?? [:]
        var result: [String: String] = [:]
        for deck in decks {
            if let start = deck.manualLessonDate {
                result[deck.id] = Self.formatLessonDate(start: start, end: deck.manualLessonDateEnd)
            } else if let range = extracted[deck.id] {
                result[deck.id] = Self.formatLessonDate(start: range.start, end: range.end)
            }
        }
        return result
    }

    /// "AUG 27" for a single date, "AUG 27–29" for a range within one
    /// month, "AUG 30 – SEP 2" for one crossing a month boundary.
    static func formatLessonDate(start: Date, end: Date?) -> String {
        let calendar = Calendar.current
        guard let end, !calendar.isDate(start, inSameDayAs: end) else {
            return start.formatted(.dateTime.month(.abbreviated).day()).uppercased()
        }
        let sameMonth = calendar.isDate(start, equalTo: end, toGranularity: .month)
            && calendar.isDate(start, equalTo: end, toGranularity: .year)
        if sameMonth {
            let month = start.formatted(.dateTime.month(.abbreviated))
            let startDay = start.formatted(.dateTime.day())
            let endDay = end.formatted(.dateTime.day())
            return "\(month) \(startDay)–\(endDay)".uppercased()
        }
        let startStr = start.formatted(.dateTime.month(.abbreviated).day())
        let endStr = end.formatted(.dateTime.month(.abbreviated).day())
        return "\(startStr) – \(endStr)".uppercased()
    }

    /// Sets or clears the lecture date (or range) the student assigned by
    /// hand. It wins over a date read from the deck's notes, and clearing it
    /// brings the notes' date back. `end` nil (or equal to `start`) means a
    /// single date, not a range.
    func setDeckManualLessonDate(_ deckId: String, start: Date?, end: Date? = nil) throws {
        try database.queue.write { db in
            guard var deck = try Deck.fetchOne(db, key: deckId) else { return }
            deck.manualLessonDate = start
            deck.manualLessonDateEnd = start == nil ? nil : end
            deck.updatedAt = Date()
            try deck.save(db)
        }
        reload()
    }

    func cards(inDeck deckId: String) throws -> [Card] {
        try cards(inDecks: [deckId])
    }

    /// The plural of the above -- the "All Cards" master category's entire
    /// data need is this fetch across every deck in a course, deck by deck.
    func cards(inDecks deckIds: [String]) throws -> [Card] {
        try database.queue.read { db in try CardActions.cards(inDecks: deckIds, db: db) }
    }

    /// The core's note-search hit; the name the views already use.
    typealias SearchResult = CardActions.NoteMatch

    /// Full-text search over every imported note (see `CardActions.searchNotes`).
    func searchNotes(query: String) throws -> [SearchResult] {
        try database.queue.read { db in try CardActions.searchNotes(query, db: db) }
    }

    func material(_ id: String) throws -> Material? {
        try database.queue.read { db in try Material.fetchOne(db, key: id) }
    }

    func noteText(forMaterial materialId: String) throws -> NoteText? {
        try database.queue.read { db in try NoteText.fetchOne(db, key: materialId) }
    }

    func card(_ id: String) throws -> Card? {
        try database.queue.read { db in try Card.fetchOne(db, key: id) }
    }

    /// Saves an edit to a card's text -- and only its text. The row is
    /// re-read, so a review graded while the edit sheet was open survives
    /// (see `CardActions.updateText`).
    func updateCard(_ card: Card) throws {
        _ = try database.queue.write { db in
            try CardActions.updateText(cardId: card.id, front: card.front, back: card.back, db: db)
        }
        reload()
    }

    /// Soft delete: the row stays, so review history survives for stats.
    func deleteCard(_ cardId: String) throws {
        try bulkDeleteCards([cardId])
    }

    /// Undoes one AI context-refinement; a no-op for a card never refined.
    func revertContextRefinement(_ cardId: String) throws {
        try database.queue.write { db in try CardActions.revertContextRefinement(cardId, db: db) }
        reload()
    }

    func setCardStatus(_ cardId: String, status: CardStatus) throws {
        try bulkSetStatus([cardId], status: status)
    }

    /// The plural of `setCardStatus`/`deleteCard`, for a multi-selected
    /// batch: one transaction and one `reload()` for the whole selection.
    func bulkSetStatus(_ cardIds: [String], status: CardStatus) throws {
        guard !cardIds.isEmpty else { return }
        try database.queue.write { db in try CardActions.setStatus(cardIds, to: status, db: db) }
        reload()
    }

    /// The plural of `deleteCard` -- same soft-delete semantics, batched.
    func bulkDeleteCards(_ cardIds: [String]) throws {
        guard !cardIds.isEmpty else { return }
        try database.queue.write { db in try CardActions.delete(cardIds, db: db) }
        reload()
        postUndo(cardIds.count == 1 ? "Card deleted" : "\(cardIds.count) cards deleted") { [weak self] in
            self?.restoreCards(cardIds)
        }
    }

    /// One "keep this card, fold these into it" instruction from the
    /// Review Duplicates sheet -- the UI-facing mirror of
    /// `DuplicateDetector.Merge`, which does the actual work.
    struct DuplicateMerge {
        /// Nil: the student kept none of the group, so every card in
        /// `losingIds` is deleted.
        let survivorId: String?
        let losingIds: [String]
    }

    /// Folds duplicate cards into their group's survivor instead of just
    /// deleting the losers outright, preserving review history and Learn
    /// progress where possible. See `DuplicateDetector.applyMerges` for
    /// the full behavioral contract -- this just translates the UI's
    /// instruction type, wraps every group's merge in one write
    /// transaction, and refreshes derived store state afterward.
    func mergeDuplicates(_ merges: [DuplicateMerge]) throws {
        guard !merges.isEmpty else { return }
        try database.queue.write { db in
            try DuplicateDetector.applyMerges(
                merges.map { DuplicateDetector.Merge(survivorId: $0.survivorId, losingIds: $0.losingIds) }, db: db
            )
        }
        reload()
    }

    /// The plural of `moveCard`. `cardIds` must already be in display
    /// order -- a `Set`'s iteration order is unspecified and would
    /// scramble the destination deck's `sortIndex`.
    func bulkMoveCards(_ cardIds: [String], toDeck targetDeckId: String) throws {
        guard !cardIds.isEmpty else { return }
        try database.queue.write { db in try CardActions.move(cardIds, toDeck: targetDeckId, db: db) }
        reload()
    }

    /// Suspends a deck: every active card goes back to a draft (see
    /// `CardActions.suspendDeck`). Returns how many moved.
    @discardableResult
    func suspendDeck(inDecks deckIds: [String]) throws -> Int {
        let moved = try database.queue.write { db in try CardActions.suspendDeck(deckIds, db: db) }
        reload()
        return moved
    }

    /// Brings a suspended deck back: every draft and suspended card in it
    /// becomes active (see `CardActions.reactivateDeck`).
    @discardableResult
    func reactivateDeck(inDecks deckIds: [String]) throws -> Int {
        let moved = try database.queue.write { db in try CardActions.reactivateDeck(deckIds, db: db) }
        reload()
        return moved
    }

    /// Bulk-promotes every draft card in a deck to active, so a deck the
    /// parser filled with good pairs can be studied without clicking
    /// through each card one at a time.
    func approveAllDrafts(inDeck deckId: String) throws {
        try approveAllDrafts(inDecks: [deckId])
    }

    /// The plural of the above, for the "All Cards" master category's own
    /// "Approve all drafts" action across every deck in the course at once.
    func approveAllDrafts(inDecks deckIds: [String]) throws {
        try database.queue.write { db in try Study.approveDrafts(inDecks: deckIds, db: db) }
        reload()
    }

    /// Every active, non-deleted card in a deck that is due now -- the
    /// queue a flashcard session studies. Snapshotted once at session
    /// start; newly-due cards during the session wait for the next one.
    /// In the final week before an exam on this deck's course, order
    /// switches from plain due-date to weakest-retention-first, so
    /// cramming spends time where it matters most.
    func dueCards(inDeck deckId: String, now: Date = Date()) throws -> [Card] {
        try dueCards(inDecks: [deckId], now: now)
    }

    /// The plural of the above -- every decks' worth of any set of decks
    /// sharing one course, exam-biased the same way (any one deck's
    /// `courseId` resolves the exam, since a course-wide caller always
    /// passes decks from a single course).
    func dueCards(inDecks deckIds: [String], now: Date = Date()) throws -> [Card] {
        try database.queue.read { db in try Study.dueCards(inDecks: deckIds, now: now, db: db) }
    }

    /// Grades one card via FSRS, persists the new scheduler state, and logs
    /// a `review` row. `source` records which study mode produced the
    /// grade (flashcards, learn, test, ...) for later stats. If this
    /// card's course has an upcoming exam and FSRS would schedule its next
    /// review after that date, the interval is capped to land before it
    /// instead -- a review that lands after the test doesn't help for it.
    func gradeCard(_ cardId: String, grade: FSRS.Grade, source: String, now: Date = Date()) throws {
        try database.queue.write { db in
            try Study.grade(cardId, grade: grade, source: source, now: now, db: db)
        }
        reload()
    }

    /// Builds one Learn round for a deck: cards not yet mastered,
    /// least-recently-seen first, escalating question type per card via
    /// `LearnEngine` -- and once most of the deck is mastered, the round
    /// switches to a random reinforcement sample of the whole deck rather
    /// than being stuck cycling the last few stragglers forever (see
    /// `LearnEngine.buildRound`).
    func learnRound(deckId: String) throws -> [LearnEngine.RoundQuestion] {
        try learnRound(deckIds: [deckId])
    }

    /// The plural of the above -- a course-wide Learn round draws its
    /// ladder candidates from every deck in the course at once.
    func learnRound(deckIds: [String]) throws -> [LearnEngine.RoundQuestion] {
        try database.queue.read { db in
            var rng = SystemRandomNumberGenerator()
            return try Study.learnRound(forDecks: deckIds, using: &rng, db: db)
        }
    }

    /// A round over just `focusCardIds`, with wrong answers for multiple
    /// choice still drawn from the whole deck so a short list isn't asked
    /// as two-way questions. An empty set is the ordinary round.
    func learnRound(deckIds: [String], focusCardIds: Set<String>) throws -> [LearnEngine.RoundQuestion] {
        guard !focusCardIds.isEmpty else { return try learnRound(deckIds: deckIds) }
        return try database.queue.read { db in
            var rng = SystemRandomNumberGenerator()
            let all = try Study.learnCandidates(forDecks: deckIds, db: db).map(\.candidate)
            let focus = all.filter { focusCardIds.contains($0.cardId) }
            var round = LearnEngine.buildRound(from: focus, using: &rng, comebackSlots: 0)
            for index in round.indices where round[index].type == .multipleChoice && (round[index].choices?.count ?? 0) < 4 {
                guard let card = focus.first(where: { $0.cardId == round[index].cardId }) else { continue }
                var choices = LearnEngine.distractors(for: card, in: all, count: 3, using: &rng)
                choices.append(card.back)
                round[index].choices = choices.shuffled(using: &rng)
            }
            return round
        }
    }

    /// Records one Learn-mode answer: advances the card's ladder level and
    /// streak, independent of FSRS scheduling.
    func recordLearnAnswer(cardId: String, wasCorrect: Bool, now: Date = Date()) throws {
        try database.queue.write { db in
            try Study.recordLearnAnswer(cardId: cardId, wasCorrect: wasCorrect, now: now, db: db)
        }
        reload()
    }

    /// The Learn streak, shared between devices.
    func learnStreak() -> LearnStreak {
        (try? database.queue.read { try Study.learnStreak(db: $0) }) ?? LearnStreak()
    }

    func saveLearnStreak(_ streak: LearnStreak) {
        try? database.queue.write { try Study.saveLearnStreak(streak, db: $0) }
    }

    /// How much of a deck has been proven understood -- the same
    /// `learnState.level == mastered` signal `markCard`, Learn mode, and
    /// test filtering all share, surfaced here for progress bars.
    func deckMastery(deckId: String) throws -> (mastered: Int, total: Int) {
        try deckMastery(deckIds: [deckId])
    }

    /// The plural of the above, for Learn mode's mastery bar when run
    /// across every deck in a course.
    func deckMastery(deckIds: [String]) throws -> (mastered: Int, total: Int) {
        try database.queue.read { db in try Study.mastery(forDecks: deckIds, db: db) }
    }

    /// Every card in a deck's current Learn ladder level, for the review
    /// queue's "Needs Review" / "Understood" badges. A card absent from
    /// the result has no `learnState` row yet, i.e. level 0 / new.
    func learnLevels(forDeck deckId: String) throws -> [String: LearnEngine.Level] {
        try learnLevels(forDecks: [deckId])
    }

    /// The plural of the above, for the "All Cards" master category's own
    /// mastery badges across every deck in the course.
    /// Readable note titles (first heading, else the humanized file name).
    func noteTitles(forMaterials ids: [String]) -> [String: String] {
        (try? database.queue.read { db in try Study.noteTitles(forMaterials: ids, db: db) }) ?? [:]
    }

    /// Suspended cards' meter states, for their rows.
    func suspendedUnderstanding(forDecks deckIds: [String]) -> [String: UnderstandingState] {
        (try? database.queue.read { db in try Study.suspendedUnderstanding(forDecks: deckIds, db: db) }) ?? [:]
    }

    /// One card's meter state, right after it was answered.
    func understandingState(forCard cardId: String) -> UnderstandingState {
        let row = try? database.queue.read { db in try LearnState.fetchOne(db, key: cardId) }
        guard let row = row ?? nil else { return .of(level: nil) }
        return .of(level: LearnEngine.Level(rawValue: row.level) ?? .new, asked: true,
                   consecutiveCorrect: row.consecutiveCorrect)
    }

    /// Each card's meter state and source note, for the understanding meter.
    func understanding(forDecks deckIds: [String]) throws -> [DeckUnderstanding.Card] {
        try database.queue.read { db in try Study.understanding(forDecks: deckIds, db: db) }
    }

    func learnLevels(forDecks deckIds: [String]) throws -> [String: LearnEngine.Level] {
        try database.queue.read { db in try Study.learnLevels(forDecks: deckIds, db: db) }
    }

    /// The Study screen's two-option grading: "Needs Review" or "I Know
    /// This" schedules the card (again / good) and moves its Learn level
    /// straight to its end state -- a flashcard verdict is a direct, final
    /// call, not an escalating quiz (see `Study.mark`).
    func markCard(_ cardId: String, understood: Bool, source: String = "flashcards", now: Date = Date()) throws {
        try database.queue.write { db in
            try Study.mark(cardId, understood: understood, source: source, now: now, db: db)
        }
        reload()
    }

    /// Starts a test: builds questions from every active card in the deck,
    /// writes the `testAttempt` and one `testItem` row per question up
    /// front (answers filled in as the user submits them), and returns the
    /// attempt id and in-memory questions the UI drives from, plus a
    /// user-facing warning when AI test questions were requested but
    /// couldn't actually be produced (see `generateAITestQuestions`).
    func startTest(deckId: String, config: TestBuilder.Config) async throws -> (attemptId: String, questions: [LearnEngine.RoundQuestion], aiWarning: String?) {
        try await startTest(deckIds: [deckId], config: config)
    }

    /// A test still reads as "mostly the deck's own cards" even with AI
    /// generation on -- roughly a third of the requested count, capped
    /// absolutely, regardless of how many notes are in scope.
    // MARK: - Long-running AI jobs

    /// A job the app is running, with the progress its strip shows.
    struct AIJob {
        let activity: AIActivity
        let task: Task<Void, Never>
    }

    /// Running jobs, keyed by what they work on. They live here rather than
    /// in the view that started them: a view's task outlived the view (a
    /// tab switch, closing Settings) and kept going with no Stop button,
    /// while the fresh view offered to start a second run over the same
    /// cards.
    private(set) var aiJobs: [String: AIJob] = [:]

    /// The notice offering to undo the last delete. (Stored here: an extension can't hold it.)
    var undoNotice: UndoNotice?

    /// What the last "New Study Guide" run did, for the Study Guide page.
    /// (Stored here: an extension can't hold it.)
    var lastStudyGuideRun: StudyGuideRunResult?
    struct StudyGuideRunResult: Equatable {
        var guideIds: [String]
        var skippedDecks: [String]
        var wasStopped: Bool
        var failure: String?
    }

    /// What the last "Generate questions with AI" run did, for the Questions
    /// tab to report (kept here: an extension can't hold it).
    var lastQuestionDraftRun: QuestionDraftRunResult?

    /// The batch writing a guide's skill explanations, and the skills still waiting on it.
    @ObservationIgnored var skillPrefetch: Task<Void, Never>?
    @ObservationIgnored var choiceUpgradeStarted = false
    @ObservationIgnored var skillPrefetchPending: Set<String> = []
    struct QuestionDraftRunResult: Equatable {
        var deckIds: [String]
        var outcome: DraftOutcome
        /// A plain sentence when nothing could be written, else nil.
        var failure: String?
    }

    func aiJob(_ key: String) -> AIJob? { aiJobs[key] }

    /// Starts `work` under `key` unless a job with that key is already
    /// running. Returns whether it started.
    @discardableResult
    func runAIJob(_ key: String, activity: AIActivity, _ work: @escaping (AIActivity) async -> Void) -> Bool {
        guard aiJobs[key] == nil else { return false }
        let task = Task { [weak self] in
            await work(activity)
            activity.finish()
            self?.aiJobs[key] = nil
        }
        aiJobs[key] = AIJob(activity: activity, task: task)
        return true
    }

    func stopAIJob(_ key: String) {
        aiJobs[key]?.activity.stopRequested = true
        aiJobs[key]?.task.cancel()
    }

    /// One deck-wide card job per course at a time -- Refine Deck and Add
    /// More Cards both work through the same drafts, and "All Cards" covers
    /// every deck.
    func cardJobKey(courseId: String?) -> String { "cards:\(courseId ?? "none")" }
    func overviewJobKey(courseId: String?) -> String { "overview:\(courseId ?? "none")" }
    static let sweepJobKey = "sweep"

    @ObservationIgnored private var aiTestQuestionTask: Task<(questions: [LearnEngine.RoundQuestion], warning: String?), Never>?

    /// Stops writing AI test questions and lets the test start with any
    /// already written.
    func skipAITestQuestions() {
        // A flag as well as the cancel: Skip can be pressed before the task
        // exists (it's created after the first database read), and a cancel
        // of nothing was simply lost.
        aiTestQuestionsSkipped.set(true)
        aiTestQuestionTask?.cancel()
    }

    /// Read from GRASPCore's generation loop off the main actor, so it's a
    /// lock-guarded box rather than a plain property.
    @ObservationIgnored private let aiTestQuestionsSkipped = SkipFlag()

    /// The plural of the above, for a test run across every deck in a
    /// course. `testAttempt.deckId` is nullable precisely for this case --
    /// a course-wide attempt isn't attributable to any single deck, so it
    /// stores `nil` rather than picking one arbitrarily.
    func startTest(
        deckIds: [String], config: TestBuilder.Config, includeQuestions: Bool? = nil
    ) async throws -> (attemptId: String, questions: [LearnEngine.RoundQuestion], aiWarning: String?) {
        aiTestQuestionsSkipped.set(false)

        // AI questions are always .written -- if Written is off, none
        // sneak in regardless of the toggle, and there's nothing to warn
        // about since the user didn't ask for any this time.
        // Its own task, so "Skip" can cancel just the AI questions and still
        // start the test -- cancelling the caller would also cancel the
        // database writes below that create the attempt.
        // Saved questions come first: they were checked or written by hand,
        // which the one-line questions written on the spot weren't. With
        // flashcards on they are about a third of the test; with questions
        // alone, the whole test (as many as exist).
        var savedQuestions: [LearnEngine.RoundQuestion] = []
        let flashcards = config.includeFlashcards
        if includeQuestions ?? isSavedQuestionsEnabled {
            let share = Study.savedQuestionShare(for: config.questionCount, withFlashcards: flashcards)
            // Every question that fits, so understood ones can come up less.
            let pool: [LearnEngine.RoundQuestion] = (try? await database.queue.read { db -> [LearnEngine.RoundQuestion] in
                var rng = SystemRandomNumberGenerator()
                return try CodeQuestionBank.pickRound(count: .max, inDecks: deckIds,
                                                      allowWritten: config.allowWritten,
                                                      allowMultipleChoice: config.allowMultipleChoice,
                                                      allowTrueFalse: config.allowTrueFalse,
                                                      using: &rng, db: db)
            }) ?? []
            let understood = understoodKeys(Set(pool.map(QuestionUnderstanding.key(of:))))
            var rng = SystemRandomNumberGenerator()
            savedQuestions = QuestionPicking.favorUnlearned(
                pool, count: share, isUnderstood: { understood.contains(QuestionUnderstanding.key(of: $0)) }, using: &rng)
        }
        // One-line AI questions stay with the flashcard side: only when
        // flashcards are on, Written is on, and the AI setting is on, and only
        // for the room left in the usual third.
        let aiResult: (questions: [LearnEngine.RoundQuestion], warning: String?)
        let aiRoom = Study.aiQuestionBudget(for: config.questionCount) - savedQuestions.count
        if flashcards && config.allowWritten && isAITestQuestionsEnabled && aiRoom > 0 {
            let budget = aiRoom
            let database = database
            let flagged = flaggedQuestionKeys
            let skipped = aiTestQuestionsSkipped
            let task = Task {
                await CardAI.generateTestQuestions(
                    inDecks: deckIds, maxCount: budget, using: await CardGenerators.select(),
                    database: database, flagged: flagged, skipped: { skipped.value }
                )
            }
            aiTestQuestionTask = task
            aiResult = await task.value
            aiTestQuestionTask = nil
        } else {
            aiResult = ([], nil)
        }

        let aiQuestions = aiResult.questions + savedQuestions
        let started = try await database.queue.write { db in
            var rng = SystemRandomNumberGenerator()
            return try Study.startTest(deckIds: deckIds, config: config, aiQuestions: aiQuestions,
                                       using: &rng, db: db)
        }
        // Nothing to ask -- every card filtered out. Say so rather than
        // write an attempt nobody can take (`startTest` wrote none).
        guard !started.questions.isEmpty else { return ("", [], nil) }
        return (started.attemptId, started.questions, aiResult.warning)
    }

    func unfinishedTest(forDecks deckIds: [String], scopeKey: String? = nil) -> Study.UnfinishedTest? {
        (try? database.queue.read { db in try Study.unfinishedTest(forDecks: deckIds, scopeKey: scopeKey, db: db) }) ?? nil
    }

    /// A test on a study guide, built from what the exam will ask: the
    /// guide's own worked examples (code answers become fill-in-the-blank,
    /// "what is the output" becomes predict-the-output), then the checked
    /// practice problems GRASP saved for the lectures the guide covers.
    /// No flashcards: those are what the deck's own test is for.
    /// Which of these question keys are understood on the meter.
    private func understoodKeys(_ keys: Set<String>) -> Set<String> {
        Set(questionStates(forKeys: keys).filter { $0.value.isMastered }.keys)
    }

    func startGuideTest(page: StudyGuideActions.ExamPage, scopeKey: String, config: TestBuilder.Config) async throws
        -> (attemptId: String, questions: [LearnEngine.RoundQuestion], aiWarning: String?) {
        var deckIds = page.deckIds
        if deckIds.isEmpty, let courseId = page.exam.courseId { deckIds = self.deckIds(in: .course(courseId)) }
        let bankDecks = deckIds
        var rng = SystemRandomNumberGenerator()
        // Understood examples come up less: most sit out this test, and fill
        // in only when the others run short.
        let items = GuideExamples.items(from: page)
        let understoodItems = understoodKeys(Set(items.map(\.understandingKey)))
        let (first, heldBack) = QuestionPicking.split(items, isUnderstood: { understoodItems.contains($0.understandingKey) },
                                                      using: &rng)
        var fromGuide = GuideExamples.round(first, count: config.questionCount, allowWritten: config.allowWritten,
                                            allowMultipleChoice: config.allowMultipleChoice, using: &rng)
        if fromGuide.count < config.questionCount {
            fromGuide += GuideExamples.round(heldBack, count: config.questionCount - fromGuide.count,
                                             allowWritten: config.allowWritten,
                                             allowMultipleChoice: config.allowMultipleChoice, using: &rng)
        }
        // Saved problems fill the rest, and always get some room: they're
        // the examples GRASP wrote and checked for these lectures.
        let bankRoom = max(config.questionCount - fromGuide.count, config.questionCount / 3)
        let (written, choice) = (config.allowWritten, config.allowMultipleChoice)
        // A guide example saved as a question is the same question: ask it
        // once. Picks every one that fits, so leaving those out still fills
        // the room and understood ones can come up less.
        let guideKeys = Set(fromGuide.map(QuestionUnderstanding.key(of:)))
        let picked: [LearnEngine.RoundQuestion] = (try? await database.queue.read { db -> [LearnEngine.RoundQuestion] in
            var rng = SystemRandomNumberGenerator()
            return try CodeQuestionBank.pickRound(count: .max, inDecks: bankDecks,
                                                  allowWritten: written, allowMultipleChoice: choice, using: &rng, db: db)
        }) ?? []
        let open = picked.filter { !guideKeys.contains(QuestionUnderstanding.key(of: $0)) }
        let understoodSaved = understoodKeys(Set(open.map(QuestionUnderstanding.key(of:))))
        let bank = QuestionPicking.favorUnlearned(
            open, count: bankRoom, isUnderstood: { understoodSaved.contains(QuestionUnderstanding.key(of: $0)) }, using: &rng)
        var questions = Array(fromGuide.prefix(config.questionCount - min(bank.count, bankRoom))) + bank
        questions.shuffle(using: &rng)
        guard !questions.isEmpty else { return ("", [], nil) }
        let final = questions
        let attemptId = try await database.queue.write { db in
            try Study.startRetry(questions: final, deckIds: page.deckIds, scopeKey: scopeKey, db: db)
        }
        return (attemptId, final, nil)
    }

    /// An unfinished test's questions and the answers already given.
    func resumeTest(attemptId: String) -> (questions: [LearnEngine.RoundQuestion], answers: [(given: String, isCorrect: Bool)])? {
        try? database.queue.read { db in try Study.resumeTest(attemptId: attemptId, db: db) }
    }

    func discardTest(attemptId: String) {
        try? database.queue.write { db in try Study.discardTest(attemptId: attemptId, db: db) }
        reload()
    }

    /// A new test over just these questions (the ones missed last time).
    func startRetryTest(questions: [LearnEngine.RoundQuestion], deckIds: [String]) throws -> String {
        try database.queue.write { db in try Study.startRetry(questions: questions, deckIds: deckIds, db: db) }
    }

    /// The decks an exam covers: the study guide's, else the exam's own
    /// deck, else the whole course.
    func planDeckIds(for event: CalendarEvent) -> [String] {
        var ids = examDeckIds(examEventId: event.id)
        if ids.isEmpty, let deckId = event.deckId { ids = [deckId] }
        if ids.isEmpty, let courseId = event.courseId { ids = self.deckIds(in: .course(courseId)) }
        return ids
    }

    /// Where the student stands on an exam's decks today.
    func examStanding(deckIds: [String], now: Date = Date()) -> ExamPlan.Standing {
        (try? database.queue.read { db in
            let active = try Study.learnCandidates(forDecks: deckIds, db: db).count
            let due = try Study.dueCards(inDecks: deckIds, now: now, db: db).count
            let weak = try Study.weakCardIds(forDecks: deckIds, db: db).count
            let problems = try CodeQuestionBank.count(inDecks: deckIds, db: db)
            let last = try Study.testHistory(forDecks: deckIds, limit: 1, db: db).last?.startedAt
            let since = last.flatMap { Calendar.current.dateComponents([.day], from: $0, to: now).day }
            return ExamPlan.Standing(dueCards: due, activeCards: active, weakCards: weak,
                                     savedProblems: problems, daysSinceTest: since)
        }) ?? ExamPlan.Standing(dueCards: 0, activeCards: 0, weakCards: 0, savedProblems: 0, daysSinceTest: nil)
    }

    /// Whole days from today to the event (0 on the day).
    func daysUntil(_ event: CalendarEvent, now: Date = Date()) -> Int {
        max(0, Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: now),
                                               to: Calendar.current.startOfDay(for: event.startsAt)).day ?? 0)
    }

    /// Today's checklist for an exam.
    func examPlan(for event: CalendarEvent, now: Date = Date()) -> [ExamPlan.Step] {
        let days = daysUntil(event, now: now)
        guard days <= ExamPlan.horizonDays else { return [] }
        let deckIds = planDeckIds(for: event)
        guard !deckIds.isEmpty else { return [] }
        return ExamPlan.steps(daysAway: days, standing: examStanding(deckIds: deckIds, now: now))
    }

    func testHistory(forDecks deckIds: [String]) -> [Study.TestHistoryEntry] {
        (try? database.queue.read { db in try Study.testHistory(forDecks: deckIds, db: db) }) ?? []
    }

    func mostMissedCards(forDecks deckIds: [String]) -> [(front: String, misses: Int)] {
        (try? database.queue.read { db in try Study.mostMissed(forDecks: deckIds, db: db) }) ?? []
    }

    func weakSpotCount(forDecks deckIds: [String]) -> Int {
        (try? database.queue.read { db in try Study.weakCardIds(forDecks: deckIds, db: db).count }) ?? 0
    }

    // MARK: - Judging a typed answer

    /// Grades a typed answer by meaning (see `AnswerLadder`): a remembered
    /// answer first, then the local word comparison, then the AI judge for a
    /// borderline case only, which never holds the student up more than a
    /// few seconds. The AI sees the question, the card's answer and this
    /// answer, in whichever mode (Local, Cloud, Automatic) is set.
    func judgeTypedAnswer(question: LearnEngine.RoundQuestion, given: String) async -> JudgedAnswer {
        // A card's remembered wordings, or the ones written with a saved question.
        let accepted = question.cardId.map { acceptedAnswers(forCard: $0) }
            ?? question.acceptedAnswers.map(AnswerGrading.normalize)
        // A canned judge for screenshots and demos when no model is
        // reachable: GRASP_STUB_JUDGE=1 with -GRASPAllowStubs 1, debug builds only.
        let stub = StubHooks.enabled("GRASP_STUB_JUDGE")
        let judge: AnswerLadder.Judge = { prompt, expected, given in
            if stub {
                try? await Task.sleep(for: .milliseconds(1500))
                return AIAnswerVerdict(outcome: .closeEnough, reason: "Same idea in different words.")
            }
            let generator = await CardGenerators.select()
            guard await generator.isAvailable else { return nil }
            return await generator.judgeAnswer(question: prompt, expected: expected, given: given)
        }
        return await AnswerLadder.judge(question: question.prompt, expected: question.correctAnswer, given: given,
                                        accepted: accepted, judge: judge)
    }

    private static func acceptedAnswersKey(for profile: Profile) -> String { "acceptedTypedAnswers.\(profile.id)" }

    /// Answers this student has said were right for a card ("I actually got
    /// this right"), normalised. Kept on this device only: no existing
    /// synced table has a safe place for them, and a new one would be a
    /// migration. The card itself is never changed.
    func acceptedAnswers(forCard cardId: String) -> [String] {
        let all = UserDefaults.standard.dictionary(forKey: Self.acceptedAnswersKey(for: profile)) as? [String: [String]]
        return all?[cardId] ?? []
    }

    func rememberAcceptedAnswer(_ answer: String, forCard cardId: String) {
        let normalized = AnswerGrading.normalize(answer)
        guard !normalized.isEmpty else { return }
        let key = Self.acceptedAnswersKey(for: profile)
        var all = (UserDefaults.standard.dictionary(forKey: key) as? [String: [String]]) ?? [:]
        var list = all[cardId] ?? []
        if !list.contains(normalized) { list.append(normalized) }
        all[cardId] = Array(list.suffix(10))
        UserDefaults.standard.set(all, forKey: key)
    }

    // MARK: - Explain this, and flagged questions

    /// Explanations written this session, so asking again for the same
    /// answer costs nothing. Keyed by question, right answer and the
    /// student's answer.
    private var explanationCache: [String: String] = [:]

    /// A short personal explanation of why `given` was wrong. Never called
    /// on its own: only when the student asks. Throws a plain sentence.
    func explainWrongAnswer(for question: LearnEngine.RoundQuestion, given: String) async throws -> String {
        let key = QuestionFlags.key(prompt: question.prompt + "\u{1F}" + question.correctAnswer + "\u{1F}" + given,
                                    code: question.code?.code)
        if let cached = explanationCache[key] { return cached }
        // A canned reply for screenshots and demos when no model is
        // reachable: GRASP_STUB_EXPLAIN=1 with -GRASPAllowStubs 1, debug builds only.
        if StubHooks.enabled("GRASP_STUB_EXPLAIN") {
            try? await Task.sleep(for: .milliseconds(1400))
            let right = question.code?.plainAnswer ?? question.correctAnswer
            let text = "`\(right)` is what the code needs here, because it is the name the rest of the program uses. "
                + "Your choice goes a different way and leaves that name undefined. "
                + "Remember: read what each name refers to before picking."
            explanationCache[key] = text
            return text
        }
        let generator = await CardGenerators.select()
        guard await generator.isAvailable else {
            throw ExplainThisError.message("No AI model is reachable. Check Settings, then try again.")
        }
        var context = question.code?.code ?? ""
        if let output = question.code?.expectedOutput, !output.isEmpty { context += "\n\nIt prints:\n" + output }
        if let problem = question.problem, let choices = problem.choices, question.type == .multipleChoice {
            context += choices.enumerated().map { "\(["A", "B", "C", "D"][min($0.offset, 3)])) \($0.element)" }.joined(separator: "\n")
        }
        // Plain words, never the numbered "1: House" the results screen uses.
        let shownGiven = question.code.map { $0.plainGiven(given) } ?? given
        let shownCorrect = question.code?.plainAnswer ?? question.correctAnswer
        guard let text = await generator.explainWrongAnswer(
            prompt: question.prompt, correctAnswer: shownCorrect, givenAnswer: shownGiven, context: context)
        else {
            throw ExplainThisError.message("Couldn't explain this. Try again in a moment.")
        }
        explanationCache[key] = text
        return text
    }

    enum ExplainThisError: Error { case message(String) }

    private static let flaggedKey = "flaggedAIQuestionKeys"

    /// Hashes of AI-written questions the student flagged, kept on this
    /// device only (they are hashes, never the question text). A saved
    /// question is retired in the bank instead, which is where saved
    /// questions already live.
    var flaggedQuestionKeys: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: Self.flaggedKey) ?? [])
    }

    /// Flags a question: it is not asked again. A saved question is retired
    /// from the bank; a one-line AI question's key is remembered. Returns
    /// what was done, for the confirmation line.
    @discardableResult
    func flagQuestion(_ question: LearnEngine.RoundQuestion) -> Bool {
        let key = QuestionFlags.key(prompt: question.prompt, code: question.code?.code)
        var keys = flaggedQuestionKeys
        keys.insert(key)
        // Bounded: the newest few hundred are plenty.
        UserDefaults.standard.set(Array(keys.prefix(500)), forKey: Self.flaggedKey)
        _ = try? database.queue.write { db in try QuestionFlags.retireSaved(key: key, db: db) }
        return true
    }

    /// Takes a flagged AI question out of its attempt, so it stops counting.
    func discardTestItem(attemptId: String, ordinal: Int) {
        _ = try? database.queue.write { db in try Study.discardTestItem(attemptId: attemptId, ordinal: ordinal, db: db) }
    }

    /// Records one answer to a test item. Keyed by `ordinal` rather than
    /// `cardId` -- an AI-generated question has no `cardId` at all.
    func submitTestAnswer(attemptId: String, ordinal: Int, given: String, isCorrect: Bool) throws {
        try database.queue.write { db in
            try Study.submitTestAnswer(attemptId: attemptId, ordinal: ordinal, given: given,
                                       isCorrect: isCorrect, db: db)
        }
    }

    /// Scores a test and rewards every card you got right with a Good
    /// grade in FSRS, so a test also credits what you knew -- a miss isn't
    /// punished, so it doesn't also tighten the flashcard schedule.
    func finishTest(attemptId: String) throws -> (correct: Int, total: Int) {
        let result = try database.queue.write { db in try Study.finishTest(attemptId: attemptId, db: db) }
        FeedbackAsks.shared.noteTestFinished()
        reload()
        return result
    }

    /// "I was right" on a written answer fuzzy matching marked wrong. On a
    /// finished attempt this also corrects the score and grades the card
    /// Good -- `finishTest` never graded it (a miss gets no grade), so this
    /// is where it earns credit now that it's marked right. Idempotent.
    func overrideTestItemCorrect(attemptId: String, ordinal: Int, cardId: String?) throws {
        try database.queue.write { db in
            try Study.overrideTestItemCorrect(attemptId: attemptId, ordinal: ordinal, cardId: cardId, db: db)
        }
        reload()
    }

    func calendarEvents(forCourse courseId: String) throws -> [CalendarEvent] {
        try database.queue.read { db in
            try CalendarEvent
                .filter(Column("courseId") == courseId)
                .order(Column("startsAt"))
                .fetchAll(db)
        }
    }

    /// Every event overlapping a date range -- what the month grid, the
    /// week columns and the agenda all read.
    func calendarEvents(from start: Date, to end: Date) throws -> [CalendarEvent] {
        try database.queue.read { db in try CalendarActions.events(from: start, to: end, db: db) }
    }

    /// One upcoming event with the course name already resolved, so a
    /// caller rendering a list of them doesn't fetch a course per row.
    struct UpcomingEvent: Identifiable, Sendable {
        let event: CalendarEvent
        let courseName: String?
        var id: String { event.id }

        func daysAway(from now: Date, calendar: Calendar = .current) -> Int {
            event.daysAway(from: now, calendar: calendar)
        }
    }

    /// Exams and quizzes coming up across every course, soonest first --
    /// the Home dashboard's alert strip (see `CalendarActions.upcomingExams`).
    func upcomingExams(within days: Int = 30, limit: Int = 5, now: Date = Date()) throws -> [UpcomingEvent] {
        try database.queue.read { db in
            let events = try CalendarActions.upcomingExams(within: days, limit: limit, now: now, db: db)
            let courseNames = try Self.courseNames(for: events, db: db)
            return events.map {
                UpcomingEvent(event: $0, courseName: $0.courseId.flatMap { courseNames[$0] })
            }
        }
    }

    private static func courseNames(for events: [CalendarEvent], db: Database) throws -> [String: String] {
        let ids = Set(events.compactMap(\.courseId))
        guard !ids.isEmpty else { return [:] }
        return try Course.filter(ids.contains(Column("id")))
            .fetchAll(db)
            .reduce(into: [:]) { $0[$1.id] = $1.name }
    }

    func addCalendarEvent(_ event: CalendarEvent) throws {
        try database.queue.write { db in try CalendarActions.add(event, db: db) }
        reload()
    }

    func updateCalendarEvent(_ event: CalendarEvent) throws {
        try database.queue.write { db in try CalendarActions.update(event, db: db) }
        reload()
    }

    /// Takes any study plan generated for this exam with it.
    func deleteCalendarEvent(_ eventId: String) throws {
        try database.queue.write { db in try CalendarActions.delete(eventId, db: db) }
        reload()
    }

    // MARK: - Calendar sync

    /// Mirrors exam dates from the Mac's Calendar into GRASP. One-way by
    /// design (see `CalendarSync`): nothing here writes to the system
    /// calendar, and an event you typed into GRASP yourself is never
    /// touched, since only rows carrying a `sourceEventId` are considered
    /// for update.
    func syncSystemCalendar(withinDays days: Int = 180) async -> Result<CalendarSync.Summary, Error> {
        let eventStore = EKEventStore()
        do {
            guard try await CalendarSync.requestAccess(store: eventStore) else {
                return .failure(CalendarSync.SyncError.accessDenied)
            }
        } catch {
            return .failure(error)
        }

        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        let end = calendar.date(byAdding: .day, value: days, to: start) ?? start
        let courseTuples = coursesBySemester.values.joined().map { (id: $0.id, name: $0.name, code: $0.code) }
        let found = CalendarSync.scan(store: eventStore, courses: Array(courseTuples), from: start, to: end)

        var summary = CalendarSync.Summary()
        summary.calendarsScanned = CalendarSync.calendarCount(store: eventStore)
        do {
            let written = try await database.queue.write { db -> (imported: [String], updated: [String], unmatched: [String]) in
                var imported: [String] = []
                var updated: [String] = []
                var unmatched: [String] = []
                for scanned in found {
                    if var existing = try CalendarEvent
                        .filter(Column("sourceEventId") == scanned.sourceEventId)
                        .fetchOne(db) {
                        // Only the fields the system calendar is the
                        // authority on. A deck linked by hand in GRASP, and
                        // a course corrected by hand after a bad match,
                        // both survive a re-sync -- overwriting them would
                        // undo the user's own work every time this runs.
                        // One exception: an event that matched no course
                        // when first seen gets matched now if it can be --
                        // a course code added since, or a better matcher.
                        // Never overwrites a course that's already set.
                        let newlyMatched = existing.courseId == nil && scanned.courseId != nil
                        guard existing.startsAt != scanned.startsAt
                            || existing.endsAt != scanned.endsAt
                            || existing.title != scanned.title
                            || existing.isAllDay != scanned.isAllDay
                            || newlyMatched
                        else { continue }
                        if newlyMatched { existing.courseId = scanned.courseId }
                        existing.title = scanned.title
                        existing.startsAt = scanned.startsAt
                        existing.endsAt = scanned.endsAt
                        existing.isAllDay = scanned.isAllDay
                        existing.updatedAt = Date()
                        try existing.update(db)
                        updated.append(scanned.title)
                    } else {
                        try CalendarEvent(
                            courseId: scanned.courseId, kind: scanned.kind, title: scanned.title,
                            startsAt: scanned.startsAt, endsAt: scanned.endsAt,
                            isAllDay: scanned.isAllDay, sourceEventId: scanned.sourceEventId
                        ).insert(db)
                        imported.append(scanned.title)
                        if scanned.courseId == nil { unmatched.append(scanned.title) }
                    }
                }
                return (imported, updated, unmatched)
            }
            summary.imported = written.imported
            summary.updated = written.updated
            summary.unmatched = written.unmatched
        } catch {
            return .failure(error)
        }
        reload()
        return .success(summary)
    }

    // MARK: - Study plans

    typealias StudyPlanSummary = CalendarActions.PlanSummary

    /// How many cards a plan for this event would have to cover -- the
    /// linked deck's active cards, or the whole course's when no specific
    /// deck is set.
    func plannableCardCount(for event: CalendarEvent) -> Int {
        (try? database.queue.read { db in try CalendarActions.plannableCardCount(for: event, db: db) }) ?? 0
    }

    /// Lays a `StudyPlanner` plan onto the calendar as study blocks, each
    /// linked back to the exam so regenerating replaces exactly the blocks
    /// this made before and nothing else.
    @discardableResult
    func generateStudyPlan(for event: CalendarEvent, now: Date = Date()) throws -> StudyPlanSummary {
        let courseName = event.courseId.flatMap { courseName($0) }
        let summary = try database.queue.write { db in
            try CalendarActions.generateStudyPlan(for: event, courseName: courseName, now: now, db: db)
        }
        reload()
        return summary
    }

    func hasStudyPlan(for eventId: String) -> Bool {
        (try? database.queue.read { db in try CalendarActions.hasStudyPlan(for: eventId, db: db) }) ?? false
    }

    // MARK: - Streak and daily load

    typealias StudyStreak = StudyProgress.Streak

    /// Consecutive days studied, counting back from today; studying
    /// yesterday but not yet today keeps it alive (see `StudyProgress`).
    func studyWeek(now: Date = Date()) -> StudyProgress.Week? {
        try? database.queue.read { db in try StudyProgress.week(now: now, db: db) }
    }

    func studyStreak(now: Date = Date()) -> StudyStreak {
        (try? database.queue.read { db in try StudyProgress.streak(now: now, db: db) })
            ?? StudyStreak(days: 0, studiedToday: false, reviewsToday: 0)
    }

    /// Cards falling due on each day in a range, for the calendar's
    /// workload colouring; anything overdue lands on the first day.
    func dailyCardLoad(from start: Date, to end: Date) -> [Date: Int] {
        (try? database.queue.read { db in try CalendarActions.dailyCardLoad(from: start, to: end, db: db) }) ?? [:]
    }

    func materialCount(inCourse courseId: String) throws -> Int {
        try database.queue.read { db in try LibraryActions.materialCount(inCourse: courseId, db: db) }
    }

    func updateCourse(_ course: Course) throws {
        try database.queue.write { db in try LibraryActions.updateCourse(course, db: db) }
        reload()
    }

    /// Hides a course without touching its data. Reversible, and the
    /// scanner reuses the same (still archived) row on re-import rather
    /// than resurrecting it as a new course.
    func setCourseArchived(_ courseId: String, archived: Bool) throws {
        try database.queue.write { db in
            try LibraryActions.setCourseArchived(courseId, archived: archived, db: db)
        }
        reload()
    }

    /// What a delete would actually remove, so the confirmation can say it
    /// in numbers. Cards are counted by deck membership, which also reaches
    /// hand-typed cards (see `LibraryActions.courseDeletionImpact`).
    func courseDeletionImpact(_ courseId: String) throws -> (materials: Int, cards: Int, reviews: Int) {
        try database.queue.read { db in try LibraryActions.courseDeletionImpact(courseId, db: db) }
    }

    /// Removes a course and everything derived from it. Notes in the vault
    /// are never touched -- this only clears what GRASP built from them,
    /// Marks a vault folder as never-to-be-imported: the next
    /// `scan(vaultRoot:)` skips it before it ever creates a `Material` or
    /// `Course` row for it, rather than merely hiding one that already
    /// exists (`setCourseArchived`) or deleting one that a plain rescan
    /// would just recreate.
    func excludeFolder(_ path: String) throws {
        try database.queue.write { db in
            try ExcludedFolder(folderPath: path).insert(db, onConflict: .ignore)
        }
        reload()
    }

    /// Reverses `excludeFolder` -- the folder is fair game again on the
    /// next scan. Reachable two ways: explicitly, from Settings' "Excluded
    /// Folders" list, or implicitly, by manually adding files back to that
    /// same folder (see `VaultScanner.importPaths`'s own un-exclude step) --
    /// deliberately choosing to bring content back in is as clear a signal
    /// as clicking a button for it.
    func includeFolder(_ path: String) throws {
        try database.queue.write { db in
            _ = try ExcludedFolder.deleteOne(db, key: path)
        }
        reload()
    }

    /// The only way a course is deleted: excludes its vault folder first
    /// (if it has one), so the next scan can never recreate it, then
    /// removes the course and everything derived from it. There's
    /// deliberately no "delete but let it come back": a course silently
    /// resurrecting on the next import reads as a bug.
    func removeCourseAndExclude(_ courseId: String) throws {
        try database.queue.write { db in try LibraryActions.removeCourseAndExclude(courseId, db: db) }
        reload()
    }

    func addManualCourse(name: String, code: String?, semesterId: String? = nil) throws {
        _ = try database.queue.write { db in
            try LibraryActions.addManualCourse(name: name, code: code, semesterId: semesterId, db: db)
        }
        reload()
    }

    /// A freeform timeline typed by hand ("Fall 2026", "Quarter 1"),
    /// reusing the vault's semester when the name matches one.
    @discardableResult
    func findOrCreateSemester(name: String) throws -> String {
        let id = try database.queue.write { db in try LibraryActions.findOrCreateSemester(name: name, db: db) }
        reload()
        return id
    }

    /// Courses grouped by semester (newest first) then unfiled, matching
    /// the exact order `SidebarView` already shows -- shared by every
    /// sheet that has to ask "which course?" without the sidebar visible.
    func coursePickerGroups() -> [(title: String, courses: [Course])] {
        var groups: [(title: String, courses: [Course])] = []
        for semester in semestersNewestFirst {
            let courses = coursesBySemester[semester.id] ?? []
            if !courses.isEmpty { groups.append((semester.name, courses)) }
        }
        if !unfiledCourses.isEmpty {
            groups.append(("No Timeline", unfiledCourses))
        }
        return groups
    }

    // MARK: - Decks (modules/units)

    /// Appends a hand-named deck after every parsed one in the course.
    @discardableResult
    func createDeck(courseId: String, name: String) throws -> String {
        let id = try database.queue.write { db in try LibraryActions.createDeck(courseId: courseId, name: name, db: db) }
        reload()
        return id
    }

    func renameDeck(_ deckId: String, name: String) throws {
        try database.queue.write { db in try LibraryActions.renameDeck(deckId, name: name, db: db) }
        reload()
    }

    /// Live cards in the deck, suspended ones included -- what a deletion
    /// confirmation should count.
    func deckCardCount(_ deckId: String) throws -> Int {
        try database.queue.read { db in try LibraryActions.deckCardCount(deckId, db: db) }
    }

    /// Removes a deck from view: its cards move to `migrateCardsTo`, or are
    /// soft-deleted when that's nil (never hard-deleted, which would take
    /// their study history with them).
    func deleteDeck(_ deckId: String, migrateCardsTo targetDeckId: String?) throws {
        let name = (try? deck(deckId))?.name ?? "Deck"
        let members = targetDeckId == nil ? [] : cardIds(inDeck: deckId)
        try database.queue.write { db in
            try LibraryActions.deleteDeck(deckId, migrateCardsTo: targetDeckId, db: db)
        }
        reload()
        postUndo("Deck \u{201C}\(name)\u{201D} deleted") { [weak self] in
            guard let self else { return }
            self.restoreDeck(deckId)
            // A deck deleted by moving its cards elsewhere gets them back.
            if !members.isEmpty { try? self.bulkMoveCards(members, toDeck: deckId) }
        }
    }

    /// Moves a card to the end of another deck. A card belongs to one deck
    /// by convention, so there's no source to look up; origin is untouched.
    func moveCard(_ cardId: String, toDeck targetDeckId: String) throws {
        try bulkMoveCards([cardId], toDeck: targetDeckId)
    }

    /// A card typed by hand: active, not a draft (see `CardActions.createManual`).
    @discardableResult
    func createManualCard(front: String, back: String, deckId: String) throws -> String {
        let id = try database.queue.write { db in
            try CardActions.createManual(front: front, back: back, deckId: deckId, db: db)
        }
        reload()
        return id
    }

    func runImport() async {
        guard !isImporting else { return }
        isImporting = true
        importError = nil
        defer { isImporting = false }
        guard notesLayout != .none else {
            importError = "Folder reading is off. Add files to a course by hand instead."
            return
        }
        guard !vaultPath.isEmpty else {
            importError = "Choose your notes folder in Settings first."
            return
        }
        let root = URL(fileURLWithPath: vaultPath)
        do {
            let asVault = notesLayout == .vault || (notesLayout == .automatic && VaultScanner.hasVaultLayout(root))
            let summary = asVault ? try await scanner.scan(vaultRoot: root)
                                  : try await scanner.scanFolders(root: root, timeframe: notesTimeframe)
            lastImportSummary = summary
            if !summary.errors.isEmpty {
                importError = summary.errors.first
            }
            scanForDuplicatesAfterImport()
        } catch {
            importError = PlainError.message(error, couldnt: "finish the import")
        }
        reload()
    }

    /// The manual counterpart to `runImport()`: files or folders the user
    /// picked by hand -- anywhere on disk, not necessarily under the vault
    /// -- imported straight into one course. This is what makes a
    /// manually-created course (no vault folder for `runImport()` to ever
    /// find) actually usable, and lets any course pick up a one-off file
    /// that never lived in Obsidian.
    @discardableResult
    func importFiles(_ urls: [URL], intoCourse courseId: String, intoDeck deckId: String? = nil) async -> ImportSummary {
        guard !isImporting else { return ImportSummary() }
        isImporting = true
        importError = nil
        defer { isImporting = false }
        let summary: ImportSummary
        do {
            summary = try await scanner.importPaths(urls, intoCourse: courseId, intoDeck: deckId)
            lastImportSummary = summary
            if !summary.errors.isEmpty {
                importError = summary.errors.first
            }
            scanForDuplicatesAfterImport()
        } catch {
            summary = ImportSummary()
            importError = PlainError.message(error, couldnt: "finish the import")
        }
        reload()
        return summary
    }
}

/// A flag GRASPCore's background loops can poll while the main actor sets
/// it -- Skip on AI test questions.
nonisolated final class SkipFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    func set(_ newValue: Bool) { lock.lock(); flag = newValue; lock.unlock() }
}
