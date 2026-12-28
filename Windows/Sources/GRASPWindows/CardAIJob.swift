import Foundation
import GRASPCore
import Observation

/// One AI action on a deck's cards running in the background -- refine the
/// drafts, fill gaps, check one card -- with the progress its strip shows,
/// Stop, and a sentence saying what it did. Owned by `Library`, one per
/// course, so it survives switching decks.
@Observable
final class CardAIJob {
    private(set) var headline: String
    private(set) var fraction = 0.0
    private(set) var isFinished = false
    private(set) var result: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(headline: String) {
        self.headline = headline
    }

    func stop() { task?.cancel() }

    /// Runs `work` with the local model and the job's progress reporter;
    /// `work` returns the sentence to show when it's done.
    func run(library: Library, generator override: (any CardGenerator)? = nil,
             _ work: @escaping (any CardGenerator, GRASPDatabase) async -> String) {
        task = Task { [weak self] in
            guard let self else { return }
            let generator: any CardGenerator
            if let override { generator = override } else { generator = await CardGenerators.select() }
            guard await generator.isAvailable else {
                result = "Ollama isn't running, so nothing was changed. Settings shows its status."
                isFinished = true
                return
            }
            let progress = AIProgress { [weak self] snapshot in
                Task { @MainActor in
                    self?.fraction = snapshot.fraction
                    if let step = snapshot.step { self?.headline = step }
                }
            }
            let message = await AIProgress.$current.withValue(progress) {
                await work(generator, library.database)
            }
            library.overviewsChanged()
            result = Task.isCancelled ? "Stopped. " + message : message
            isFinished = true
        }
    }
}

extension Library {
    /// "Refine Drafts with AI": check each draft against its note, then
    /// reword what's left.
    func refineDeckWithAI(inDecks deckIds: [String], courseId: String?) {
        startCardJob("Checking drafts against your notes…", courseId: courseId) { generator, database in
            let summary = await CardAI.refineDeck(inDecks: deckIds, using: generator, database: database)
            if summary.isEmpty {
                return "Every draft checked out fine. Nothing read like assignment text, and nothing needed rewording."
            }
            var parts: [String] = []
            if !summary.context.refined.isEmpty {
                parts.append("rewrote \(summary.context.refined.count) from the notes (each can be reverted from the card)")
            }
            if !summary.context.removed.isEmpty {
                parts.append("removed \(summary.context.removed.count) that weren't real definitions")
            }
            if summary.wordingRefinedCount > 0 {
                parts.append("reworded \(summary.wordingRefinedCount)")
            }
            return "Done: " + parts.joined(separator: ", ") + "."
        }
    }

    /// "Fill Gaps with AI": new drafts for what the cards miss.
    func fillGapsWithAI(inDecks deckIds: [String], courseId: String?, perNote: Int, topic: String?) {
        startCardJob("Reading your notes for missing concepts…", courseId: courseId) { generator, database in
            let outcome = await CardAI.generateAdditionalCardsOutcome(
                inDecks: deckIds, maxPerNote: perNote, topic: topic, using: generator, database: database)
            return Self.fillGapsMessage(for: outcome, stopped: Task.isCancelled)
        }
    }

    /// What a "Fill gaps" run did. Only a run that looked and found nothing
    /// says "No gaps found"; anything that went wrong says so. A stopped run
    /// didn't finish looking (the job puts "Stopped." in front).
    nonisolated static func fillGapsMessage(for outcome: CardAI.AdditionalCardsOutcome, stopped: Bool) -> String {
        func cards(_ count: Int) -> String { "\(count) new card\(count == 1 ? "" : "s")" }
        switch outcome {
        case .added(let count):
            return "Added \(cards(count)), marked AI and waiting in Pending for your review."
        case .nothingToAdd where stopped, .failed(.generatorUnavailable) where stopped:
            return "No new cards were added."
        case .nothingToAdd:
            return "No gaps found. The notes' concepts are already covered by cards."
        case .failed(.generatorUnavailable):
            return "Couldn't look for gaps, because Ollama stopped answering. Settings shows its status."
        case .failed(.readFailed):
            return "Couldn't look for gaps, because GRASP couldn't read this deck's cards. Try again."
        case .failed(.noSourceNotes):
            return "None of these cards came from a note, so there is nothing to write new cards from."
        case .failed(.modelGaveNoAnswer(let reason)):
            return "Couldn't look for gaps, because the AI model didn't give a usable answer. \(reason) Try again."
        case .failed(.writeFailed(let created, _)):
            return (created > 0 ? "Added \(cards(created)), then stopped. " : "")
                + "Couldn't save the cards. Try again, and restart GRASP if it keeps happening."
        }
    }

    /// "Refine with AI" on one card.
    func refineCardWithAI(_ cardId: String, courseId: String?) {
        startCardJob("Checking this card against its note…", courseId: courseId) { generator, database in
            switch await CardAI.refineCard(cardId, using: generator, database: database) {
            case .refined: return "The card was refined. Revert AI Rewrite on the card undoes a rewrite from the notes."
            case .removed: return "The card was removed: its note doesn't support it as a real definition."
            case .unavailable: return "Nothing to change. The card already reads well against its note."
            }
        }
    }

    /// Settings' one-time sweep of every card against its note.
    func sweepAllCardsWithAI() {
        startCardJob("Checking every card against its note…", courseId: nil) { generator, database in
            let summary = await CardAI.sweepAllCards(using: generator, database: database)
            return summary.isEmpty
                ? "Every card checked out against its note."
                : "Rewrote \(summary.refined.count) and removed \(summary.removed.count). Rewrites can be reverted from each card."
        }
    }

    /// The same sweep, limited to the courses picked on the Library page.
    func sweepCardsWithAI(inCourses courseIds: Set<String>) {
        let headline = courseIds.count == 1 ? "Checking one course against its notes\u{2026}"
            : "Checking \(courseIds.count) courses against their notes\u{2026}"
        startCardJob(headline, courseId: nil) { generator, database in
            let summary = await CardAI.sweepCards(inCourses: courseIds, using: generator, database: database)
            return summary.isEmpty
                ? "Every card checked out against its note."
                : "Rewrote \(summary.refined.count) and removed \(summary.removed.count). Rewrites can be reverted from each card."
        }
    }

    func duplicateGroupsAcrossAllCourses() -> [CardAI.DuplicateGroup] {
        (try? database.queue.read { try CardAI.duplicateGroupsAcrossAllCourses(db: $0) }) ?? []
    }

    func duplicateGroups(inDecks deckIds: [String]) -> [CardAI.DuplicateGroup] {
        CardAI.duplicateGroups(cards(inDecks: deckIds))
    }

    func mergeDuplicates(_ merges: [DuplicateDetector.Merge]) {
        guard !merges.isEmpty else { return }
        try? database.queue.write { try DuplicateDetector.applyMerges(merges, db: $0) }
        overviewsChanged()
    }
}
