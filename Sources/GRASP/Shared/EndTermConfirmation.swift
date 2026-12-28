import SwiftUI
import GRASPCore

extension View {
    /// "End Fall 2026?", the same sheet on Mac and iPhone.
    func endTermConfirmation(_ term: Binding<Semester?>) -> some View {
        modifier(EndTermConfirmationModifier(term: term))
    }
}

private struct EndTermConfirmationModifier: ViewModifier {
    @Environment(AppStore.self) private var store
    @Binding var term: Semester?

    func body(content: Content) -> some View {
        content.sheet(item: $term) { term in
            ConfirmationSheet(
                icon: "calendar.badge.checkmark", title: "End \(term.name)?",
                message: EndTermCopy.message(courses: store.courses(inSemester: term.id).count),
                confirmTitle: "End semester", isDestructive: false
            ) {
                try? store.endTerm(term)
            }
        }
    }
}

enum EndTermCopy {
    static func message(courses: Int) -> String {
        let subject = courses == 1 ? "Its course moves" : "Its \(courses) courses move"
        // Archiving lives on the Mac only.
        #if os(iOS)
        let archive = "To stop a course's reviews, archive it on your Mac."
        #else
        let archive = "To stop a course's reviews, archive it."
        #endif
        return "\(subject) to Past terms. Nothing is deleted, and cards that are due still come up for review. \(archive)"
    }
}
