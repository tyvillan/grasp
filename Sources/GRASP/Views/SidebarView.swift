import SwiftUI
import GRASPCore

/// The four places (Home, Calendar, Study guides, Library), then the current
/// term's courses with their full names and color dots, then catch-all
/// groups like Side Lectures, then every past term folded into one row.
/// The profile sits at the bottom.
///
/// Drawn by hand rather than as a `List` so selection can be GRASP's own: a
/// yellow bar that slides between rows (`matchedGeometryEffect`) and a bold
/// label, instead of the system's blue pill. Home, Calendar, Study guides
/// and Library share the one selection binding with the courses through
/// `ContentView`'s sentinel routes.
struct SidebarView: View {
    @Environment(AppStore.self) private var store
    @Binding var selectedCourseId: String?

    @State private var editingCourse: Course?
    @State private var deletingCourse: Course?
    @State private var endingTerm: Semester?
    @AppStorage("sidebarPastTermsOpen") private var pastTermsOpen = false
    @AppStorage("sidebarArchivedOpen") private var archivedOpen = false
    @Namespace private var selection
    @State private var draggingCourseId: String?
    @State private var courseTargetId: String?
    @State private var courseOrders: [String: [String]] = [:]

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    placeRow(.home, "Home", route: ContentView.homeRoute)
                    placeRow(.calendar, "Calendar", route: ContentView.calendarRoute)
                    placeRow(.studyGuides, "Study guides", route: ContentView.studyGuideRoute)
                    placeRow(.library, "Library", route: ContentView.libraryRoute)

                    if let term = store.currentTerm {
                        termLabel(term.name, action: "End semester", accessibility: "End \(term.name)") { endingTerm = term }
                        ForEach(ordered(store.courses(inSemester: term.id), group: term.id)) { courseRow($0, group: term.id, in: store.courses(inSemester: term.id)) }
                    }

                    ForEach(store.nonTermSemesters) { semester in
                        groupLabel(semester.name)
                        ForEach(ordered(store.courses(inSemester: semester.id), group: semester.id)) { courseRow($0, group: semester.id, in: store.courses(inSemester: semester.id)) }
                    }
                    if !store.unfiledCourses.isEmpty {
                        groupLabel("No timeline")
                        ForEach(ordered(store.unfiledCourses, group: "unfiled")) { courseRow($0, group: "unfiled", in: store.unfiledCourses) }
                    }

