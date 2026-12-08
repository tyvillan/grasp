import SwiftUI
import GRDB
import GRASPCore

/// "Build it": a program written one step at a time, for an exam where code
/// is written by hand. A program is a saved question row of kind
/// `buildSteps`. It is stored suspended, so it syncs and no test asks it.
struct BuildProgram: Codable, Identifiable, Equatable {
    struct Step: Codable, Equatable {
        var ask: String
        var code: String
        var wrong: [String]
        var why: String
    }

    static let kind = "buildSteps"

    var num: String
    var order: Int
    var title: String
    var question: String
    var given: String
    var steps: [Step]
    /// True for a written answer in sentences, not a program.
    var prose: Bool?
    var isProse: Bool { prose == true }
    /// The saved row's id; not part of the stored body.
    var id: String = ""

    private enum CodingKeys: String, CodingKey { case num, order, title, question, given, steps, prose }

    static func decode(_ body: String, id: String) -> BuildProgram? {
        guard var program = try? JSONDecoder().decode(BuildProgram.self, from: Data(body.utf8)),
              !program.steps.isEmpty else { return nil }
        program.id = id
        return program
    }

    /// The program as written after the first `count` steps.
    func code(upTo count: Int) -> String {
        steps.prefix(count).map(\.code).joined(separator: "\n")
    }

    /// A step's lines with their shared indent and outer blank lines removed.
    static func tidy(_ code: String) -> String {
        var lines = code.components(separatedBy: "\n")
        while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeFirst() }
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        let indent = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { $0.prefix(while: { $0 == " " }).count }.min() ?? 0
        return lines.map { String($0.dropFirst(indent)) }.joined(separator: "\n")
    }

    /// Typed code counts as the same when only spacing differs. Spaces still
    /// separate words, so "intx" is not "int x".
    static func matches(_ typed: String, _ expected: String) -> Bool {
        tokens(typed) == tokens(expected)
    }

    private static func tokens(_ code: String) -> [String] {
        var out: [String] = [], word = ""
        for character in code {
            if character.isLetter || character.isNumber || character == "_" {
                word.append(character)
                continue
            }
            if !word.isEmpty { out.append(word); word = "" }
            // Phones type curly quotes.
            switch character {
            case "“", "”": out.append("\"")
            case "‘", "’": out.append("'")
            default: if !character.isWhitespace { out.append(String(character)) }
            }
        }
        if !word.isEmpty { out.append(word) }
        return out
    }
}

extension AppStore {
    /// The programs saved in one deck, in exam order. Empty for any other deck.
    func buildPrograms(inDeck deckId: String) -> [BuildProgram] {
        let rows = (try? database.queue.read { db in
            try TestQuestion
                .filter(Column("deckId") == deckId)
                .filter(Column("kind") == BuildProgram.kind)
                .filter(Column("deletedAt") == nil)
                .fetchAll(db)
        }) ?? []
        return rows.compactMap { BuildProgram.decode($0.bodyJSON, id: $0.id) }.sorted { $0.order < $1.order }
    }
}

/// How the last finished run of a program went, kept on this device.
private enum BuildResults {
    static func key(_ id: String) -> String { "buildMissed." + id }
    static func missed(_ id: String) -> Int? { UserDefaults.standard.object(forKey: key(id)) as? Int }
    static func record(_ id: String, missed: Int) { UserDefaults.standard.set(missed, forKey: key(id)) }
}

/// The deck page for a deck of programs: pick one to build.
struct BuildProgramList: View {
    let programs: [BuildProgram]
    @State private var building: BuildProgram?
    /// Re-reads the saved results after a run.
    @State private var finishedRuns = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Build each answer one step at a time.")
                .graspType(.meta)
                .foregroundStyle(GRASPColor.textTertiary)
            ForEach(programs) { program in
                Button { building = program } label: { row(program) }
                    .buttonStyle(.plain)
            }
        }
        .id(finishedRuns)
        .sheet(item: $building, onDismiss: { finishedRuns += 1 }) { program in
            BuildProgramView(program: program)
        }
    }

    private func row(_ program: BuildProgram) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(program.title)
                    .graspType(.rowTitle)
                    .foregroundStyle(GRASPColor.textPrimary)
                    .multilineTextAlignment(.leading)
                Text(status(program))
                    .graspType(.meta)
                    .foregroundStyle(BuildResults.missed(program.id) == 0 ? GRASPColor.success : GRASPColor.textTertiary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .foregroundStyle(GRASPColor.textTertiary)
        }
        .padding(12)
        .background(GRASPColor.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(GRASPColor.hairline))
        .contentShape(Rectangle())
    }

    private func status(_ program: BuildProgram) -> String {
        if program.isProse {
            switch BuildResults.missed(program.id) {
            case nil: return "Short answer"
            case 0: return "Short answer. You had it last time."
            default: return "Short answer. Missed last time."
            }
        }
        let steps = "\(program.steps.count) steps"
        switch BuildResults.missed(program.id) {
        case nil: return steps
        case 0: return steps + ". Built with no misses."
        case let missed?: return steps + ". Missed \(missed) last time."
        }
    }
}

