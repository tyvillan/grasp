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

    /// Which option is the right one: the first whose text is the answer.
    /// Options are told apart by position, so two with the same text are
    /// never both picked or both marked right.
    static func correctPosition(in choices: [String], correct: String) -> Int? {
        choices.firstIndex(of: correct)
    }

    /// Nothing before an answer is checked; after, the outcome of this option.
    static func value(position: Int, selected: Int?, correct: Int?, answered: Bool) -> String {
        guard answered else { return "" }
        if position == correct { return position == selected ? "Your answer, correct" : "Correct answer" }
        if position == selected { return "Your answer, wrong" }
        return ""
    }
}

extension View {
    /// Reads a multiple-choice option as one element: "Choice B: Paris",
    /// selected while it is picked, then its outcome once checked.
    func choiceSpeech(position: Int, text: String, selected: Int?, correct: Int?, answered: Bool) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(ChoiceSpeech.label(position: position, text: text))
            .accessibilityValue(ChoiceSpeech.value(position: position, selected: selected, correct: correct, answered: answered))
            .accessibilityAddTraits(selected == position ? [.isButton, .isSelected] : .isButton)
    }
}
