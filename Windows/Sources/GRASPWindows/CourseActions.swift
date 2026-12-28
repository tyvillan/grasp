import Foundation
import GRASPCore
import SwiftCrossUI

/// What a course or deck sheet is open for.
enum OrganizeSheet {
    case editCourse(Course)
    /// Done at once, not a sheet; the course reappears from Settings.
    case archive(Course)
    /// A file dialog, not a sheet.
    case addFiles(Course)
    /// A file dialog too.
    case addStudyGuide(Course)
    case dates(Course)
    case newCourse
    case deleteCourse(Course)
    case newDeck(courseId: String)
    case renameDeck(DeckRow)
    case lectureDate(DeckRow)
    case deleteDeck(DeckRow)
}

/// The sheet for an `OrganizeSheet`.
struct OrganizeSheetView: View {
    let library: Library
    let sheet: OrganizeSheet
    /// Called with a new course's or deck's id, so the caller can open it.
    var onCreated: (String) -> Void = { _ in }
    /// Called after a course or deck is deleted.
    var onDeleted: () -> Void = {}
    let close: () -> Void

    var body: some View {
        switch sheet {
        case .editCourse(let course):
            CourseEditor(library: library, course: course, close: close)
        case .archive, .addFiles, .addStudyGuide:
            EmptyView()
        case .dates(let course):
            CourseDatesSheet(library: library, course: course, close: close)
        case .newCourse:
            CourseEditor(library: library, course: nil, onCreated: onCreated, close: close)
        case .deleteCourse(let course):
            CourseDeleteConfirmation(library: library, course: course, onDeleted: onDeleted, close: close)
        case .newDeck(let courseId):
            DeckNameEditor(library: library, courseId: courseId, deck: nil, onCreated: onCreated, close: close)
        case .renameDeck(let deck):
            DeckNameEditor(library: library, courseId: deck.courseId, deck: deck, close: close)
        case .lectureDate(let deck):
            LectureDateSheet(library: library, deck: deck, close: close)
        case .deleteDeck(let deck):
            DeckDeleteConfirmation(library: library, deck: deck, onDeleted: onDeleted, close: close)
        }
    }
}

// MARK: - Courses

/// Rename a course, give it a code, a colour and a timeline, after the
/// Mac's `CourseEditSheet` -- or add a course by hand. The vault folder is
/// shown read-only: it's what the importer matches on.
private struct CourseEditor: View {
    let library: Library
    let original: Course?
    var onCreated: (String) -> Void = { _ in }
    let close: () -> Void

    @State var name: String
    @State var code: String
    @State var colorHex: String?
    @State var timeline: String

    init(library: Library, course: Course?, onCreated: @escaping (String) -> Void = { _ in }, close: @escaping () -> Void) {
        self.library = library
        self.original = course
        self.onCreated = onCreated
        self.close = close
        _name = State(wrappedValue: course?.name ?? "")
        _code = State(wrappedValue: course?.code ?? "")
        _colorHex = State(wrappedValue: course?.colorHex)
        _timeline = State(wrappedValue: library.semesterName(course?.semesterId))
    }

