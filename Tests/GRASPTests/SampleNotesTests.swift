import Foundation
import Testing
import GRDB
import GRASPCore
@testable import GRASP

/// "Try sample notes": an app-only course with its own folder, ready to
/// study with no AI, that removes in one tap and comes back on Undo.
@MainActor
@Suite("Sample notes", .serialized)
struct SampleNotesTests {
    private func makeStore() -> AppStore {
        AIKeyStore.skipsKeychain = true
        return AppStore(profile: .preview)
    }

    private func tempRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("grasp-sample-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(SampleNotes.rootFolderName, isDirectory: true)
            .appendingPathComponent("profile", isDirectory: true)
    }

    private func activeCardCount(_ store: AppStore, deckId: String) throws -> Int {
        try store.database.queue.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM card JOIN deckCard ON deckCard.cardId = card.id
                WHERE deckCard.deckId = ? AND card.status = 'active' AND card.deletedAt IS NULL
                """, arguments: [deckId]) ?? 0
        }
    }

    @Test("the sample text has no dashes, and its course name and folder are its own")
    func copyAndNames() {
        for dash in [" - ", "\u{2013}", "\u{2014}"] {
            #expect(!SampleNotes.lecture.contains(dash))
        }
        #expect(SampleNotes.courseName != "Matrix Theory")
        #expect(SampleNotes.courseName != SampleVault.courseFolder.split(separator: "/").last.map(String.init))
        #expect(!SampleVault.courseFolder.contains(SampleNotes.rootFolderName))
    }

    @Test("the card waits for a signed in profile's first sync, and shows otherwise on an empty library")
    func offeredOnlyWhenSafe() {
        // Local only: offered on an empty library, whether or not it ever synced.
        #expect(SampleNotes.offersSample(libraryEmpty: true, signedIn: false, hasSynced: false))
        #expect(SampleNotes.offersSample(libraryEmpty: true, signedIn: false, hasSynced: true))
        // Signed in on a new device: hidden until the first sync has finished.
        #expect(!SampleNotes.offersSample(libraryEmpty: true, signedIn: true, hasSynced: false))
        #expect(SampleNotes.offersSample(libraryEmpty: true, signedIn: true, hasSynced: true))
        // A library with courses never gets the card.
        for signedIn in [false, true] {
            for hasSynced in [false, true] {
                #expect(!SampleNotes.offersSample(libraryEmpty: false, signedIn: signedIn, hasSynced: hasSynced))
            }
        }
    }

    @Test("a local only store offers the sample until it has a course")
    func storeOffersSample() async throws {
        let store = makeStore()
        #expect(store.sync.account == nil)
        #expect(store.offersSampleNotes == store.coursesBySemester.isEmpty)
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent().deletingLastPathComponent()) }
        _ = try await store.loadSampleNotes(root: root)
        #expect(!store.offersSampleNotes)
    }

    @Test("loading makes one course with a deck of active cards, marked as the sample")
    func loads() async throws {
        let store = makeStore()
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent().deletingLastPathComponent()) }
        let ids = try await store.loadSampleNotes(root: root)
        let course = try #require(store.sampleCourse)
        #expect(course.id == ids.courseId)
        #expect(course.name == SampleNotes.courseName)
        #expect(SampleNotes.isSample(course))
        #expect(course.semesterId == nil)
        let deck = try #require(try store.deck(ids.deckId))
        #expect(deck.name == "Lecture 1")
        #expect(try activeCardCount(store, deckId: ids.deckId) == 6)
        let due = try store.dueCards(inDecks: [ids.deckId])
        #expect(due.count == 6)
        for card in due {
            #expect(!card.front.contains(" - ") && !card.back.contains(" - "))
        }
    }

    @Test("a real course is never taken for the sample")
    func realCourseIsNotSample() {
        #expect(!SampleNotes.isSample(folderPath: nil))
        #expect(!SampleNotes.isSample(folderPath: "/Users/me/Vault/College/Fall Semester 2026/Matrix Theory"))
        #expect(!SampleNotes.isSample(folderPath: "/Users/me/Notes/GRASP Sample Notes Backup/Bio"))
        #expect(SampleNotes.isSample(folderPath: "/Users/me/Library/Application Support/GRASP/GRASP Sample Notes/p1/How Memory Works"))
    }

    @Test("removing takes the course, its cards and its folder, and Undo brings it back")
    func removeAndUndo() async throws {
        let store = makeStore()
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent().deletingLastPathComponent()) }
        let ids = try await store.loadSampleNotes(root: root)
        store.removeSampleNotes(ids.courseId, root: root)
        #expect(store.sampleCourse == nil)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        let leftover = try await store.database.queue.read { db in
            (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM card") ?? -1,
             try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM course") ?? -1,
             try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM excludedFolder") ?? -1)
        }
        #expect(leftover.0 == 0 && leftover.1 == 0 && leftover.2 == 0)
        let notice = try #require(store.undoNotice)
        #expect(notice.message == "Removed the sample notes.")

        // Undo imports it again, fresh.
        let again = try await store.loadSampleNotes(root: root)
        #expect(store.sampleCourse?.id == again.courseId)
        #expect(try activeCardCount(store, deckId: again.deckId) == 6)
    }

    @Test("with sync on, removing queues a delete for every row it took, cascades included")
    func removeIsQueuedForSync() async throws {
        let store = makeStore()
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent().deletingLastPathComponent()) }
        try await store.database.queue.write { db in
            try db.execute(sql: "UPDATE syncState SET enabled = 1, applyingRemote = 0 WHERE id = 1")
        }
        let ids = try await store.loadSampleNotes(root: root)
        let before = try await store.database.queue.write { db -> [String: Set<String>] in
            let rows: [String: Set<String>] = [
                "course": [ids.courseId],
                "deck": Set(try String.fetchAll(db, sql: "SELECT id FROM deck WHERE courseId = ?", arguments: [ids.courseId])),
                "material": Set(try String.fetchAll(db, sql: "SELECT id FROM material WHERE courseId = ?", arguments: [ids.courseId])),
                "card": Set(try String.fetchAll(db, sql: """
                    SELECT cardId FROM deckCard WHERE deckId IN (SELECT id FROM deck WHERE courseId = ?)
                    """, arguments: [ids.courseId])),
            ]
            // Start from an empty outbox, as if the load had already synced.
            try db.execute(sql: "DELETE FROM syncOutbox")
            return rows
        }
        #expect(before["card"]?.count == 6)
        #expect(before["deck"]?.isEmpty == false && before["material"]?.isEmpty == false)

        store.removeSampleNotes(ids.courseId, root: root)

        let (queued, remaining) = try await store.database.queue.read { db -> ([String: Set<String>], Int) in
            var queued: [String: Set<String>] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT tableName, rowKey FROM syncOutbox") {
                queued[row["tableName"], default: []].insert(row["rowKey"])
            }
            let remaining = try Int.fetchOne(db, sql: """
                SELECT (SELECT COUNT(*) FROM course) + (SELECT COUNT(*) FROM deck)
                     + (SELECT COUNT(*) FROM material) + (SELECT COUNT(*) FROM card)
                """) ?? -1
            return (queued, remaining)
        }
        // Every removed row is queued, and none of them still exists, so the
        // push sends each one as a deletion (a queued row with no data).
        for (table, keys) in before {
            #expect(keys.isSubset(of: queued[table] ?? []), "\(table) deletions not queued")
        }
        #expect(queued["deckCard"]?.count == 6)
        #expect(remaining == 0)
    }

    @Test("remove only ever removes the sample")
    func removeIgnoresRealCourse() throws {
        let store = makeStore()
        let now = "2026-12-16 12:00:00.000"
        try store.database.queue.write { db in
            try db.execute(sql: """
                INSERT INTO course(id,name,folderPath,sortIndex,isArchived,createdAt,updatedAt)
                VALUES ('real','Matrix Theory','/Vault/College/Fall Semester 2026/Matrix Theory',0,0,'\(now)','\(now)')
                """)
        }
        store.removeSampleNotes("real", root: tempRoot())
        let count = try store.database.queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM course") }
        #expect(count == 1)
        #expect(store.undoNotice == nil)
    }

    @Test("the tour starts on the deck page's controls")
    func tourStartsOnDeck() {
        let store = makeStore()
        defer { store.preferences.removeObject(forKey: TutorialSeenStore.key) }
        store.startTutorialOnSampleDeck()
        #expect(store.tutorial.isActive)
        #expect(store.tutorial.current.needsDeckPage)
        #expect(store.tutorial.current.id == "tabs")
        store.tutorial.skip()
    }

    @Test("on first launch the tour's welcome step can load the sample and carry on from its deck")
    func tourLoadsSample() async throws {
        let store = makeStore()
        defer { store.preferences.removeObject(forKey: TutorialSeenStore.key) }
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent().deletingLastPathComponent()) }
        // A first launch: the tour opens on Welcome, covering the Home card.
        store.preferences.removeObject(forKey: TutorialSeenStore.key)
        store.tutorial.launchIfFirstTime(libraryHasData: false, linkedToAccount: false)
        #expect(store.tutorial.isActive && store.tutorial.isFirst)
        #expect(store.offersSampleNotes)

        try await store.loadSampleFromTour(root: root)
        let course = try #require(store.sampleCourse)
        #expect(store.tutorial.isActive)
        #expect(store.tutorial.current.id == "tabs")
        #expect(store.tutorial.startedFromSample)
        let deckId = try #require(store.tutorial.sampleDeckId)
        #expect(try store.deck(deckId)?.courseId == course.id)
        #expect(!store.offersSampleNotes)
        store.tutorial.skip()
    }
}
