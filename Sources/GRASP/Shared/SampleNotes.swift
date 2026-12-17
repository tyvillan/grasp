import Foundation
import SwiftUI
import GRDB
import GRASPCore

/// "Try sample notes": one short lecture a new student can study before
/// bringing in notes of their own. App only: it is written to a folder of its
/// own and read by the same `VaultScanner` as any folder, so nothing in
/// GRASPCore knows it is a sample.
///
/// It is an ordinary course, so it syncs like one, and so does removing it.
/// What marks it as the sample is its folder, which lives under
/// `rootFolderName` in the app's own support folder and never inside a notes
/// vault. The folder path is part of the course, so every device sees it.
nonisolated enum SampleNotes {
    /// The folder every sample sits in. Never a vault folder name, so a real
    /// course can't be taken for the sample or collide with it.
    static let rootFolderName = "GRASP Sample Notes"
    /// The course's name, which is its folder's name.
    static let courseName = "How Memory Works"
    /// "Lecture 1" becomes the deck's name.
    static let fileName = "Lecture-01_How-Memory-Works.md"

    /// The cards come from the bold terms. No dashes anywhere: this is UI text.
    static let lecture = """
# How Memory Works

## Key Terms

- **Retrieval practice**: recalling an answer from memory instead of rereading it, which makes that memory stronger each time.
- **Spacing effect**: reviews spread out over several days are remembered far longer than the same reviews packed into one sitting.
- **Forgetting curve**: the steady drop in what you can recall after learning something, steepest in the first few days.
- **Interleaving**: mixing different kinds of problems in one session, so you practice choosing the right method as well as using it.
- **Desirable difficulty**: effort that feels slower while you study but leads to better recall on the exam.
- **Elaboration**: explaining an idea in your own words and linking it to what you already know.
"""

    /// Whether a course is the sample, on any device: its folder sits in
    /// the sample folder.
    static func isSample(_ course: Course) -> Bool {
        isSample(folderPath: course.folderPath)
    }

    /// Whether to offer the sample. Only on an empty library, and never
    /// while a signed in profile is still waiting for its first sync: its
    /// real courses are on the way, and a sample loaded now would land in
    /// the synced library beside them.
    static func offersSample(libraryEmpty: Bool, signedIn: Bool, hasSynced: Bool) -> Bool {
        libraryEmpty && (!signedIn || hasSynced)
    }

    static func isSample(folderPath: String?) -> Bool {
        guard let folderPath else { return false }
        return folderPath.split(separator: "/").contains { $0 == rootFolderName }
    }

    /// Writes the lecture under `root/courseName/` and returns `root`, ready
    /// for `VaultScanner.scanFolders(root:)`, which makes one course of it.
    @discardableResult
    static func write(to root: URL) throws -> URL {
        let course = root.appendingPathComponent(courseName, isDirectory: true)
        try FileManager.default.createDirectory(at: course, withIntermediateDirectories: true)
        try Data(lecture.utf8).write(to: course.appendingPathComponent(fileName))
        return root
    }
}

enum SampleNotesError: LocalizedError {
    case notImported
    var errorDescription: String? { "The sample notes didn't come in as a course." }
}

extension AppStore {
    /// This profile's sample folder. One per profile, so two profiles on the
    /// same device never share a sample.
    func sampleNotesRoot() -> URL {
        AppPaths.supportDirectory()
            .appendingPathComponent(SampleNotes.rootFolderName, isDirectory: true)
            .appendingPathComponent(profile.id, isDirectory: true)
    }

    /// Whether Home, Today and Courses show the Try sample notes card.
    var offersSampleNotes: Bool {
        SampleNotes.offersSample(
            libraryEmpty: coursesBySemester.isEmpty,
            signedIn: sync?.account != nil,
            hasSynced: sync?.lastSyncedAt != nil
        )
    }

    /// The sample course, if this library has one.
    var sampleCourse: Course? {
        coursesBySemester.values.joined().first { SampleNotes.isSample($0) }
    }

    /// Imports the sample and makes its cards ready to study: they skip the
    /// draft review a real import asks for. No AI is used. Returns the
    /// sample's course and its deck.
    @discardableResult
    func loadSampleNotes(root: URL? = nil) async throws -> (courseId: String, deckId: String) {
        let root = root ?? sampleNotesRoot()
        do {
            try SampleNotes.write(to: root)
            _ = try await VaultScanner(database: database).scanFolders(root: root)
            // Compared resolved: the scanner may store the folder with its
            // links resolved ("/private/var" for "/var").
            let courseFolder = root.appendingPathComponent(SampleNotes.courseName, isDirectory: true)
                .resolvingSymlinksInPath().path
            let ids: (String, String)? = try await database.queue.write { db in
                let candidates = try Row.fetchAll(db, sql: "SELECT id, folderPath FROM course WHERE folderPath IS NOT NULL")
                guard let courseId: String = candidates.first(where: { row in
                        let path: String = row["folderPath"]
                        return SampleNotes.isSample(folderPath: path)
                            && URL(fileURLWithPath: path).resolvingSymlinksInPath().path == courseFolder
                    })?["id"],
                    let deckId = try String.fetchOne(db, sql: """
                        SELECT id FROM deck WHERE courseId = ? AND deletedAt IS NULL ORDER BY sortIndex LIMIT 1
                        """, arguments: [courseId])
                else { return nil }
                try Study.approveDrafts(inDecks: [deckId], db: db)
                return (courseId, deckId)
            }
            reload()
            guard let ids else { throw SampleNotesError.notImported }
            return (ids.0, ids.1)
        } catch {
            reload()
            throw error
        }
    }

