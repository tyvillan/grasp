import SwiftUI
import GRASPCore

/// Every course, grouped by semester, with what's due in each.
struct CoursesView: View {
    @Environment(AppStore.self) private var store
    @State private var openedCourse: Course?
    @State private var importing = false
    @State private var endingTerm: Semester?
    @AppStorage("coursesPastTermsOpen") private var pastTermsOpen = false

    var body: some View {
        List {
            if store.semesters.isEmpty && store.coursesBySemester.isEmpty {
                ContentUnavailableView(
                    "No courses yet",
                    systemImage: "tray",
                    description: Text(store.sync.account == nil
                        ? "Sign in from Settings to bring your library over from your Mac."
                        : "Your library is on its way. It appears here as soon as it has synced.")
                )
                if store.offersSampleNotes {
                    Section {
                        TrySampleNotesCard { _, _ in store.startTutorialOnSampleDeck() }
                            .padding(.vertical, 6)
                    }
                    .graspSection()
                }
            }
            Section {
                NavigationLink {
                    StudyGuideHubView(standalone: false) { target in
                        switch target {
                        case .exam(let courseId, let examEventId):
                            ExamScreen(courseId: courseId, examEventId: examEventId)
                        case .practice(let courseId, let guideId):
                            ExamScreen(courseId: courseId, examEventId: "", practiceGuideId: guideId)
                        }
                    }
                } label: {
                    Label("Study Guides", systemImage: "graduationcap")
                        .graspType(.rowTitle)
                }
            }
            .graspSection()
            if let term = store.currentTerm {
                Section {
                    courseRows(store.courses(inSemester: term.id))
                } header: {
                    termHeader(term.name, action: "End semester", accessibility: "End \(term.name)") { endingTerm = term }
                }
                .graspSection()
            }
            ForEach(store.nonTermSemesters) { semester in
                Section(semester.name) { courseRows(store.courses(inSemester: semester.id)) }
                    .graspSection()
            }
            if !store.unfiledCourses.isEmpty {
                Section("No timeline") { courseRows(store.unfiledCourses) }
                    .graspSection()
            }
            pastTerms
        }
        .graspList()
        .tutorialTrailingBarTarget(.importNotes, width: 44)
        .navigationTitle("Courses")
        .navigationDestination(item: $openedCourse) { CourseView(course: $0) }
        .onAppear {
            guard openedCourse == nil, let name = DebugLaunch.course else { return }
            openedCourse = store.coursesBySemester.values.joined().first { $0.name == name }
        }
        .refreshable { store.sync.syncNow() }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { SyncIndicator() }
            ToolbarItem(placement: .topBarTrailing) {
                Button { importing = true } label: { Label("Import Notes", systemImage: "square.and.arrow.down") }
            }
        }
        .sheet(isPresented: $importing) { ImportScreen() }
        .endTermConfirmation($endingTerm)
    }

    private func courseRows(_ courses: [Course]) -> some View {
        ForEach(courses) { course in
            NavigationLink {
                CourseView(course: course)
            } label: {
                CourseRow(course: course, counts: counts(for: course))
            }
        }
    }

    private func termHeader(_ title: String, action: String, accessibility: String, perform: @escaping () -> Void) -> some View {
        HStack {
            Text(title)
            Spacer()
            Button(action, action: perform)
                .font(.graspUI(size: 13, weight: .medium))
                .foregroundStyle(GRASPColor.textSecondary)
                .textCase(nil)
                .accessibilityLabel(accessibility)
        }
    }

    /// Every older term behind one row, like the Mac sidebar.
    @ViewBuilder
    private var pastTerms: some View {
        let terms = store.pastTerms
        if !terms.isEmpty {
            let count = terms.reduce(0) { $0 + store.courses(inSemester: $1.id).count }
            Section {
                Button {
                    withAnimation(Motion.snappy) { pastTermsOpen.toggle() }
                } label: {
                    HStack {
                        Text("Past terms").graspType(.rowTitle).foregroundStyle(GRASPColor.textPrimary)
                        Spacer()
                        Text("\(count) course\(count == 1 ? "" : "s")")
                            .graspType(.meta).foregroundStyle(GRASPColor.textTertiary)
                        Image(systemName: "chevron.right")
                            .font(.graspUI(size: 12, weight: .semibold))
                            .foregroundStyle(GRASPColor.textTertiary)
                            .rotationEffect(.degrees(pastTermsOpen ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(pastTermsOpen ? "Hide past terms" : "Show past terms, \(count) courses")
            }
            .graspSection()
            if pastTermsOpen {
                ForEach(terms) { term in
                    Section {
                        courseRows(store.courses(inSemester: term.id))
                    } header: {
                        if term.id == store.reopenableTerm?.id {
                            termHeader(term.name, action: "Make current", accessibility: "Make \(term.name) current again") {
                                try? store.reopenTerm(term)
                            }
                        } else {
                            Text(term.name)
                        }
                    }
                    .graspSection()
                }
            }
        }
    }

    private func counts(for course: Course) -> (cards: Int, due: Int) {
        let decks = (try? store.decks(inCourse: course.id)) ?? []
        return decks.reduce((0, 0)) { total, deck in
            let c = store.deckCounts[deck.id] ?? (0, 0)
            return (total.0 + c.cardCount, total.1 + c.dueCount)
        }
    }
}

private struct CourseRow: View {
    let course: Course
    let counts: (cards: Int, due: Int)

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(course.name).graspType(.rowTitle).foregroundStyle(GRASPColor.textPrimary)
                    if SampleNotes.isSample(course) { SampleTag() }
                }
                Text("\(counts.cards) cards" + (course.code.map { " · \($0)" } ?? ""))
                    .graspType(.meta).foregroundStyle(GRASPColor.textTertiary)
            }
            Spacer()
            if counts.due > 0 { DueBadge(count: counts.due) }
        }
        .padding(.vertical, 2)
    }
}

