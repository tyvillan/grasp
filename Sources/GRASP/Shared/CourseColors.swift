import SwiftUI
import GRASPCore
import GRDB

/// Which term is "now", and each course's color. Course colors are
/// secondary to the brand: one hue per course in the current term, shown on
/// sidebar dots and Calendar events, never on Home.
extension AppStore {
    /// A real term ("fall-2026"), as opposed to a catch-all like "Other".
    static func isTerm(_ semester: Semester) -> Bool {
        semester.slug.range(of: #"^(spring|summer|fall|winter)-\d{4}$"#, options: .regularExpression) != nil
    }

    /// Chronological order read from the slug itself (2026 fall = 20263), the
    /// scheme the vault scanner uses. Not `sortKey`: a term typed by hand gets
    /// "the highest key plus one", and "Other" already holds the highest
    /// integer there is, so typed terms all tie with it and with each other.
    static func termOrder(_ semester: Semester) -> Int? {
        guard isTerm(semester), let year = Int(semester.slug.suffix(4)) else { return nil }
        let season = ["winter", "spring", "summer", "fall"].firstIndex { semester.slug.hasPrefix($0) } ?? 0
        return year * 10 + season
    }

    /// Notes outside any semester folder import into a semester with no name.
    /// Its courses are shown under "No timeline", never as a blank label.
    static func isUnnamed(_ semester: Semester) -> Bool {
        semester.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Every named semester: terms newest first, then the catch-all ones.
    var semestersNewestFirst: [Semester] {
        let named = semesters.filter { !Self.isUnnamed($0) }
        let terms = named.filter(Self.isTerm).sorted { (Self.termOrder($0) ?? 0) > (Self.termOrder($1) ?? 0) }
        return terms + named.filter { !Self.isTerm($0) }.sorted { $0.sortKey > $1.sortKey }
    }

    private var termsWithCourses: [Semester] {
        semestersNewestFirst.filter { Self.isTerm($0) && !courses(inSemester: $0.id).isEmpty }
    }

    /// The term whose dates contain today, else the newest term that has
    /// courses. Nil once that term has been ended and no newer one has
    /// courses: an older term never becomes current again on its own.
    var currentTerm: Semester? {
        let now = Date()
        let terms = termsWithCourses
        if let dated = terms.first(where: { term in
            guard let start = term.startsOn, let end = term.endsOn else { return false }
            return start <= now && now <= end
        }) { return dated }
        guard let newest = terms.first else { return nil }
        if let end = newest.endsOn, end <= now { return nil }
        return newest
    }

    /// Terms other than the current one, newest first.
    var pastTerms: [Semester] {
        let current = currentTerm?.id
        return termsWithCourses.filter { $0.id != current }
    }

    /// The ended term that "Make current again" can bring back: only the
    /// newest one, and only while no newer term has taken over.
    var reopenableTerm: Semester? {
        currentTerm == nil ? termsWithCourses.first : nil
    }

    /// Catch-all groups ("Other", side lectures) that aren't terms.
    var nonTermSemesters: [Semester] {
        semestersNewestFirst.filter { !Self.isTerm($0) && !courses(inSemester: $0.id).isEmpty }
    }

    // MARK: - Ending a term

    /// Moves a term to Past terms by giving it an end date. Its courses,
    /// cards and schedule aren't touched. The date syncs with the term.
    func endTerm(_ semester: Semester, on date: Date = Date()) throws {
        try setTermEnd(semester.id, to: date)
        let previous = semester.endsOn
        postUndo("\(semester.name) moved to Past terms") { [weak self] in
            try? self?.setTermEnd(semester.id, to: previous)
        }
    }

    func reopenTerm(_ semester: Semester) throws {
        try setTermEnd(semester.id, to: nil)
    }

    private func setTermEnd(_ id: String, to date: Date?) throws {
        try database.queue.write { db in
            guard var semester = try Semester.fetchOne(db, key: id) else { return }
            semester.endsOn = date
            try semester.update(db)
        }
        reload()
    }

    /// A course's color: the one chosen for it, else the palette slot for
    /// its position in its term, so a past term reads consistently too.
    func courseColor(_ course: Course) -> Color {
        if let hex = course.colorHex { return CoursePalette.color(hex: hex) }
        // Outside a term (Side Lectures, no timeline) there's no set of
        // siblings to tell apart, and a borrowed hue would clash with the
        // current term's: a neutral dot.
        guard let semester = semesters.first(where: { $0.id == course.semesterId }), Self.isTerm(semester)
        else { return GRASPColor.textTertiary }
        let siblings = courses(inSemester: course.semesterId)
        let index = siblings.firstIndex { $0.id == course.id } ?? 0
        return CoursePalette.slots[index % CoursePalette.slots.count].color
    }

    func courseColor(id courseId: String?) -> Color? {
        guard let courseId,
              let course = coursesBySemester.values.joined().first(where: { $0.id == courseId })
        else { return nil }
        return courseColor(course)
    }

    /// Gives every current-term course without a color the next unused
    /// palette slot, in order, and saves it -- so a course keeps its color
    /// when another is added. Never reuses a color within the term.
    func assignCourseColorsIfNeeded() {
        guard let term = currentTerm else { return }
        let courses = courses(inSemester: term.id).filter { !$0.isArchived }
        var used = Set(courses.compactMap { $0.colorHex?.uppercased() })
        for var course in courses where course.colorHex == nil {
            guard let slot = CoursePalette.slots.first(where: { !used.contains($0.hex) }) else { return }
            used.insert(slot.hex)
            course.colorHex = slot.hex
            try? updateCourse(course)
        }
    }
}
