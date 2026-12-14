import SwiftUI

/// What VoiceOver says for one multiple-choice option in Learn and Test:
/// its letter and text, and once it matters, whether it is picked, right or
/// wrong. Kept apart from the views so it can be tested.
enum ChoiceSpeech {
    /// "A", "B"... as shown in the option's marker.
    static func letter(_ position: Int) -> String {
        String(UnicodeScalar(65 + min(max(position, 0), 25))!)
    }

    /// "Choice B: Paris".
    static func label(position: Int, text: String) -> String {
        "Choice \(letter(position)): \(text)"
    }

    /// Nothing before an answer is checked; after, the outcome of this option.
    static func value(choice: String, selected: String?, correct: String, answered: Bool) -> String {
        guard answered else { return "" }
        if choice == correct { return choice == selected ? "Your answer, correct" : "Correct answer" }
        if choice == selected { return "Your answer, wrong" }
        return ""
    }
}

extension View {
    /// Reads a multiple-choice option as one element: "Choice B: Paris",
    /// selected while it is picked, then its outcome once checked.
    func choiceSpeech(position: Int, text: String, selected: String?, correct: String, answered: Bool) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(ChoiceSpeech.label(position: position, text: text))
            .accessibilityValue(ChoiceSpeech.value(choice: text, selected: selected, correct: correct, answered: answered))
            .accessibilityAddTraits(selected == text ? [.isButton, .isSelected] : .isButton)
    }
}