                    pastTerms
                    archived
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 16)
                .animation(Motion.thumb, value: selectedCourseId)
                // `pastTermsOpen` is stored in defaults, which drops the
                // surrounding `withAnimation`, so the list animates here.
                .animation(Motion.glideInOut, value: pastTermsOpen)
                .animation(Motion.glideInOut, value: archivedOpen)
            }
            .scrollIndicators(.never)

            Rectangle().fill(GRASPColor.hairline).frame(height: 1).padding(.horizontal, 16)
            FeedbackFooterButton()
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            ProfileMenuButton(showsName: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(GRASPColor.surface)
        .task { store.assignCourseColorsIfNeeded() }
        .onChange(of: store.revision) { store.assignCourseColorsIfNeeded() }
        .sheet(item: $editingCourse) { course in
            CourseEditSheet(course: course)
        }
        .endTermConfirmation($endingTerm)
        .courseDeleteConfirmation($deletingCourse) { deletedId in
            if selectedCourseId == deletedId { selectedCourseId = ContentView.homeRoute }
        }
    }

    // MARK: - Rows

    private func placeRow(_ glyph: SidebarGlyph, _ title: String, route: String) -> some View {
        SidebarRow(isSelected: isSelected(route), namespace: selection) { hovering in
            SidebarIcon(glyph: glyph, isHovering: hovering)
            Text(title)
        } action: {
            selectedCourseId = route
        }
    }

    private func isSelected(_ id: String) -> Bool {
        (selectedCourseId ?? ContentView.homeRoute) == id
    }

    private func orderKey(_ group: String) -> String { "courseOrder.\(group)" }

    private func order(for group: String) -> [String] {
        courseOrders[group] ?? ListOrder.load(orderKey(group))
    }

    private func ordered(_ courses: [Course], group: String) -> [Course] {
        ListOrder.apply(courses, saved: order(for: group))
    }

    /// Where the dragged course would land relative to `id`, within one term.
    private func indicatorEdge(for id: String, group: String, in courses: [Course]) -> VerticalEdge? {
        guard courseTargetId == id, let dragging = draggingCourseId, dragging != id else { return nil }
        let ids = ordered(courses, group: group).map(\.id)
        guard let from = ids.firstIndex(of: dragging), let to = ids.firstIndex(of: id) else { return nil }
        return from < to ? .bottom : .top
    }

    private func reorder(_ droppedId: String, onto target: String, group: String, in courses: [Course]) {
        let current = ordered(courses, group: group).map(\.id)
        let updated = DeckCustomOrder.moving(droppedId, onto: target, in: current)
        guard updated != current else { return }
        courseOrders[group] = updated
        ListOrder.save(updated, key: orderKey(group))
    }

    private func courseRow(_ course: Course, group: String, in courses: [Course]) -> some View {
        SidebarRow(isSelected: isSelected(course.id), namespace: selection,
                   dropIndicator: indicatorEdge(for: course.id, group: group, in: courses)) { hovering in
            CourseDot(color: store.courseColor(course), size: 8)
                .scaleEffect(hovering && !Motion.isReduced ? 1.3 : 1)
                .animation(Motion.bouncy, value: hovering)
                .frame(width: 20)
            if SampleNotes.isSample(course) {
                // The tag beside the name when both fit on one line, under
                // it when not, so the name never breaks word by word.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        Text(course.name).fixedSize()
                        SampleTag()
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(course.name)
                            .fixedSize(horizontal: false, vertical: true)
                        SampleTag()
                    }
                }
            } else {
                Text(course.name)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } action: {
            selectedCourseId = course.id
        }
        .help(course.code.map { "\(course.name) (\($0))" } ?? course.name)
        .rowActions(inline: true) {
            CourseContextMenu(
                course: course,
                onEdit: { editingCourse = course },
                onArchive: {
                    // Archiving hides a course from the sidebar, so leaving
                    // it selected would strand the detail pane on a course
                    // with no row to show it as selected.
                    let isArchiving = !course.isArchived
                    try? store.setCourseArchived(course.id, archived: isArchiving)
                    if isArchiving, selectedCourseId == course.id {
                        selectedCourseId = ContentView.homeRoute
                    }
                },
                onDelete: { deletingCourse = course }
            )
        }
        .modifier(ReorderDrag(
            enabled: true, deckId: course.id,
            dragging: $draggingCourseId, target: $courseTargetId,
            onMove: { reorder($0, onto: course.id, group: group, in: courses) }))
    }

    private func groupLabel(_ text: String) -> some View {
        SectionLabel(text)
            .padding(.leading, 10)
            .padding(.top, 22)
            .padding(.bottom, 6)
    }

    /// A term's label with one quiet text button at its trailing edge.
    private func termLabel(_ text: String, action: String, accessibility: String, perform: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            SectionLabel(text)
            Spacer(minLength: 4)
            Button(action, action: perform)
                .buttonStyle(.plain)
                .font(.graspUI(size: 12, weight: .medium))
                .foregroundStyle(GRASPColor.textSecondary)
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel(accessibility)
        }
        .padding(.horizontal, 10)
        .padding(.top, 22)
        .padding(.bottom, 6)
    }

    /// Every older term behind one row. Opens in place; a selected course
    /// inside it keeps it open.
    @ViewBuilder
    private var pastTerms: some View {
        let terms = store.pastTerms
        if !terms.isEmpty {
            let count = terms.reduce(0) { $0 + store.courses(inSemester: $1.id).count }
            let containsSelection = terms.contains { term in
                store.courses(inSemester: term.id).contains { $0.id == selectedCourseId }
            }
            let open = pastTermsOpen || containsSelection
            Button {
                withAnimation(Motion.snappy) { pastTermsOpen.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.graspUI(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text("Past terms")
                    Spacer(minLength: 6)
                    Text("\(count) course\(count == 1 ? "" : "s")")
                        .monospacedDigit()
                }
                .font(.graspUI(size: 13))
                .foregroundStyle(GRASPColor.textTertiary)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 18)
            .accessibilityLabel(open ? "Hide past terms" : "Show past terms, \(count) courses")

            if open {
                // One container, so the whole list arrives as a single
                // fade-and-rise rather than row by row.
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(terms) { term in
                        if term.id == store.reopenableTerm?.id {
                            termLabel(term.name, action: "Make current", accessibility: "Make \(term.name) current again") {
                                try? store.reopenTerm(term)
                            }
                        } else {
                            groupLabel(term.name)
                        }
                        ForEach(ordered(store.courses(inSemester: term.id), group: term.id)) { courseRow($0, group: term.id, in: store.courses(inSemester: term.id)) }
                    }
                }
                .transition(Motion.slide(from: .top, distance: 8))
            }
        }
    }
}

