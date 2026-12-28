import Foundation

/// Whether a multiple-choice question gives its answer away by shape.
///
/// Models writing four options tend to make the right one the careful,
/// qualified, complete sentence and the wrong ones short throwaways. A
/// student learns to pick the longest option without reading the question:
/// in one course's saved questions the right answer was the longest of the
/// four 88% of the time, against 25% by chance. The prompt asks for options
/// of matching length; this is the check that catches the ones that still
/// come back lopsided.
public enum ChoiceBalance {
    /// How much longer than every wrong option the right one may be before it
    /// stands out: a quarter longer and at least this many characters more.
    /// Both, so that "$4,000" beside "$400" and a one-word gap between two
    /// sentences both pass.
    static let ratio = 1.25
    static let minimumGap = 10

    /// True when the correct option is clearly longer than every other one.
    public static func correctStandsOut(_ choices: [String], correct: Int) -> Bool {
        guard choices.indices.contains(correct), choices.count > 1 else { return false }
        let lengths = choices.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).count }
        let others = lengths.enumerated().filter { $0.offset != correct }.map(\.element)
        guard let longestOther = others.max() else { return false }
        let right = lengths[correct]
        return Double(right) > Double(longestOther) * ratio && right - longestOther >= minimumGap
    }
}
