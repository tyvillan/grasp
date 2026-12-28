import Foundation
import GRASPCore
import GRDB
import SwiftCrossUI

// Undo after a delete, and the Library's "Recently deleted" list: the Mac's
// `RecentlyDeleted.swift`. Deletes are soft, so both only clear a date.

/// A short-lived "3 cards deleted" with an Undo button.
struct UndoNotice: Identifiable {
    let id = UUID()
    let message: String
    let undo: @MainActor () -> Void

    /// How long the bar stays up, as on the Mac.
    static let seconds = 8.0
}

/// A deleted deck or card in the "Recently deleted" list.
struct DeletedEntry: Equatable, Sendable {
    let id: String
    let title: String
    let detail: String
    let isDeck: Bool
}

extension Library {
    // MARK: - Undo

    /// Offers Undo for a few seconds. A newer notice replaces it.
    func postUndo(_ message: String, undo: @escaping @MainActor () -> Void) {
        let notice = UndoNotice(message: message, undo: undo)
        undoNotice = notice
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(UndoNotice.seconds))
            if self?.undoNotice?.id == notice.id { self?.undoNotice = nil }
        }
    }

    func dismissUndo() { undoNotice = nil }

    // MARK: - Deleting

    func deleteCards(_ cardIds: [String]) {
        guard !cardIds.isEmpty, change({ try CardActions.delete(cardIds, db: $0) }) else { return }
        postUndo(cardIds.count == 1 ? "Card deleted" : "\(cardIds.count) cards deleted") { [weak self] in
            self?.restoreCards(cardIds)
        }
    }

    func deleteDeck(_ deckId: String, movingCardsTo target: String?) {
        // The bar is as wide as its text, so a long name is cut to fit.
        var name = decks.first { $0.id == deckId }?.name ?? "Deck"
        if name.count > 40 { name = name.prefix(38).trimmingCharacters(in: .whitespaces) + "\u{2026}" }
        // Deleting a deck by moving its cards leaves nothing to say which
        // ones were its own, so they are noted first for Undo to move back.
        var moved: [String] = []
        let deleted = change { db in
            if target != nil {
                moved = try String.fetchAll(db, sql: """
                    SELECT deckCard.cardId FROM deckCard JOIN card ON card.id = deckCard.cardId
                    WHERE deckCard.deckId = ? AND card.deletedAt IS NULL ORDER BY deckCard.sortIndex
                    """, arguments: [deckId])
            }
            try LibraryActions.deleteDeck(deckId, migrateCardsTo: target, db: db)
        }
        guard deleted else { return }
        postUndo("Deck \u{201C}\(name)\u{201D} deleted") { [weak self, moved] in
            self?.change { db in
                try LibraryActions.restoreDeck(deckId, db: db)
                if !moved.isEmpty { try CardActions.move(moved, toDeck: deckId, db: db) }
            }
        }
    }

    // MARK: - Restoring

    func restoreCards(_ cardIds: [String]) {
        change { try CardActions.restore(cardIds, db: $0) }
    }

    func restore(_ entry: DeletedEntry) {
        change { db in
            if entry.isDeck {
                try LibraryActions.restoreDeck(entry.id, db: db)
            } else {
                try CardActions.restore([entry.id], db: db)
            }
        }
    }

    /// Deleted decks, then cards deleted on their own, newest first.
    nonisolated static func recentlyDeleted(_ db: Database) throws -> [DeletedEntry] {
        let decks = try LibraryActions.recentlyDeletedDecks(db: db).map { item in
            DeletedEntry(id: item.id, title: item.deck.name,
                         detail: "Deck \u{00B7} \(item.cardCount) card\(item.cardCount == 1 ? "" : "s")", isDeck: true)
        }
        let cards = try CardActions.recentlyDeleted(db: db).map { item in
            DeletedEntry(id: item.id, title: item.card.front,
                         detail: "Card" + (item.deckName.map { " \u{00B7} from \($0)" } ?? ""), isDeck: false)
        }
        return decks + cards
    }
}

/// The bar at the bottom of the page while an undo is on offer. It reads the
/// notice in its own body, so showing it doesn't redraw the page behind it.
struct UndoBar: View {
    let library: Library

    var body: some View {
        if let notice = library.undoNotice {
            HStack(spacing: 14) {
                Text(notice.message)
                    .font(GRASPFont.body)
                    .foregroundColor(GRASPColor.textPrimary)
                    .fixedSize()
                GRASPButton("Undo") {
                    library.dismissUndo()
                    notice.undo()
                }
                Text("\u{2715}")
                    .font(Font.system(size: 11, weight: .semibold))
                    .foregroundColor(GRASPColor.textTertiary)
                    .padding(6)
                    .onTapGesture { library.dismissUndo() }
            }
            .padding(.leading, 18)
            .padding(.trailing, 10)
            .padding(.vertical, 8)
            .edged(fill: GRASPColor.surfaceRaised, edge: GRASPColor.hairlineStrong, radius: GRASPRadius.card)
            .fixedSize()
            .padding(.bottom, 20)
        }
    }
}
