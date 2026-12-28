import Foundation
import GRDB
import Testing
@testable import GRASPCore

@Suite("Add files to a deck")
struct ImportIntoDeckTests {
    private let note = """
    Sunk cost
    A cost that has already been incurred and cannot be recovered by
    any future decision or action taken now, regardless of how the
    remaining choices in front of a person are ultimately weighed.
    """

    private func tempFile(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("grasp-into-deck-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try note.write(to: url, atomically: false, encoding: .utf8)
        return url
    }

    private func setup() async throws -> (GRASPDatabase, courseId: String, deckId: String) {
        let db = try GRASPDatabase.inMemory()
        let ids: (String, String) = try await db.queue.write { conn in
            let course = Course(semesterId: nil, name: "Systems")
            try course.insert(conn)
            let deck = Deck(courseId: course.id, name: "Missed Lecture", chapter: nil)
            try deck.insert(conn)
            return (course.id, deck.id)
        }
        return (db, ids.0, ids.1)
    }

    private func deckName(ofCardFronted front: String, db: GRASPDatabase) async throws -> String? {
        try await db.queue.read { conn in
            try String.fetchOne(conn, sql: """
                SELECT d.name FROM card c JOIN deckCard dc ON dc.cardId = c.id
                JOIN deck d ON d.id = dc.deckId WHERE c.front = ?
                """, arguments: [front])
        }
    }

    @Test("without a deck, cards go where the file's name says, as before")
    func defaultDeck() async throws {
        let (db, courseId, _) = try await setup()
        let scanner = VaultScanner(database: db)
        _ = try await scanner.importPaths([try tempFile("Lecture.md")], intoCourse: courseId)
        #expect(try await deckName(ofCardFronted: "Sunk cost", db: db) == "General")
    }

    @Test("with a deck, the file's cards land in that deck")
    func cardsLandInDeck() async throws {
        let (db, courseId, deckId) = try await setup()
        let scanner = VaultScanner(database: db)
        let summary = try await scanner.importPaths(
            [try tempFile("Lecture.md")], intoCourse: courseId, intoDeck: deckId)
        #expect(summary.cardsCreated == 1)
        #expect(try await deckName(ofCardFronted: "Sunk cost", db: db) == "Missed Lecture")
    }

    @Test("a file already imported into General moves its drafts when added to a deck")
    func reimportMovesDrafts() async throws {
        let (db, courseId, deckId) = try await setup()
        let scanner = VaultScanner(database: db)
        let url = try tempFile("Lecture.md")
        _ = try await scanner.importPaths([url], intoCourse: courseId)
        #expect(try await deckName(ofCardFronted: "Sunk cost", db: db) == "General")

        let again = try await scanner.importPaths([url], intoCourse: courseId, intoDeck: deckId)
        #expect(again.filesUnchanged == 0)
        #expect(try await deckName(ofCardFronted: "Sunk cost", db: db) == "Missed Lecture")
        let cards = try await db.queue.read { try Card.filter(Column("front") == "Sunk cost").fetchCount($0) }
        #expect(cards == 1)
    }

    @Test("a deck from another course is ignored, not written into")
    func wrongCourseDeckIgnored() async throws {
        let (db, courseId, _) = try await setup()
        let otherDeck = try await db.queue.write { conn -> String in
            let other = Course(semesterId: nil, name: "Other")
            try other.insert(conn)
            let deck = Deck(courseId: other.id, name: "Elsewhere", chapter: nil)
            try deck.insert(conn)
            return deck.id
        }
        let scanner = VaultScanner(database: db)
        _ = try await scanner.importPaths(
            [try tempFile("Lecture.md")], intoCourse: courseId, intoDeck: otherDeck)
        #expect(try await deckName(ofCardFronted: "Sunk cost", db: db) == "General")
    }
}

@Suite("Notes added to a deck count for its overview")
struct DeckMaterialOverviewTests {
    private let prose = """
    The lecture opened with a long discussion of how people respond to incentives in everyday life,
    walking through several stories without giving any definitions that a card could be made from,
    and closing with questions for the next class about choices, trade-offs and what gets given up.
    """

