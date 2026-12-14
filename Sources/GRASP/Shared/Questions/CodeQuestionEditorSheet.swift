import SwiftUI
import GRASPCore

/// What the code question editor changes, kept apart from the view so it can
/// be tested: the text fields in, a checked `CodeQuestion` out.
///
/// Each accepted answer and each wrong choice is its own entry, so one that
/// runs over several lines (a printed output, a loop) stays whole.
struct CodeQuestionDraft: Equatable {
    var prompt: String
    var code: String
    /// One entry per blank: its accepted answers, the first shown as the answer.
    /// Can run longer than the code's blanks while the code is being typed,
    /// so a marker deleted and retyped keeps its answers; the extra are not saved.
    var blanks: [[String]]
    var choiceBlank: Int
    /// Wrong choices: wrong fills for a blank, or wrong outputs.
    var wrong: [String]
    var expected: String
    var explanation: String
    let original: CodeQuestion

    init?(_ record: TestQuestion) {
        guard let q = record.question, q.kind == .codeBlanks || q.kind == .predictOutput else { return nil }
        original = q
        prompt = q.prompt
        code = q.code
        blanks = q.blanks ?? []
        choiceBlank = q.choiceBlank ?? 1
        wrong = q.choices ?? []
        expected = q.expectedOutput ?? ""
        explanation = q.explanation ?? ""
        if isBlanks {
            fitBlanks()
            choiceBlank = min(choiceBlank, max(blanks.count, 1))
        }
    }

