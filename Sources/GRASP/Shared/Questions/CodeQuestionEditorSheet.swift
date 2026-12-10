import SwiftUI
import GRASPCore

/// What the code question editor changes, kept apart from the view so it can
/// be tested: the text fields in, a checked `CodeQuestion` out.
struct CodeQuestionDraft: Equatable {
    var prompt: String
    var code: String
    /// One entry per blank: the accepted answers, one per line, the first shown as the answer.
    var blanks: [String]
    var choiceBlank: Int
    /// Wrong choices, one per line: wrong fills for a blank, or wrong outputs.
    var wrong: String
    var expected: String
    var explanation: String
    let original: CodeQuestion

    init?(_ record: TestQuestion) {
        guard let q = record.question, q.kind == .codeBlanks || q.kind == .predictOutput else { return nil }
        original = q
        prompt = q.prompt
        code = q.code
        blanks = (q.blanks ?? []).map { $0.joined(separator: "\n") }
        choiceBlank = q.choiceBlank ?? 1
        wrong = (q.choices ?? []).joined(separator: "\n")
        expected = q.expectedOutput ?? ""
        explanation = q.explanation ?? ""
    }

    static func lines(_ text: String) -> [String] {
        text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The blank numbers written in the code, in order of appearance.
    static func markers(in code: String) -> [Int] {
        var found: [Int] = []
        _ = CodeQuestion.fill(code) { found.append($0); return "" }
        return found
    }

    var isBlanks: Bool { original.kind == .codeBlanks }
    var blankCount: Int { Set(Self.markers(in: code)).max() ?? 0 }

    /// Makes `blanks` as long as the code's markers say.
    mutating func fitBlanks() {
        let n = blankCount
        if blanks.count < n { blanks += Array(repeating: "", count: n - blanks.count) }
        if blanks.count > n { blanks = Array(blanks.prefix(n)) }
        choiceBlank = min(max(choiceBlank, 1), max(n, 1))
    }

    /// The program with each blank's first answer written in.
    var filled: String {
        CodeQuestion.fill(code) { n in
            n >= 1 && n <= blanks.count ? (Self.lines(blanks[n - 1]).first ?? "___") : "___"
        }
    }

    /// What stops it being saved, in plain words, or nil.
    var problem: String? {
        if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Write what the question asks." }
        if code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "The program is empty." }
        let wrongs = Self.lines(wrong)
        if isBlanks {
            let marks = Self.markers(in: code)
            let n = Set(marks).max() ?? 0
            if n == 0 { return "Put at least one blank in the program, written [[1]]." }
            if Set(marks) != Set(1...n) { return "Number the blanks [[1]], [[2]] and so on, with none missing." }
            if marks.count != Set(marks).count { return "Each blank number can be used only once." }
            for (i, text) in blanks.enumerated() where Self.lines(text).isEmpty { return "Blank \(i + 1) needs an answer." }
            let right = Set(Self.lines(blanks[choiceBlank - 1]).map { $0.lowercased() })
            if wrongs.contains(where: { right.contains($0.lowercased()) }) { return "A wrong choice is also a right answer for blank \(choiceBlank)." }
        } else {
            if expected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Write what it prints." }
            let right = expected.trimmingCharacters(in: .whitespacesAndNewlines)
            if wrongs.contains(right) { return "A wrong choice is the same as the right output." }
        }
        return nil
    }

    /// The edited question, other fields kept. Call only when `problem` is nil.
    var result: CodeQuestion {
        var q = original
        q.prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        q.code = code.trimmingCharacters(in: .newlines)
        let why = explanation.trimmingCharacters(in: .whitespacesAndNewlines)
        q.explanation = why.isEmpty ? nil : why
        let wrongs = Self.lines(wrong)
        q.choices = wrongs.isEmpty ? nil : wrongs
        if isBlanks {
            q.blanks = blanks.map(Self.lines)
            q.choiceBlank = choiceBlank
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
                ForEach(d.wrappedValue.blanks.indices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 6) {
                        FieldLabel("Blank \(i + 1): answers that count (one per line, the first is shown)")
                        TextEditor(text: d.blanks[i])
                            .font(codeFont)
                            .autocorrectionDisabled(true)
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .graspEditorChrome(minHeight: 44)
                    }
                }
                if d.wrappedValue.blanks.count > 1 {
                    VStack(alignment: .leading, spacing: 6) {
                        FieldLabel("Which blank is asked as multiple choice")
                        GRASPPicker(selection: d.choiceBlank,
                                    options: (1...d.wrappedValue.blanks.count).map { ($0, "Blank \($0)") })
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    FieldLabel("Wrong choices for blank \(d.wrappedValue.choiceBlank) (one per line)")
                    TextEditor(text: d.wrong)
                        .font(codeFont)
                        .autocorrectionDisabled(true)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .graspEditorChrome(minHeight: 60)
                }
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
                VStack(alignment: .leading, spacing: 6) {
                    FieldLabel("Wrong outputs (one per line)")
                    TextEditor(text: d.wrong)
                        .font(codeFont)
                        .graspEditorChrome(minHeight: 60)
                }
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