struct DueBadge: View {
    let count: Int
    var body: some View {
        Text("\(count) due")
            .graspType(.meta)
            .foregroundStyle(GRASPColor.accent)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(GRASPColor.accentSoft, in: Capsule())
    }
}

/// Shows sync at a glance in the navigation bar: spinning while syncing,
/// a warning when it last failed.
struct SyncIndicator: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        switch store.sync.state {
        case .syncing:
            ProgressView()
        case .failed:
            Image(systemName: "exclamationmark.icloud").foregroundStyle(GRASPColor.rejected)
        case .signedOut:
            Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(GRASPColor.rejected)
        default:
            EmptyView()
        }
    }
}

/// A course's decks, with "All Cards" first -- the same scopes as the Mac.
struct CourseView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let course: Course
    @State private var openedDeck: DeckRoute?
    @State private var openedExam: String?
    @State private var choosingGuide = false
    @State private var guideMessage: String?
    @State private var settingLectureDateFor: Deck?

    var body: some View {
        let decks = (try? store.decks(inCourse: course.id)) ?? []
        let exams = store.guidedExams(courseId: course.id)
        let kickers = store.deckKickers(for: decks)
        List {
            if SampleNotes.isSample(course) {
                Section {
                    SampleCourseBar(courseId: course.id) { dismiss() }
                }
                .graspSection()
            }
            Section {
                NavigationLink {
                    DeckScreen(route: DeckRoute(scope: .course(course.id), name: "All Cards"))
                } label: {
                    DeckRow(name: "All Cards", icon: "square.stack.3d.up",
                            counts: decks.reduce((0, 0)) { t, d in
                                let c = store.deckCounts[d.id] ?? (0, 0)
                                return (t.0 + c.cardCount, t.1 + c.dueCount)
                            })
                }
            }
            .graspSection()
            Section {
                ForEach(exams) { exam in
                    NavigationLink {
                        ExamScreen(courseId: course.id, examEventId: exam.id)
                    } label: {
                        ExamRow(exam: exam)
                    }
                }
                Button {
                    choosingGuide = true
                } label: {
                    Label("Add Study Guide…", systemImage: "doc.badge.plus")
                        .graspType(.body)
                }
            } header: {
                Text("Study guides")
            } footer: {
                if let guideMessage {
                    Text(guideMessage)
                } else if exams.isEmpty {
                    Text("A study guide attaches to the exam it's for, by the date or \"Exam 1\" in it.")
                }
            }
            .graspSection()
            Section("Decks") {
                ForEach(decks) { deck in
                    NavigationLink {
                        DeckScreen(route: DeckRoute(scope: .deck(deck.id), name: deck.name))
                    } label: {
                        DeckRow(name: deck.name, icon: "rectangle.stack", kicker: kickers[deck.id],
                                counts: store.deckCounts[deck.id].map { ($0.cardCount, $0.dueCount) } ?? (0, 0),
                                understanding: store.deckUnderstanding[deck.id])
                    }
                    .swipeActions(edge: .trailing) {
                        Button {
                            settingLectureDateFor = deck
                        } label: {
                            Label(deck.manualLessonDate == nil ? "Set Date" : "Change Date", systemImage: "calendar")
                        }
                        .tint(GRASPColor.accent)
                    }
                    .contextMenu {
                        Button(deck.manualLessonDate == nil ? "Set Lecture Date…" : "Change Lecture Date…") {
                            settingLectureDateFor = deck
                        }
                    }
                }
            }
            .graspSection()
        }
        .graspList()
        .navigationTitle(course.name)
        .navigationDestination(item: $openedDeck) { DeckScreen(route: $0) }
        .navigationDestination(item: $openedExam) { ExamScreen(courseId: course.id, examEventId: $0) }
        .fileImporter(isPresented: $choosingGuide, allowedContentTypes: ExamScreen.guideTypes,
                      allowsMultipleSelection: true) { outcome in
            if case .success(let urls) = outcome { addGuides(urls) }
        }
        .sheet(item: $settingLectureDateFor) { deck in
            DeckLectureDateSheet(deck: deck, onSaved: {})
        }
        .onAppear {
            guard openedDeck == nil, openedExam == nil, let name = DebugLaunch.deck else { return }
            if name == "exam" {
                openedExam = store.guidedExams(courseId: course.id).first?.id
            } else if name == "All Cards" {
                openedDeck = DeckRoute(scope: .course(course.id), name: name)
            } else if let deck = ((try? store.decks(inCourse: course.id)) ?? []).first(where: { $0.name == name }) {
                openedDeck = DeckRoute(scope: .deck(deck.id), name: deck.name)
            }
        }
    }
}