    private func file(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("grasp-deck-material-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try prose.write(to: url, atomically: false, encoding: .utf8)
        return url
    }

    private func setup() async throws -> (GRASPDatabase, courseId: String, deckId: String) {
        let db = try GRASPDatabase.inMemory()
        let ids: (String, String) = try await db.queue.write { conn in
            let course = Course(semesterId: nil, name: "Micro")
            try course.insert(conn)
            let deck = Deck(courseId: course.id, name: "Lesson 1")
            try deck.insert(conn)
            return (course.id, deck.id)
        }
        return (db, ids.0, ids.1)
    }

    @Test("a note added to a deck that gave no cards is still one of the deck's notes")
    func linkedNote() async throws {
        let (db, courseId, deckId) = try await setup()
        _ = try await VaultScanner(database: db).importPaths([try file("Lecture.md")], intoCourse: courseId, intoDeck: deckId)
        let cards = try await db.queue.read { try Card.fetchCount($0) }
        #expect(cards == 0)
        let materials = try await db.queue.read { try OverviewQueries.materials(forDecks: [deckId], db: $0) }
        #expect(materials.count == 1)
    }

    @Test("the same note added to the course, not to the deck, is not")
    func notLinked() async throws {
        let (db, courseId, deckId) = try await setup()
        _ = try await VaultScanner(database: db).importPaths([try file("Lecture.md")], intoCourse: courseId)
        let materials = try await db.queue.read { try OverviewQueries.materials(forDecks: [deckId], db: $0) }
        #expect(materials.isEmpty)
    }
}

@Suite("Overview badge counts notes added by hand")
struct DeckMaterialStatusTests {
    @Test("the deck's overview status counts a note that gave no cards")
    func statusCounts() async throws {
        let db = try GRASPDatabase.inMemory()
        let deckId: String = try await db.queue.write { conn in
            let course = Course(semesterId: nil, name: "Micro")
            try course.insert(conn)
            let deck = Deck(courseId: course.id, name: "Lesson 1")
            try deck.insert(conn)
            let material = Material(courseId: course.id, relativePath: "/v/a.md", kind: .markdown,
                                    contentHash: "h", title: "Note")
            try material.insert(conn)
            try conn.execute(sql: "INSERT INTO deckMaterial (deckId, materialId, addedAt) VALUES (?, ?, ?)",
                             arguments: [deck.id, material.id, Date()])
            return deck.id
        }
        let status = try await db.queue.read { try OverviewQueries.statusByDeck(db: $0) }
        #expect(status[deckId]?.materialCount == 1)
        #expect(status[deckId]?.overviewCount == 0)
    }
}

@Suite("Line endings on import")
struct LineEndingImportTests {
    private struct Imported: Equatable {
        var cards: [String]
        var texts: [String]
    }

    private let note = """
    ---
    type: lecture
    course: ECO 2023 / Microeconomics
    ---
    ## Key Terms

    - **Sunk cost** - a cost that has already been paid and cannot be recovered by any later decision.
    - **Marginal cost** - the added cost of producing one more unit of a good, given what is already made.

    Opportunity cost
    The value of the next best alternative that is given up when a
    person or a firm chooses one option over all of the others.

    """

    /// Writes the exact bytes to a file and imports it through the scanner.
    private func importFile(_ data: Data, named name: String) async throws -> Imported {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("grasp-line-endings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)

        let db = try GRASPDatabase.inMemory()
        let courseId = try await db.queue.write { conn -> String in
            let course = Course(semesterId: nil, name: "Microeconomics")
            try course.insert(conn)
            return course.id
        }
        let summary = try await VaultScanner(database: db).importPaths([url], intoCourse: courseId)
        #expect(summary.errors.isEmpty)
        return try await db.queue.read { conn in
            Imported(
                cards: try Card.fetchAll(conn).map { "\($0.front) | \($0.back)" }.sorted(),
                texts: try NoteText.fetchAll(conn).flatMap { [$0.raw, $0.reflowed] })
        }
    }

    @Test("a whole file imports the same with Windows, old Mac or BOM line endings",
          arguments: ["note.md", "note.txt"])
    func sameResultForEveryLineEnding(name: String) async throws {
        let crlf = note.replacingOccurrences(of: "\n", with: "\r\n")
        let cr = note.replacingOccurrences(of: "\n", with: "\r")
        let bom = Data([0xEF, 0xBB, 0xBF])

        let expected = try await importFile(Data(note.utf8), named: name)
        #expect(expected.cards.count == 3)
        #expect(!expected.texts.isEmpty)
        #expect(!expected.texts.contains { $0.contains("type: lecture") })

        #expect(try await importFile(Data(crlf.utf8), named: name) == expected)
        #expect(try await importFile(Data(cr.utf8), named: name) == expected)
        #expect(try await importFile(bom + Data(crlf.utf8), named: name) == expected)
    }
}