    /// The entries that say something, each without blank lines around it.
    static func entries(_ items: [String]) -> [String] {
        items.map { $0.trimmingCharacters(in: .newlines) }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// How two entries are compared. Capitals count: code and output are
    /// both case-sensitive, so "Hello" and "hello" are different choices.
    private static func same(_ a: String) -> String {
        a.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The blank numbers written in the code, in order of appearance.
    static func markers(in code: String) -> [Int] {
        var found: [Int] = []
        _ = CodeQuestion.fill(code) { found.append($0); return "" }
        return found
    }

    var isBlanks: Bool { original.kind == .codeBlanks }
    var blankCount: Int { Set(Self.markers(in: code)).max() ?? 0 }
    /// The blanks the code has, which are the ones saved.
    var activeBlanks: [[String]] { Array(blanks.prefix(blankCount)) }

    /// Makes sure every blank in the code has an entry. Never drops one, and
    /// leaves the multiple-choice blank alone, so a marker deleted and retyped
    /// loses nothing.
    mutating func fitBlanks() {
        let n = blankCount
        if blanks.count < n { blanks += Array(repeating: [""], count: n - blanks.count) }
        choiceBlank = max(choiceBlank, 1)
    }

    /// The program with each blank's first answer written in.
    var filled: String {
        let shown = activeBlanks
        return CodeQuestion.fill(code) { n in
            n >= 1 && n <= shown.count ? (Self.entries(shown[n - 1]).first ?? "___") : "___"
        }
    }

    /// What stops it being saved, in plain words, or nil.
    var problem: String? {
        if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Write what the question asks." }
        if code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "The program is empty." }
        let wrongs = Self.entries(wrong)
        if isBlanks {
            let marks = Self.markers(in: code)
            let n = Set(marks).max() ?? 0
            if n == 0 { return "Put at least one blank in the program, written [[1]]." }
            if Set(marks) != Set(1...n) { return "Number the blanks [[1]], [[2]] and so on, with none missing." }
            if marks.count != Set(marks).count { return "Each blank number can be used only once." }
            let active = activeBlanks
            if active.count < n { return "Blank \(active.count + 1) needs an answer." }
            for (i, answers) in active.enumerated() where Self.entries(answers).isEmpty { return "Blank \(i + 1) needs an answer." }
            guard active.indices.contains(choiceBlank - 1) else { return "Pick which blank is asked as multiple choice." }
            let right = Set(Self.entries(active[choiceBlank - 1]).map(Self.same))
            if wrongs.contains(where: { right.contains(Self.same($0)) }) { return "A wrong choice is also a right answer for blank \(choiceBlank)." }
        } else {
            if expected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Write what it prints." }
            let right = CodeAnswerGrading.normalizedOutput(expected)
            if wrongs.contains(where: { CodeAnswerGrading.normalizedOutput($0) == right }) {
                return "A wrong choice is the same as the right output."
            }
        }
        if Set(wrongs.map(Self.same)).count < wrongs.count { return "Two wrong choices are the same." }
        return nil
    }

    /// The edited question, other fields kept. Call only when `problem` is nil.
    var result: CodeQuestion {
        var q = original
        q.prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        q.code = code.trimmingCharacters(in: .newlines)
        let why = explanation.trimmingCharacters(in: .whitespacesAndNewlines)
        q.explanation = why.isEmpty ? nil : why
        let wrongs = Self.entries(wrong)
        // No choices is saved the way it was found, empty or absent.
        q.choices = wrongs.isEmpty ? (original.choices?.isEmpty == true ? [] : nil) : wrongs
        if isBlanks {
            q.blanks = activeBlanks.map(Self.entries)
            // A question that was typed only stays that way until it gets choices.
            q.choiceBlank = original.choiceBlank == nil && wrongs.isEmpty ? nil : choiceBlank
        } else {
            q.expectedOutput = expected.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return q
    }
}

extension AppStore {
    func saveEditedCodeQuestion(_ id: String, _ question: CodeQuestion) throws {
        guard let body = question.encoded() else { throw QuestionBankError.invalid("That question couldn't be saved.") }
        try database.queue.write { db in
            guard var record = try TestQuestion.fetchOne(db, key: id) else { return }
            record.bodyJSON = body
            if !record.verifiedBy.hasSuffix("Edited by you, not run.") { record.verifiedBy += ". Edited by you, not run." }
            try record.save(db)
        }
        reload()
    }
}

/// Edit a "fill in the blanks" or "what does it print" question: see the
/// program, the answers that count, the wrong choices and the explanation.
struct CodeQuestionEditorSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let editing: TestQuestion

    @State private var draft: CodeQuestionDraft?
    @State private var saveError: String?

    var body: some View {
        GRASPSheet(eyebrow: "Question", title: "Edit question", icon: "square.and.pencil", width: 560) {
            if let draft {
                fields(Binding(get: { draft }, set: { self.draft = $0 }))
            }
        } footer: {
            if let problem = draft?.problem {
                Text(problem).graspType(.meta).foregroundStyle(GRASPColor.textTertiary).lineLimit(2)
            }
            Spacer()
            Button("Cancel") { dismiss() }
            Button("Save") { save() }
                .buttonStyle(GRASPProminentButton())
                .keyboardShortcut(.defaultAction)
                .disabled(draft?.problem != nil)
        }
        .task { draft = CodeQuestionDraft(editing) }
    }

    private let codeFont = Font.system(size: 12.5, design: .monospaced)

    @ViewBuilder
    private func fields(_ d: Binding<CodeQuestionDraft>) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(d.wrappedValue.original.kind.label + " · " + d.wrappedValue.original.language.label)
                .graspType(.meta).foregroundStyle(GRASPColor.textTertiary)
            VStack(alignment: .leading, spacing: 6) {
                FieldLabel("Question")
                TextEditor(text: d.prompt).graspEditorChrome(minHeight: 56)
            }
            VStack(alignment: .leading, spacing: 6) {
                FieldLabel(d.wrappedValue.isBlanks ? "Program (write each blank as [[1]], [[2]]...)" : "Program")
                TextEditor(text: d.code)
                    .font(codeFont)
                    .autocorrectionDisabled(true)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .graspEditorChrome(minHeight: 180)
                    .onChange(of: d.wrappedValue.code) { d.wrappedValue.fitBlanks() }
            }
            if d.wrappedValue.isBlanks {
                ForEach(0..<d.wrappedValue.blankCount, id: \.self) { i in
                    if i < d.wrappedValue.blanks.count {
                        EntryList(label: "Blank \(i + 1): answers that count (the first is shown)",
                                  addLabel: "Add another answer", items: d.blanks[i], font: codeFont)
                    }
                }
                if d.wrappedValue.blankCount > 1 {
                    VStack(alignment: .leading, spacing: 6) {
                        FieldLabel("Which blank is asked as multiple choice")
                        GRASPPicker(selection: d.choiceBlank,
                                    options: (1...d.wrappedValue.blankCount).map { ($0, "Blank \($0)") })
                    }
                }
                EntryList(label: "Wrong choices for blank \(d.wrappedValue.choiceBlank)",
                          addLabel: "Add a wrong choice", items: d.wrong, font: codeFont)
                VStack(alignment: .leading, spacing: 6) {
                    FieldLabel("With the answers filled in")
                    Text(d.wrappedValue.filled)
                        .font(codeFont)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(GRASPColor.successSoft, in: RoundedRectangle(cornerRadius: GRASPRadius.inner, style: .continuous))
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                FieldLabel(d.wrappedValue.isBlanks ? "What the finished program prints" : "What it prints")
                TextEditor(text: d.expected)
                    .font(codeFont)
                    .graspEditorChrome(minHeight: 52)
                if d.wrappedValue.isBlanks {
                    Text("Shown after you answer. It is not checked by running the program.")
                        .graspType(.meta).foregroundStyle(GRASPColor.textTertiary)
                }
            }
            if !d.wrappedValue.isBlanks {
                EntryList(label: "Wrong outputs", addLabel: "Add a wrong output", items: d.wrong, font: codeFont)
            }
            VStack(alignment: .leading, spacing: 6) {
                FieldLabel("Why (optional)")
                TextEditor(text: d.explanation).graspEditorChrome(minHeight: 52)
            }
            if let saveError { Text(saveError).graspType(.meta).foregroundStyle(GRASPColor.rejected) }
        }
    }

    private func save() {
        guard let draft, draft.problem == nil else { return }
        do {
            try store.saveEditedCodeQuestion(editing.id, draft.result)
            dismiss()
        } catch {
            saveError = PlainError.message(error, couldnt: "save the question")
        }
    }
}

/// A list of short code entries, each its own box so it can run over
/// several lines, with a button to add one and one to remove each.
private struct EntryList: View {
    let label: String
    let addLabel: String
    @Binding var items: [String]
    let font: Font

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FieldLabel(label)
            ForEach(items.indices, id: \.self) { i in
                HStack(alignment: .top, spacing: 8) {
                    TextEditor(text: Binding(get: { i < items.count ? items[i] : "" },
                                             set: { if i < items.count { items[i] = $0 } }))
                        .font(font)
                        .autocorrectionDisabled(true)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .graspEditorChrome(minHeight: 40)
                    Button {
                        items.remove(at: i)
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(GRASPColor.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 10)
                    .accessibilityLabel("Remove")
                }
            }
            Button(addLabel) { items.append("") }
                .buttonStyle(GRASPQuietButton())
        }
    }
}