    /// The Mac's palette.
    static let palette: [(name: String, hex: String)] = [
        ("Amber", "F2B84B"), ("Teal", "5FC9B5"), ("Rose", "E2725B"),
        ("Violet", "9B8BF4"), ("Sky", "5AA9E6"), ("Lime", "A3C644"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(original == nil ? "New Course" : "Edit Course")
                .font(Font.system(size: 18, weight: .semibold))
                .foregroundColor(GRASPColor.textPrimary)
            field("Name") { TextField("Course name", text: $name) }
            field("Course code") { TextField("e.g. COP 3014", text: $code) }
            field("Color") {
                HStack(spacing: 10) {
                    ForEach(Self.palette, id: \.hex) { swatch in
                        Circle()
                            .fill(Color(hex: swatch.hex))
                            .frame(width: colorHex == swatch.hex ? 26.0 : 20.0, height: colorHex == swatch.hex ? 26.0 : 20.0)
                            .onTapGesture { colorHex = colorHex == swatch.hex ? nil : swatch.hex }
                    }
                }
                .frame(height: 28.0)
            }
            field("Timeline") {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("e.g. Fall 2026 (leave empty for No Timeline)", text: $timeline)
                    if original?.folderPath != nil {
                        Text("Changing this here sticks. Importing again never overwrites a course's timeline once it's set.")
                            .font(GRASPFont.meta)
                            .foregroundColor(GRASPColor.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let original {
                Rectangle().fill(GRASPColor.hairline).frame(height: 1.0)
                VStack(alignment: .leading, spacing: 4) {
                    if let folder = original.folderPath {
                        SectionLabel("Source folder")
                        Text(folder).font(GRASPFont.meta).foregroundColor(GRASPColor.textSecondary)
                    } else {
                        Text("Added by hand, with no notes folder, so importing won't add notes to it.")
                            .font(GRASPFont.meta)
                            .foregroundColor(GRASPColor.textSecondary)
                    }
                    let notes = library.materialCount(inCourse: original.id)
                    Text("\(notes) imported file\(notes == 1 ? "" : "s")")
                        .font(GRASPFont.meta)
                        .foregroundColor(GRASPColor.textTertiary)
                }
            }
            HStack(spacing: 8) {
                Spacer()
                GRASPButton("Cancel") { close() }
                GRASPButton(original == nil ? "Add course" : "Save", kind: .primary) { save() }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .returnConfirms { if !name.trimmingCharacters(in: .whitespaces).isEmpty { save() } }
        }
        .padding(24)
        .frame(width: 460.0)
        .background(GRASPColor.canvas)
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(label)
            content()
        }
    }

    private func save() {
        let trimmedCode = code.trimmingCharacters(in: .whitespaces)
        if var course = original {
            course.name = name
            course.code = trimmedCode.isEmpty ? nil : trimmedCode
            course.colorHex = colorHex
            library.saveCourse(course, timeline: timeline)
            close()
        } else {
            let id = library.addCourse(name: name, code: trimmedCode.isEmpty ? nil : trimmedCode, timeline: timeline)
            if let id, let colorHex, var course = library.course(id) {
                course.colorHex = colorHex
                library.saveCourse(course, timeline: timeline)
            }
            close()
            if let id { onCreated(id) }
        }
    }
}

/// "Set Lecture Date…", after the Mac's `DeckLectureDateSheet`: a date for a
/// deck whose notes carry none, or a range for one that covers several class
/// days. A date read from the notes always wins over this one.
private struct LectureDateSheet: View {
    let library: Library
    let deck: DeckRow
    let close: () -> Void
    @State var start: Date
    @State var end: Date
    @State var isRange: Bool

    init(library: Library, deck: DeckRow, close: @escaping () -> Void) {
        self.library = library
        self.deck = deck
        self.close = close
        let first = deck.manualStart ?? Date()
        _start = State(wrappedValue: first)
        _end = State(wrappedValue: deck.manualEnd ?? first)
        _isRange = State(wrappedValue: deck.manualEnd != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Lecture Date")
                .font(Font.system(size: 18, weight: .semibold))
                .foregroundColor(GRASPColor.textPrimary)
            Text("Shown above \(deck.name) in the deck list. A date found in the deck's notes is used instead when there is one.")
                .font(GRASPFont.meta)
                .foregroundColor(GRASPColor.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                SectionLabel(isRange ? "From" : "Date")
                DatePicker("", selection: $start, displayedComponents: .date)
            }
            // A pill rather than WinUI's toggle, which draws in Windows'
            // accent colour instead of GRASP's amber.
            SegmentedChoice(options: [true], selection: isRange, label: { _ in "This deck covers more than one lecture" }) { _ in
                isRange.toggle()
            }
            if isRange {
                VStack(alignment: .leading, spacing: 4) {
                    SectionLabel("To")
                    DatePicker("", selection: $end, displayedComponents: .date)
                }
            }
            HStack(spacing: 8) {
                if deck.manualStart != nil {
                    Button("Clear") {
                        library.setLectureDate(deck.id, start: nil, end: nil)
                        close()
                    }
                    .fixedSize()
                }
                Spacer()
                GRASPButton("Cancel") { close() }
                GRASPButton("Save", kind: .primary) { saveDate() }
            }
            .returnConfirms { saveDate() }
        }
        .padding(24)
        .frame(width: 460.0)
        .background(GRASPColor.canvas)
    }

    private func saveDate() {
        // A range runs earliest to latest whichever way round it was set.
        let low = isRange ? min(start, end) : start
        let high = isRange ? max(start, end) : nil
        library.setLectureDate(deck.id, start: low, end: high)
        close()
    }
}

/// "Delete Biology?", with what it removes in numbers, as on the Mac. Every
/// delete also excludes the course's notes folder, so importing again
/// doesn't bring it back.
private struct CourseDeleteConfirmation: View {
    let library: Library
    let course: Course
    let onDeleted: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Delete \(course.name)?")
                .font(Font.system(size: 18, weight: .semibold))
                .foregroundColor(GRASPColor.textPrimary)
            Text(message)
                .font(GRASPFont.body)
                .foregroundColor(GRASPColor.textSecondary)
            HStack(spacing: 8) {
                Spacer()
                GRASPButton("Cancel") { close() }
                // A delete is the coral pill, and Return never presses it.
                GRASPButton("Delete", kind: .destructive) {
                    library.deleteCourse(course.id)
                    close()
                    onDeleted()
                }
            }
        }
        .padding(24)
        .frame(width: 440.0)
        .background(GRASPColor.canvas)
    }

    private var message: String {
        var message: String
        if let impact = library.courseDeletionImpact(course.id) {
            message = "Removes \(impact.cards) card\(impact.cards == 1 ? "" : "s")"
            if impact.reviews > 0 {
                message += " and \(impact.reviews) review\(impact.reviews == 1 ? "" : "s") of study history"
            }
        } else {
            message = "Removes its cards and any study history for it"
        }
        message += ". Your notes are never touched"
        if course.folderPath != nil {
            message += ", and importing your notes again won't bring this course back."
        } else {
            message += "."
        }
        message += " It also disappears from your Mac and iPhone at the next sync."
        return message
    }
}

// MARK: - Decks

/// A new deck ("a custom module or unit for cards you organise by hand"),
/// or a new name for one.
private struct DeckNameEditor: View {
    let library: Library
    let courseId: String
    let deck: DeckRow?
    var onCreated: (String) -> Void = { _ in }
    let close: () -> Void
    @State var name: String