extension CourseView {
    /// Guides picked here link to whichever exam they name (by date, then
    /// "Exam N"), the same matching the Mac's vault import does.
    private func addGuides(_ picked: [URL]) {
        guideMessage = "Reading guide…"
        Task {
            do {
                let copies = try ImportScreen.copyIntoLibrary(picked, courseId: course.id)
                let summary = await store.importStudyGuides(copies, intoCourse: course.id)
                guideMessage = summary.studyGuidesImported == 0
                    ? "That file didn't read as a study guide. Guides are recognized by name, like \"Exam 1 Study Guide\"."
                    : nil
            } catch {
                guideMessage = PlainError.message(error, couldnt: "add the guide")
            }
        }
    }
}

struct DeckRoute: Hashable {
    let scope: AppStore.DeckScope
    let name: String
}

private struct DeckRow: View {
    let name: String
    let icon: String
    var kicker: String? = nil
    let counts: (cards: Int, due: Int)
    var understanding: DeckUnderstanding.Distribution? = nil

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(GRASPColor.accent).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                if let kicker {
                    Text(kicker).font(.graspCaption2.weight(.semibold)).foregroundStyle(GRASPColor.accent)
                }
                Text(name).graspType(.rowTitle).foregroundStyle(GRASPColor.textPrimary)
                Text("\(counts.cards) cards").graspType(.meta).foregroundStyle(GRASPColor.textTertiary)
                if let understanding, understanding.total > 0 {
                    UnderstandingBar(distribution: understanding, height: 4)
                        .padding(.top, 2)
                }
            }
            Spacer()
            if counts.due > 0 { DueBadge(count: counts.due) }
        }
    }
}

/// Lets the student set a deck's lecture date or range by hand -- the iPhone
/// counterpart to the Mac's sheet of the same name in
/// `Sources/GRASP/Views/DeckActions.swift`. It wins over the date read from
/// the deck's notes, and clearing it brings the notes' date back.
private struct DeckLectureDateSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let deck: Deck
    let onSaved: () -> Void

    @State private var date: Date
    @State private var isRange: Bool
    @State private var endDate: Date

    init(deck: Deck, onSaved: @escaping () -> Void) {
        self.deck = deck
        self.onSaved = onSaved
        _date = State(initialValue: deck.manualLessonDate ?? Date())
        _isRange = State(initialValue: deck.manualLessonDateEnd != nil)
        _endDate = State(initialValue: deck.manualLessonDateEnd ?? deck.manualLessonDate ?? Date())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker(isRange ? "Starts" : "Date", selection: $date, displayedComponents: .date)
                    Toggle("This deck covers more than one lecture", isOn: $isRange)
                    if isRange {
                        DatePicker("Ends", selection: $endDate, in: date..., displayedComponents: .date)
                    }
                } footer: {
                    Text("Shown in the deck list instead of the date GRASP reads from this deck's notes. Clear it to go back to the notes' date.")
                }
                if deck.manualLessonDate != nil {
                    Section {
                        Button("Clear Lecture Date", role: .destructive) {
                            try? store.setDeckManualLessonDate(deck.id, start: nil)
                            onSaved()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(deck.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        try? store.setDeckManualLessonDate(deck.id, start: date, end: isRange ? endDate : nil)
                        onSaved()
                        dismiss()
                    }
                }
            }
        }
    }
}

extension Course: @retroactive Hashable {
    public static func == (lhs: Course, rhs: Course) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
