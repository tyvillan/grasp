import Foundation
import GRASPCore
import GRDB
import SwiftCrossUI

/// Which term is "now", and ending one: the Mac's rules
/// (`CourseColors.swift`), so both apps file the same courses the same way.
nonisolated enum Terms {
    /// A real term ("fall-2026"), as opposed to a catch-all like "Other".
    static func isTerm(_ semester: Semester) -> Bool {
        semester.slug.range(of: #"^(spring|summer|fall|winter)-\d{4}$"#, options: .regularExpression) != nil
    }

    /// Chronological order read from the slug itself (2026 fall = 20263). Not
    /// `sortKey`: a term typed by hand gets the highest key there is, which
    /// "Other" already holds, so typed terms tie with it and with each other.
    static func order(_ semester: Semester) -> Int {
        guard isTerm(semester), let year = Int(semester.slug.suffix(4)) else { return 0 }
        let season = ["winter", "spring", "summer", "fall"].firstIndex { semester.slug.hasPrefix($0) } ?? 0
        return year * 10 + season
    }

    /// Notes outside any semester folder import into a semester with no name.
    /// Its courses are shown under "No timeline", never under a blank label.
    static func isUnnamed(_ semester: Semester) -> Bool {
        semester.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Every named semester: terms newest first, then the catch-all ones.
    static func newestFirst(_ semesters: [Semester]) -> [Semester] {
        let named = semesters.filter { !isUnnamed($0) }
        return named.filter(isTerm).sorted { order($0) > order($1) }
            + named.filter { !isTerm($0) }.sorted { $0.sortKey > $1.sortKey }
    }

    /// The term whose dates contain today, else the newest one. Nil once that
    /// one has been ended: an older term never becomes current on its own.
    /// `terms` are the ones with courses, newest first.
    static func current(of terms: [Semester], now: Date) -> Semester? {
        if let dated = terms.first(where: { term in
            guard let start = term.startsOn, let end = term.endsOn else { return false }
            return start <= now && now <= end
        }) { return dated }
        guard let newest = terms.first else { return nil }
        if let end = newest.endsOn, end <= now { return nil }
        return newest
    }

    /// The Mac's `EndTermCopy`.
    static func endMessage(courses: Int) -> String {
        let subject = courses == 1 ? "Its course moves" : "Its \(courses) courses move"
        return "\(subject) to Past terms. Nothing is deleted, and cards that are due still come up for review. "
            + "To stop a course's reviews, archive it."
    }
}

/// One label in the sidebar's course list and the courses under it.
struct CourseGroup: Identifiable {
    /// The one quiet control beside a term's label.
    enum Control { case end, makeCurrent }

    let id: String
    let title: String
    let courses: [Course]
    /// The semester behind the label; nil for "No timeline".
    var semester: Semester?
    var control: Control?
}

struct SidebarGroups {
    /// The current term (none once it has ended), catch-all groups like
    /// "Other", then courses with no timeline.
    var current: [CourseGroup] = []
    /// Every other term, newest first, behind the "Past terms" row.
    var past: [CourseGroup] = []
}

extension Library {
    /// Courses with no semester, and those of the semester with no name.
    private var unfiledCourses: [Course] {
        semesters.filter(Terms.isUnnamed).reduce(coursesBySemester[nil] ?? []) {
            $0 + (coursesBySemester[$1.id] ?? [])
        }
    }

    /// Every named semester that has courses, newest first.
    private var liveSemesters: [Semester] {
        Terms.newestFirst(semesters).filter { !(coursesBySemester[$0.id] ?? []).isEmpty }
    }

    /// Courses newest semester first, then "No Timeline", ended or not: the
    /// Mac's `coursePickerGroups`, for pickers and the calendar.
    var courseSections: [(title: String, courses: [Course])] {
        var sections = liveSemesters.map { (title: $0.name, courses: coursesBySemester[$0.id] ?? []) }
        let unfiled = unfiledCourses
        if !unfiled.isEmpty { sections.append((title: "No Timeline", courses: unfiled)) }
        return sections
    }

    /// The Mac sidebar's grouping (`SidebarView`).
    var sidebarGroups: SidebarGroups {
        let live = liveSemesters
        let terms = live.filter(Terms.isTerm)
        let currentTerm = Terms.current(of: terms, now: Date())
        func group(_ semester: Semester, _ control: CourseGroup.Control? = nil) -> CourseGroup {
            CourseGroup(id: semester.id, title: semester.name, courses: coursesBySemester[semester.id] ?? [],
                        semester: semester, control: control)
        }
        var groups = SidebarGroups()
        if let currentTerm { groups.current.append(group(currentTerm, .end)) }
        groups.current += live.filter { !Terms.isTerm($0) }.map { group($0) }
        let unfiled = unfiledCourses
        if !unfiled.isEmpty {
            groups.current.append(CourseGroup(id: "unfiled", title: "No timeline", courses: unfiled))
        }
        // Only the newest ended term can come back, and only while no newer
        // one has taken over.
        let reopenable = currentTerm == nil ? terms.first?.id : nil
        groups.past = terms.filter { $0.id != currentTerm?.id }
            .map { group($0, $0.id == reopenable ? .makeCurrent : nil) }
        return groups
    }

    /// Moves a term to Past terms by giving it an end date. Its courses,
    /// cards and schedule aren't touched. The date syncs with the term.
    func endTerm(_ semester: Semester) {
        setTermEnd(semester.id, to: Date())
    }

    /// Makes an ended term current again.
    func reopenTerm(_ semester: Semester) {
        setTermEnd(semester.id, to: nil)
    }

    private func setTermEnd(_ id: String, to date: Date?) {
        change { db in
            guard var semester = try Semester.fetchOne(db, key: id) else { return }
            semester.endsOn = date
            try semester.update(db)
        }
    }
}

/// "End Fall 2026?", with the Mac's wording.
struct EndTermSheet: View {
    let library: Library
    let group: CourseGroup
    let close: () -> Void

    var body: some View {
        GRASPSheet(eyebrow: "Past terms", title: "End \(group.title)?",
                   message: Terms.endMessage(courses: group.courses.count), width: 420, confirm: end) {
            EmptyView()
        } footer: {
            Spacer()
            GRASPButton("Cancel") { close() }
            GRASPButton("End semester", kind: .primary) { end() }
        }
    }

    private func end() {
        if let semester = group.semester { library.endTerm(semester) }
        close()
    }
}