    init(library: Library, courseId: String, deck: DeckRow?, onCreated: @escaping (String) -> Void = { _ in },
         close: @escaping () -> Void) {
        self.library = library
        self.courseId = courseId
        self.deck = deck
        self.onCreated = onCreated
        self.close = close
        _name = State(wrappedValue: deck?.name ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(deck == nil ? "New Deck" : "Rename Deck")
                .font(Font.system(size: 18, weight: .semibold))
                .foregroundColor(GRASPColor.textPrimary)
            if deck == nil {
                Text("A custom module or unit for cards you organize by hand.")
                    .font(GRASPFont.body)
                    .foregroundColor(GRASPColor.textSecondary)
            }
            TextField("Deck name (e.g. Midterm Review)", text: $name)
            HStack(spacing: 8) {
                Spacer()
                GRASPButton("Cancel") { close() }
                GRASPButton(deck == nil ? "Create" : "Save", kind: .primary) {
                    if let deck {
                        library.renameDeck(deck.id, to: name)
                        close()
                    } else {
                        let id = library.createDeck(courseId: courseId, name: name)
                        close()
                        if let id { onCreated(id) }
                    }
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                .fixedSize()
            }
        }
        .padding(24)
        .frame(width: 400.0)
        .background(GRASPColor.canvas)
    }
}

/// Deleting a deck that has cards asks where they go: another deck in the
/// course, or away with the deck. An empty deck just goes.
private struct DeckDeleteConfirmation: View {
    let library: Library
    let deck: DeckRow
    let onDeleted: () -> Void
    let close: () -> Void
    @State var moveTo: String?
    @State var deleteCards = false

    var body: some View {
        let count = library.deckCardCount(deck.id)
        let siblings = library.decks(inCourse: deck.courseId).filter { $0.id != deck.id }
            .map { Choice(id: $0.id, description: $0.name) }
        VStack(alignment: .leading, spacing: 14) {
            Text("Delete \"\(deck.name)\"?")
                .font(Font.system(size: 18, weight: .semibold))
                .foregroundColor(GRASPColor.textPrimary)
            if count == 0 {
                Text("The deck is empty.").font(GRASPFont.body).foregroundColor(GRASPColor.textSecondary)
            } else {
                Text("This deck has \(count) card\(count == 1 ? "" : "s"). Choose what happens to them.")
                    .font(GRASPFont.body)
                    .foregroundColor(GRASPColor.textSecondary)
                if !siblings.isEmpty {
                    Pill(title: "Move them to another deck", isOn: !deleteCards) { deleteCards = false }
                    if !deleteCards {
                        Picker(of: siblings, selection: Binding(
                            get: { siblings.first { $0.id == (moveTo ?? siblings.first?.id) } },
                            set: { moveTo = $0?.id }
                        ))
                    }
                }
                Pill(title: "Delete them too (their study history is kept)", isOn: deleteCards || siblings.isEmpty) {
                    deleteCards = true
                }
            }
            HStack(spacing: 8) {
                Spacer()
                GRASPButton("Cancel") { close() }
                GRASPButton("Delete deck", kind: .destructive) {
                    let target = (count == 0 || deleteCards || siblings.isEmpty) ? nil : (moveTo ?? siblings.first?.id)
                    library.deleteDeck(deck.id, movingCardsTo: target)
                    close()
                    onDeleted()
                }
                .fixedSize()
            }
        }
        .padding(24)
        .frame(width: 440.0)
        .background(GRASPColor.canvas)
    }
}

// MARK: - Dates and files

extension Library {
    /// Adds chosen files or folders straight into a course, as the Mac's
    /// "Add Files" does, and says what happened in the sidebar. With a deck,
    /// the files' cards go into that deck.
    func importFiles(_ urls: [URL], intoCourse courseId: String, intoDeck deckId: String? = nil) async {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        do {
            let summary = try await VaultScanner(database: database, paths: vaultPaths())
                .importPaths(urls, intoCourse: courseId, intoDeck: deckId)
            status = Self.describe(summary)
        } catch {
            status = "Import failed: \(error.localizedDescription)"
        }
        overviewsChanged()
    }