extension SidebarView {
    /// Archived courses behind one row under Past terms, so they stay one
    /// click away without crowding the term lists. A selected archived
    /// course keeps it open; its menu has Unarchive.
    @ViewBuilder
    var archived: some View {
        let courses = store.archivedCourses
        if !courses.isEmpty {
            let open = archivedOpen || courses.contains { $0.id == selectedCourseId }
            Button {
                withAnimation(Motion.snappy) { archivedOpen.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.graspUI(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text("Archived")
                    Spacer(minLength: 6)
                    Text("\(courses.count) course\(courses.count == 1 ? "" : "s")")
                        .monospacedDigit()
                }
                .font(.graspUI(size: 13))
                .foregroundStyle(GRASPColor.textTertiary)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, store.pastTerms.isEmpty ? 18 : 0)
            .accessibilityLabel(open ? "Hide archived courses" : "Show archived courses, \(courses.count)")

            if open {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(ordered(courses, group: "archived")) { courseRow($0, group: "archived", in: courses) }
                }
                .padding(.top, 4)
                .transition(Motion.slide(from: .top, distance: 8))
            }
        }
    }
}

/// One sidebar row: content on the left, the sliding yellow bar when
/// selected, a raised fill on hover.
private struct SidebarRow<Label: View>: View {
    let isSelected: Bool
    let namespace: Namespace.ID
    var dropIndicator: VerticalEdge?
    @ViewBuilder let label: (_ hovering: Bool) -> Label
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        // A tap gesture, not a Button, so the row can also be dragged.
        HStack(spacing: 12) {
            label(hovering)
        }
            .font(.graspUI(size: 14, weight: isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? GRASPColor.textPrimary : GRASPColor.textSecondary)
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .leading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(hovering && !isSelected ? GRASPColor.surfaceRaised : .clear)
            }
            .overlay(alignment: .leading) {
                if isSelected {
                    Capsule()
                        .fill(GRASPColor.brand)
                        .frame(width: 3, height: 20)
                        .offset(x: -6)
                        .matchedGeometryEffect(id: "sidebar-selection", in: namespace)
                }
            }
            .overlay(alignment: dropIndicator == .top ? .top : .bottom) {
                if dropIndicator != nil {
                    Capsule().fill(GRASPColor.brand)
                        .frame(height: 3)
                        .padding(.horizontal, 6)
                        .offset(y: dropIndicator == .top ? -2 : 2)
                }
            }
            .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction(.default, action)
    }
}

/// "Send feedback", quiet, just above the profile button at the bottom of the sidebar.
private struct FeedbackFooterButton: View {
    @State private var hovering = false

    var body: some View {
        Button { FeedbackLauncher.open() } label: {
            HStack(spacing: 8) {
                Image(systemName: "bubble.left.and.text.bubble.right")
                    .font(.graspUI(size: 12.5, weight: .medium))
                Text("Send feedback")
                    .font(.graspUI(size: 13, weight: .medium))
            }
            .foregroundStyle(hovering ? GRASPColor.textPrimary : GRASPColor.textSecondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Tell us what's working, what's confusing, or what you wish it did")
        .accessibilityLabel("Send feedback")
    }
}