    /// Removes the sample course and its folder in one tap, with an Undo
    /// that brings it back fresh. Unlike deleting a real course, its folder
    /// isn't excluded: it is never in a vault, and Undo imports it again.
    func removeSampleNotes(_ courseId: String, root: URL? = nil) {
        let root = root ?? sampleNotesRoot()
        let folderPath = (try? database.queue.read { db in
            try String.fetchOne(db, sql: "SELECT folderPath FROM course WHERE id = ?", arguments: [courseId])
        }) ?? nil
        guard SampleNotes.isSample(folderPath: folderPath) else { return }
        _ = try? database.queue.write { db in
            // Cards first: `card.materialId` is ON DELETE SET NULL, so
            // removing the course alone would strand them.
            try db.execute(sql: """
                DELETE FROM card WHERE id IN (
                    SELECT cardId FROM deckCard WHERE deckId IN (SELECT id FROM deck WHERE courseId = ?)
                ) OR materialId IN (SELECT id FROM material WHERE courseId = ?)
                """, arguments: [courseId, courseId])
            try db.execute(sql: "DELETE FROM course WHERE id = ?", arguments: [courseId])
        }
        try? FileManager.default.removeItem(at: root)
        reload()
        postUndo("Removed the sample notes.") { [weak self] in
            Task { _ = try? await self?.loadSampleNotes(root: root) }
        }
    }

    /// After the sample loads: the tour points at its deck's real controls,
    /// starting from the deck page's tabs.
    func startTutorialOnSampleDeck(deckId: String? = nil) {
        let index = tutorial.steps.firstIndex { $0.needsDeckPage } ?? 0
        tutorial.startedFromSample = true
        tutorial.sampleDeckId = deckId
        tutorial.start(at: index)
    }

    /// The welcome step's "Try sample notes": the tour covers the Home card
    /// on first launch, so it offers the same thing itself, then carries on
    /// from the deck page with the sample open behind it.
    func loadSampleFromTour(root: URL? = nil) async throws {
        let ids = try await loadSampleNotes(root: root)
        startTutorialOnSampleDeck(deckId: ids.deckId)
    }
}

/// The small "Sample" tag beside the sample course's name.
struct SampleTag: View {
    var body: some View {
        Text("Sample")
            .graspType(.meta)
            .foregroundStyle(GRASPColor.accent)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(GRASPColor.accentSoft, in: Capsule())
            .fixedSize()
            .accessibilityLabel("Sample course")
    }
}

/// The offer on an empty library: one button that loads the sample.
struct TrySampleNotesCard: View {
    @Environment(AppStore.self) private var store
    @State private var isLoading = false
    @State private var failure: String?
    /// Called with the sample's course and deck once it is in.
    let onLoaded: (_ courseId: String, _ deckId: String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("New here? Try sample notes")
                .graspType(.rowTitle)
                .foregroundStyle(GRASPColor.textPrimary)
            Text("Load one short lecture with six cards and see how Study, Learn and Test work. No AI needed. Remove it in one tap when you're done.")
                .graspType(.body)
                .foregroundStyle(GRASPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                guard !isLoading else { return }
                isLoading = true
                failure = nil
                Task {
                    do {
                        let ids = try await store.loadSampleNotes()
                        isLoading = false
                        onLoaded(ids.courseId, ids.deckId)
                    } catch {
                        isLoading = false
                        failure = PlainError.message(error, couldnt: "load the sample notes")
                    }
                }
            } label: {
                Text(isLoading ? "Loading sample…" : "Try sample notes")
            }
            .buttonStyle(GRASPProminentButton())
            .disabled(isLoading)
            if let failure {
                Text(failure)
                    .graspType(.meta)
                    .foregroundStyle(GRASPColor.rejected)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Across the top of the sample course: what it is, and the one tap that
/// removes it.
struct SampleCourseBar: View {
    @Environment(AppStore.self) private var store
    let courseId: String
    var onRemoved: () -> Void = {}

    var body: some View {
        HStack(spacing: 10) {
            SampleTag()
            Text("Sample notes to try GRASP with.")
                .graspType(.body)
                .foregroundStyle(GRASPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Remove sample") {
                store.removeSampleNotes(courseId)
                onRemoved()
            }
            .buttonStyle(GRASPQuietButton())
            .fixedSize()
        }
    }
}

#if DEBUG
/// Launch flags for screenshots of the sample without a tap (the headless
/// simulator has none). Debug builds only.
///   GRASP_LOAD_SAMPLE=1     load the sample on launch and start the tour on it
///   GRASP_REMOVE_SAMPLE=1   remove the sample, leaving the Undo notice up
/// On the iPhone set them with `SIMCTL_CHILD_` in front.
enum SampleDebug {
    @MainActor
    static func apply(to store: AppStore) async -> (courseId: String, deckId: String)? {
        let env = ProcessInfo.processInfo.environment
        if env["GRASP_REMOVE_SAMPLE"] == "1" {
            if let course = store.sampleCourse { store.removeSampleNotes(course.id) }
            return nil
        }
        guard env["GRASP_LOAD_SAMPLE"] == "1", store.sampleCourse == nil,
              let ids = try? await store.loadSampleNotes() else { return nil }
        store.startTutorialOnSampleDeck()
        return ids
    }
}
#endif
