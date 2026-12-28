import Foundation
import GRASPCore
import GRDB
import SwiftCrossUI

// A deck's first cards: written by the model from the course's notes, or
// brought in with a file. The Mac's `DeckDetailView.emptyDeckState` and
// `ChooseSourceFilesSheet`.

extension Library {
    /// The course's files, oldest note first, for choosing which to read.
    func courseMaterials(inCourse courseId: String) -> [Material] {
        (try? database.queue.read { db in
            try Material
                .filter(Column("courseId") == courseId && Column("deletedAt") == nil)
                .order(sql: "noteDate IS NULL, noteDate, title")
                .fetchAll(db)
        }) ?? []
    }

    /// Writes drafts into a deck from the course's notes, or from only the
    /// chosen ones. Runs as the course's card job, so its strip shows it.
    func generateCardsWithAI(fromCourse courseId: String, intoDeck deckId: String, only materialIds: Set<String>? = nil) {
        startCardJob("Reading your notes\u{2026}", courseId: courseId) { generator, database in
            do {
                let outcome = try await CardAI.generateCards(
                    fromCourse: courseId, intoDeck: deckId, onlyMaterialIds: materialIds,
                    using: generator, database: database)
                // The run can't tell a model that went away from one that
                // found nothing, so an empty result asks again.
                if case .generated(created: 0, _, _) = outcome, !Task.isCancelled, await !generator.isAvailable {
                    return Self.message(for: .generatorUnavailable)
                }
                return Self.generatedMessage(for: outcome, stopped: Task.isCancelled)
            } catch let error as CardAI.CourseGenerationError {
                return Self.message(for: error)
            } catch {
                return "Couldn't write cards. Try again."
            }
        }
    }

    nonisolated static func generatedMessage(for outcome: CardAI.CourseGenerationOutcome, stopped: Bool) -> String {
        switch outcome {
        case .noMaterials:
            return "Add this course's notes first. Cards are written from them."
        case .generated(created: 0, _, _):
            return stopped ? "No new cards were added." : "The AI didn't find anything new to ask about in these notes."
        case .generated(let created, _, let withoutText):
            var text = "Added \(created) new card\(created == 1 ? "" : "s"), marked AI and waiting for your review."
            if withoutText > 0 {
                text += " \(withoutText) file\(withoutText == 1 ? "" : "s") had no text to read."
            }
            return text
        }
    }

    nonisolated static func message(for error: CardAI.CourseGenerationError) -> String {
        switch error {
        case .generatorUnavailable:
            return "Couldn't write cards, because Ollama stopped answering. Settings shows its status."
        case .noReadableNotes:
            return "GRASP couldn't read any text in these files."
        case .deckMissing:
            return "This deck no longer exists."
        case .writeFailed(let created, _):
            return (created > 0 ? "Added \(created) card\(created == 1 ? "" : "s"), then stopped. " : "")
                + "Couldn't save the cards. Try again, and restart GRASP if it keeps happening."
        }
    }
}

/// A deck with no cards at all: one large action and the quieter ways in.
struct EmptyDeckPane: View {
    let library: Library
    let isAllCards: Bool
    /// Whether the course has any files to write cards from.
    let hasFiles: Bool
    let hasModel: Bool
    /// A card job is already running for this course.
    let isWriting: Bool
    let generate: () -> Void
    let chooseFiles: () -> Void
    let addFiles: () -> Void
    let newCard: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            if hasFiles {
                GRASPButton("Generate cards from your notes", kind: .primary) { generate() }.disabled(!hasModel || isWriting)
                caption(hasModel ? "Uses the files in this course."
                                 : "Set up a local AI model in Settings to write cards.")
                GRASPButton("Choose which files\u{2026}") { chooseFiles() }.disabled(!hasModel || isWriting)
                addButton
            } else {
                addButton
                caption("Add this course's notes first. Cards are written from them.")
            }
            QuietLink(title: "Add a card yourself", action: newCard).padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var addButton: some View {
        GRASPButton(library.isImporting ? "Adding\u{2026}" : isAllCards ? "Add files\u{2026}" : "Add files to this deck\u{2026}") {
            addFiles()
        }
        .disabled(library.isImporting)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(GRASPFont.meta).foregroundColor(GRASPColor.textTertiary)
    }
}

/// "Choose files": tick the course files the model should read.
struct ChooseSourceFilesSheet: View {
    let deckName: String
    let materials: [Material]
    let start: (Set<String>) -> Void
    let close: () -> Void
    @State var chosen: Set<String> = []
    @State var query = ""
    /// Each row costs layout time on every tick, so long courses page.
    @State var shown = 30

    var body: some View {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let matching = trimmed.isEmpty ? materials : materials.filter { $0.title.localizedCaseInsensitiveContains(trimmed) }
        GRASPSheet(eyebrow: "Generate cards", title: "Choose files",
                   message: "The AI reads only the files you tick and writes draft cards into \(deckName).",
                   ai: true, width: 520, confirm: { begin() }) {
            if materials.count > 6 {
                TextField("Filter by name", text: $query.changesOnly())
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(matching.prefix(shown)), id: \.id) { material in
                        row(material)
                    }
                    if matching.count > shown {
                        QuietLink(title: "Show more (\(matching.count - shown) left)") { shown += 30 }
                            .padding(.vertical, 12)
                    }
                    if matching.isEmpty {
                        Text("No files match.")
                            .font(GRASPFont.body)
                            .foregroundColor(GRASPColor.textTertiary)
                            .padding(.vertical, 12)
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(width: 470.0, height: 300.0)
            .edged(fill: GRASPColor.surface, edge: GRASPColor.hairline, radius: GRASPRadius.inner)
        } footer: {
            Text(chosen.isEmpty ? "Nothing ticked" : "\(chosen.count) file\(chosen.count == 1 ? "" : "s")")
                .font(GRASPFont.meta)
                .foregroundColor(GRASPColor.textTertiary)
                .fixedSize()
            Spacer()
            GRASPButton("Cancel") { close() }
            GRASPButton("Write cards", kind: .primary) { begin() }.disabled(chosen.isEmpty)
        }
    }

    private func row(_ material: Material) -> some View {
        let isChosen = chosen.contains(material.id)
        return HStack(spacing: 10) {
            TickBox(isOn: isChosen)
            VStack(alignment: .leading, spacing: 2) {
                Text(material.title)
                    .font(GRASPFont.body)
                    .foregroundColor(GRASPColor.textPrimary)
                    .lineLimit(1)
                if let date = material.noteDate {
                    Text(date.formatted(.dateTime.month(.abbreviated).day().year()))
                        .font(GRASPFont.meta)
                        .foregroundColor(GRASPColor.textTertiary)
                }
            }
            Spacer()
        }
        .padding(.vertical, 8)
        .onTapGesture {
            if isChosen { chosen.remove(material.id) } else { chosen.insert(material.id) }
        }
    }

    private func begin() {
        guard !chosen.isEmpty else { return }
        start(chosen)
        close()
    }
}