    /// The Mac's import result, in one line.
    static func describe(_ summary: ImportSummary) -> String {
        if let error = summary.errors.first { return "Import failed: \(error)" }
        if summary.filesScanned == 0 {
            return "Nothing to import: GRASP reads Markdown, PDF, Word (.docx), PowerPoint (.pptx), Jupyter (.ipynb), and PNG/JPEG image files."
        }
        var parts = ["\(summary.filesImportedOrUpdated) file\(summary.filesImportedOrUpdated == 1 ? "" : "s") added"]
        if summary.cardsCreated > 0 {
            parts.append("\(summary.cardsCreated) draft card\(summary.cardsCreated == 1 ? "" : "s") created")
        }
        if summary.duplicatesSkipped > 0 {
            parts.append("\(summary.duplicatesSkipped) duplicate\(summary.duplicatesSkipped == 1 ? "" : "s") skipped")
        }
        if summary.filesUnchanged > 0 { parts.append("\(summary.filesUnchanged) already up to date") }
        return parts.joined(separator: " · ")
    }

    /// Every calendar event for a course, soonest first -- two years either
    /// side of today, which is every date a course plausibly has.
    func events(forCourse courseId: String) -> [CalendarEvent] {
        let now = Date()
        return calendarEvents(from: now.addingTimeInterval(-730 * 86_400), to: now.addingTimeInterval(730 * 86_400))
            .filter { $0.courseId == courseId && $0.parentEventId == nil }
            .sorted { $0.startsAt < $1.startsAt }
    }
}

/// "Dates for This Course", after the Mac's `ExamsSheet`: the course's
/// exams, quizzes, deadlines and study blocks, each opening the event
/// editor, and Add Date. The editor opens in place, since a sheet can't
/// open another on Windows.
struct CourseDatesSheet: View {
    let library: Library
    let course: Course
    let close: () -> Void
    @State var editing: EventEditorTarget?

    var body: some View {
        if let editing {
            EventEditor(library: library, target: editing) { self.editing = nil }
        } else {
            list
        }
    }

    private var list: some View {
        let events = library.events(forCourse: course.id)
        return VStack(alignment: .leading, spacing: 14) {
            Text("Dates for \(course.name)")
                .font(Font.system(size: 18, weight: .semibold))
                .foregroundColor(GRASPColor.textPrimary)
            if events.isEmpty {
                Text("No exams, deadlines, or study blocks set for this course yet.")
                    .font(GRASPFont.body)
                    .foregroundColor(GRASPColor.textSecondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(events, id: \.id) { event in
                            HStack(spacing: 10) {
                                Rectangle().fill(event.kind.tint).frame(width: 3.0, height: 30.0)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(event.displayTitle).font(GRASPFont.rowTitle).foregroundColor(GRASPColor.textPrimary)
                                    Text(CalendarFormat.string(event.startsAt, template: "EEEMMMdyyyy") + (event.timeText.map { " · " + $0 } ?? ""))
                                        .font(GRASPFont.meta)
                                        .foregroundColor(event.startsAt < Date() ? GRASPColor.textTertiary : GRASPColor.textSecondary)
                                }
                                Spacer()
                                Text(event.kind.label.uppercased()).font(GRASPFont.badge).foregroundColor(event.kind.tint)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(GRASPColor.surface)
                            .cornerRadius(6)
                            .onTapGesture { editing = EventEditorTarget(event: event, isNew: false) }
                        }
                    }
                }
                .frame(height: 260.0)
            }
            HStack(spacing: 8) {
                Button("+ Add Date") {
                    let start = Calendar.current.startOfDay(for: Date().addingTimeInterval(14 * 86_400))
                    editing = EventEditorTarget(event: CalendarEvent(courseId: course.id, title: "", startsAt: start), isNew: true)
                }
                .fixedSize()
                Spacer()
                GRASPButton("Done", kind: .primary) { close() }
            }
            .returnConfirms { close() }
        }
        .padding(24)
        .frame(width: 460.0)
        .background(GRASPColor.canvas)
    }
}