/// One program, built step by step: choose the next lines, or type them.
struct BuildProgramView: View {
    @Environment(\.dismiss) private var dismiss
    let program: BuildProgram

    private enum Mode: String, CaseIterable { case pick = "Pick", type = "Type" }

    @AppStorage("buildAnswerMode") private var modeName = Mode.pick.rawValue
    @State private var step = 0
    @State private var choices: [String] = []
    @State private var wrongPicks: Set<String> = []
    @State private var typed = ""
    /// Typed answer that differs from ours, waiting for the student's verdict.
    @State private var comparing = false
    @State private var solved = false
    @State private var missed: Set<Int> = []

    /// A step with no choices can only be written.
    private var mode: Mode {
        if !finished, program.steps[step].wrong.isEmpty { return .type }
        return Mode(rawValue: modeName) ?? .pick
    }
    private var finished: Bool { step >= program.steps.count }
    #if os(iOS)
    private let codeFont = Font.system(size: 12, design: .monospaced)
    #else
    private let codeFont = Font.system(size: 13, design: .monospaced)
    #endif

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        questionBlock
                        if step > 0 || solved { codeSoFar }
                        if finished { summary } else { stepArea.id("step") }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: step) { proxy.scrollTo("step", anchor: .bottom) }
            }
        }
        .background(GRASPColor.canvas)
        #if os(macOS)
        .frame(minWidth: 620, idealWidth: 720, minHeight: 600, idealHeight: 760)
        #endif
        .onAppear(perform: deal)
    }

    private var header: some View {
        VStack(spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(program.title).graspType(.rowTitle).foregroundStyle(GRASPColor.textPrimary)
                    Text(finished ? "Finished" : program.isProse ? "Short answer" : "Step \(step + 1) of \(program.steps.count)")
                        .graspType(.meta).foregroundStyle(GRASPColor.textTertiary)
                }
                Spacer(minLength: 12)
                Button("Close") { dismiss() }
                    .buttonStyle(GRASPQuietButton())
                    .keyboardShortcut(.cancelAction)
            }
            if !program.isProse {
                ProgressView(value: Double(min(step, program.steps.count)), total: Double(program.steps.count))
                    .tint(GRASPColor.brand)
            }
        }
        .padding(16)
    }

    private var questionBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(program.question)
                .graspType(.body)
                .foregroundStyle(GRASPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if !program.given.isEmpty {
                if program.isProse {
                    // The question is about this code, so it is always shown.
                    code(program.given, fill: GRASPColor.inset, isCode: true)
                } else {
                    DisclosureGroup("Class you are given") {
                        code(program.given, fill: GRASPColor.inset)
                    }
                    .graspType(.meta)
                    .foregroundStyle(GRASPColor.textTertiary)
                }
            }
        }
    }

    private var codeSoFar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(program.isProse ? "Model answer" : "Your program").graspType(.meta).foregroundStyle(GRASPColor.textTertiary)
            code(program.code(upTo: finished ? program.steps.count : step + (solved ? 1 : 0)), fill: GRASPColor.surface)
        }
    }

    /// Long lines wrap: on a phone, the difference between two choices is
    /// often at the end of the line.
    private func code(_ text: String, fill: Color, isCode: Bool = false) -> some View {
        Text(text)
            .font(program.isProse && !isCode ? .graspUI(size: 14) : codeFont)
            .foregroundStyle(GRASPColor.textPrimary)
            .textSelection(.enabled)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(GRASPColor.hairline))
    }

    // MARK: - One step

    private var current: BuildProgram.Step { program.steps[step] }
    private var answer: String { BuildProgram.tidy(current.code) }

    private var stepArea: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(current.ask)
                .graspType(.title)
                .foregroundStyle(GRASPColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if solved {
                if !current.why.isEmpty { WhyBlock(text: current.why) }
                Button(step + 1 == program.steps.count ? "Finish" : "Next step", action: advance)
                    .buttonStyle(GRASPProminentButton())
                    .keyboardShortcut(.defaultAction)
            } else {
                if !current.wrong.isEmpty {
                    GRASPSegmented(selection: Binding(get: { mode }, set: { modeName = $0.rawValue; comparing = false }),
                                   options: Mode.allCases.map { ($0, $0.rawValue) })
                }
                if mode == .pick { picker } else { typer }
            }
        }
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !wrongPicks.isEmpty { WhyBlock(text: "Not that one. " + current.why) }
            ForEach(choices, id: \.self) { choice in
                let isWrong = wrongPicks.contains(choice)
                Button { pick(choice) } label: {
                    code(choice, fill: isWrong ? GRASPColor.rejectedSoft : GRASPColor.surface)
                        .textSelection(.disabled)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isWrong)
            }
        }
    }

    private var typer: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextEditor(text: $typed)
                .font(program.isProse ? .graspUI(size: 14) : codeFont)
                .scrollContentBackground(.hidden)
                .autocorrectionDisabled(!program.isProse)
                #if os(iOS)
                .textInputAutocapitalization(program.isProse ? .sentences : .never)
                #endif
                .padding(6)
                .frame(height: CGFloat(max(program.isProse ? 7 : 4, answer.components(separatedBy: "\n").count + 1)) * 18 + 16)
                .background(RoundedRectangle(cornerRadius: 10).fill(GRASPColor.inset))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(GRASPColor.hairlineStrong))
            if comparing {
                Text(program.isProse ? "Ours reads like this. Your words can differ." : "Ours reads like this. Names and spacing can differ.")
                    .graspType(.meta).foregroundStyle(GRASPColor.textTertiary)
                code(answer, fill: GRASPColor.successSoft)
                if !current.why.isEmpty { WhyBlock(text: current.why) }
                HStack(spacing: 8) {
                    Button("I had it") { advance() }
                        .buttonStyle(GRASPProminentButton())
                    Button("I missed it") { missed.insert(step); advance() }
                        .buttonStyle(GRASPQuietButton())
                }
            } else {
                Button("Check") {
                    if BuildProgram.matches(typed, answer) { solved = true } else { comparing = true }
                }
                .buttonStyle(GRASPProminentButton())
                .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func pick(_ choice: String) {
        if choice == answer {
            solved = true
        } else {
            wrongPicks.insert(choice)
            missed.insert(step)
        }
    }

    private func advance() {
        step += 1
        deal()
        if finished { BuildResults.record(program.id, missed: missed.count) }
    }

    /// Sets up the current step, with its choices in a fresh order.
    private func deal() {
        solved = false
        comparing = false
        typed = ""
        wrongPicks = []
        choices = finished ? [] : ([answer] + current.wrong.map(BuildProgram.tidy)).shuffled()
    }

    // MARK: - The end

    private var summary: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(program.isProse ? (missed.isEmpty ? "You had it." : "Missed this one.")
                 : missed.isEmpty ? "Built with no misses." : "Missed \(missed.count) of \(program.steps.count) steps.")
                .graspType(.title)
                .foregroundStyle(missed.isEmpty ? GRASPColor.success : GRASPColor.textPrimary)
            ForEach(program.isProse ? [] : missed.sorted(), id: \.self) { index in
                Text("Step \(index + 1): \(program.steps[index].why)")
                    .graspType(.body)
                    .foregroundStyle(GRASPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Now write the whole \(program.isProse ? "answer" : "program") on paper, without looking.")
                .graspType(.meta).foregroundStyle(GRASPColor.textTertiary)
            HStack(spacing: 8) {
                Button("Done") { dismiss() }
                    .buttonStyle(GRASPProminentButton())
                Button(program.isProse ? "Try again" : "Build again") { step = 0; missed = []; deal() }
                    .buttonStyle(GRASPQuietButton())
            }
        }
        .id("step")
    }
}
