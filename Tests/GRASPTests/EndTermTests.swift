import Foundation
import Testing
import GRDB
import GRASPCore
@testable import GRASP

/// Ending a term, and the term lists built around it. Everything runs in the
/// in-memory preview profile.
@MainActor
@Suite("Ending a term", .serialized)
struct EndTermTests {
    /// The shape of a real library: imported terms, "Other", and the unnamed
    /// semester the scanner makes for notes outside any semester folder.
    private func makeStore(withFall: Bool = true) throws -> AppStore {
        AIKeyStore.skipsKeychain = true
        let store = AppStore(profile: .preview)
        try store.database.queue.write { db in
            var rows = [("Spring 2026", "spring-2026", 20261), ("", "unknown", Int.max), ("Other", "other", Int.max)]
            if withFall { rows.append(("Fall 2026", "fall-2026", 20263)) }
            for (name, slug, key) in rows {
                let semester = Semester(id: slug, name: name, slug: slug, sortKey: key)
                try semester.insert(db)
                try Course(semesterId: slug, name: "Course in \(slug)").insert(db)
            }
        }
        store.reload()
        return store
    }

    private func term(_ store: AppStore, _ slug: String) throws -> Semester {
        try #require(store.semesters.first { $0.slug == slug })
    }

    @Test("ending the current term moves it to Past terms and touches nothing else")
    func ends() throws {
        let store = try makeStore()
        #expect(store.currentTerm?.slug == "fall-2026")
        try store.endTerm(try term(store, "fall-2026"))
        // Spring 2026 must not become current in its place.
        #expect(store.currentTerm == nil)
        #expect(store.pastTerms.map(\.slug) == ["fall-2026", "spring-2026"])
        #expect(store.courses(inSemester: "fall-2026").map(\.isArchived) == [false])
        #expect(store.undoNotice?.message == "Fall 2026 moved to Past terms")
    }

    @Test("Undo and Make current both bring the term back")
    func comesBack() throws {
        let store = try makeStore()
        try store.endTerm(try term(store, "fall-2026"))
        try #require(store.undoNotice).undo()
        #expect(store.currentTerm?.slug == "fall-2026")
        #expect(store.reopenableTerm == nil)

        try store.endTerm(try term(store, "fall-2026"))
        let reopenable = try #require(store.reopenableTerm)
        #expect(reopenable.slug == "fall-2026")
        try store.reopenTerm(reopenable)
        #expect(store.currentTerm?.slug == "fall-2026")
    }

    @Test("a term typed by hand sorts by its date, even beside Other")
    func typedTermsSort() throws {
        let store = try makeStore()
        // Typed out of order on purpose.
        let fall27 = try store.findOrCreateSemester(name: "Fall 2027")
        let spring27 = try store.findOrCreateSemester(name: "Spring 2027")
        #expect(store.semestersNewestFirst.map(\.name) == ["Fall 2027", "Spring 2027", "Fall 2026", "Spring 2026", "Other"])
        // A term with no courses never becomes current.
        #expect(store.currentTerm?.slug == "fall-2026")
        try store.addManualCourse(name: "Next class", code: nil, semesterId: spring27)
        #expect(store.currentTerm?.id == spring27)
        try store.addManualCourse(name: "Later class", code: nil, semesterId: fall27)
        #expect(store.currentTerm?.id == fall27)
        #expect(store.pastTerms.map(\.name) == ["Spring 2027", "Fall 2026", "Spring 2026"])
    }

    @Test("a new term takes over after the last one was ended")
    func nextTermTakesOver() throws {
        let store = try makeStore()
        try store.endTerm(try term(store, "fall-2026"))
        let spring27 = try store.findOrCreateSemester(name: "Spring 2027")
        try store.addManualCourse(name: "Next class", code: nil, semesterId: spring27)
        #expect(store.currentTerm?.id == spring27)
        #expect(store.reopenableTerm == nil)
    }

    @Test("the unnamed semester is never listed, and its courses show once, under No timeline")
    func unnamedSemester() throws {
        let store = try makeStore()
        #expect(!store.semestersNewestFirst.contains { $0.slug == "unknown" })
        #expect(store.nonTermSemesters.map(\.name) == ["Other"])
        #expect(store.unfiledCourses.map(\.name) == ["Course in unknown"])
        for groups in [store.coursePickerGroups(), store.libraryCourseGroups()] {
            #expect(groups.allSatisfy { !$0.title.isEmpty })
            #expect(groups.flatMap(\.courses).filter { $0.name == "Course in unknown" }.count == 1)
        }
    }

    @Test("the confirmation copy counts courses and has no dashes")
    func copy() {
        #expect(EndTermCopy.message(courses: 1).hasPrefix("Its course moves"))
        #expect(EndTermCopy.message(courses: 4).hasPrefix("Its 4 courses move"))
        for dash in ["--", " - ", "\u{2013}", "\u{2014}"] { #expect(!EndTermCopy.message(courses: 4).contains(dash)) }
    }
}
