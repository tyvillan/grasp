import Foundation

/// How an exam page is arranged for reading: every skill once, grouped by
/// topic, and the document's parts sorted into topics, practice and
/// assignments. Presentation only; nothing here changes what is stored.
public enum ExamLayout {
    public enum Topic: String, CaseIterable, Sendable {
        case functions, control, dataIO, structsFiles, classes, other

        public var label: String {
            switch self {
            case .functions: return "Functions"
            case .control: return "Loops and decisions"
            case .dataIO: return "Data types and input/output"
            case .structsFiles: return "Structs and files"
            case .classes: return "Classes and OOP"
            case .other: return "Other"
            }
        }

        fileprivate var keywords: [String] {
            switch self {
            case .classes: return ["class", "constructor", "accessor", "mutator", "getter", "setter", "private member",
                                   "object oriented", "object-oriented", "oop programming", "encapsulat", "inherit"]
            case .functions: return ["function", "parameter", "call by", "call-by", "pass by", "prototype", "return type",
                                     "separate compilation", "header file", ".h,"]
            case .structsFiles: return ["struct", "file input", "ifstream", "ofstream", "dot operator", "file i/o", "file output"]
            case .control: return ["loop", "while", "for ", "if/", "if ", "else", "condition", "flow of control", "yes or no",
                                   "math", "expression", "switch", "boolean logic"]
            case .dataIO: return ["data type", "variable", "cin", "cout", "input and output", "i/o", "format", "magic formula",
                                  "string", "double", "char", "int,", "bool", "declaration", "precision"]
            case .other: return []
            }
        }
    }

    public static func topic(for skill: String) -> Topic {
        let text = skill.lowercased()
        for topic in [Topic.classes, .functions, .structsFiles, .control, .dataIO]
        where topic.keywords.contains(where: { text.contains($0) }) { return topic }
        return .other
    }

    /// The same skill worded the same way in two parts is one skill.
    static func key(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    public struct Bucket: Sendable {
        public let topic: Topic
        public let skills: [StudyGuideActions.Skill]
    }

    /// Every distinct skill in the parts, grouped by topic in a fixed order.
    /// nil when most skills fit no topic (a subject these keywords don't
    /// know), so the page falls back to the document's own parts. nil too for
    /// an AI-written guide (`aiWritten`): these topics are C++ keywords, and
    /// a guide for any other subject would land under headings like "Loops
    /// and decisions". Its skills show under its own parts instead.
    public static func bucketSkills(_ parts: [StudyGuideActions.PagePart], aiWritten: Bool = false) -> [Bucket]? {
        guard !aiWritten else { return nil }
        var seen = Set<String>()
        var grouped: [Topic: [StudyGuideActions.Skill]] = [:]
        var total = 0
        for skill in parts.flatMap(\.skills) where seen.insert(key(skill.text)).inserted {
            grouped[topic(for: skill.text), default: []].append(skill)
            total += 1
        }
        guard total >= 4, Double(grouped[.other]?.count ?? 0) / Double(total) < 0.5 else { return nil }
        return Topic.allCases.compactMap { topic in
            grouped[topic].map { Bucket(topic: topic, skills: $0) }
        }
    }

    public enum Band: Int, CaseIterable, Sendable {
        case topics, practice, assignments

        public var label: String {
            switch self {
            case .topics: return "Topics"
            case .practice: return "Practice"
            case .assignments: return "Assignments"
            }
        }
    }

    public static func band(for part: StudyGuideActions.PagePart) -> Band {
        let title = part.title.lowercased()
        if title.contains("assignment") { return .assignments }
        if part.examples.contains(where: { $0.example.isPractice })
            || ["practice", "sample", "kinds of exam question", "kinds of question"].contains(where: title.contains) {
            return .practice
        }
        return .topics
    }

    /// A definition the guide already gives for this skill: a term whose
    /// name appears in the skill's wording, or the other way round. The
    /// longest match wins, so "default constructor" beats "constructor".
    public static func definition(for skill: String,
                                  terms: [StudyGuideDocument.Term]) -> StudyGuideDocument.Term? {
        let text = skill.lowercased()
        return terms
            .filter { !$0.definition.isEmpty && $0.term.count >= 4 }
            .filter { text.contains($0.term.lowercased()) || $0.term.lowercased().contains(text) }
            .max { $0.term.count < $1.term.count }
    }
}

// MARK: - An exam in parts, each with its lectures

extension ExamLayout {
    /// One part of the exam as the page shows it: a heading with its share of
    /// the questions, the lectures it covers, then the guide's own worked
    /// examples for the whole part.
    public struct ExamSection: Identifiable, Sendable {
        public var id: String { number.map { "part\($0)" } ?? "more" }
        public let number: Int?
        /// "Lectures 1 to 5", or "More practice" for parts that fit no exam part.
        public let title: String
        public let questionCount: Int?
        public let lectures: [StudyGuideActions.PagePart]
        /// The exam part's own entry (its worked examples), when it has anything in it.
        public let overview: StudyGuideActions.PagePart?
    }

    /// The page's parts grouped under the exam's parts: a guide like "Part 1:
    /// Lectures 1 to 5, 10 questions" followed by a part per lecture shows
    /// each lecture under its exam part instead of as a flat run of cards all
    /// labelled "Part 1". nil when the guides have no such shape (fewer than
    /// two parts with a question count, or no lectures under them), so the
    /// page keeps its plain list.
    public static func sections(_ parts: [StudyGuideActions.PagePart]) -> [ExamSection]? {
        var heads: [Int: StudyGuideActions.PagePart] = [:]
        for part in parts where part.questionCount != nil {
            if let number = part.number, heads[number] == nil { heads[number] = part }
        }
        guard heads.count >= 2 else { return nil }
        let headIds = Set(heads.values.map(\.id))
        var sections = heads.keys.sorted().map { number -> ExamSection in
            let head = heads[number]!
            let hasContent = !head.examples.isEmpty || !head.skills.isEmpty || !head.traps.isEmpty
                || !head.notes.isEmpty || !head.terms.isEmpty || !head.formulas.isEmpty || !head.remember.isEmpty
            return ExamSection(number: number, title: sectionTitle(head.title, number: number),
                               questionCount: head.questionCount,
                               lectures: parts.filter { $0.number == number && !headIds.contains($0.id) },
                               overview: hasContent ? head : nil)
        }
        guard sections.contains(where: { !$0.lectures.isEmpty }) else { return nil }
        let rest = parts.filter { part in !headIds.contains(part.id) && !(part.number.map { heads[$0] != nil } ?? false) }
        if !rest.isEmpty {
            sections.append(ExamSection(number: nil, title: "More practice", questionCount: nil, lectures: rest, overview: nil))
        }
        return sections
    }

    /// "Lectures 1 to 5 · Worked examples" heads its section as "Lectures 1 to 5".
    static func sectionTitle(_ title: String, number: Int) -> String {
        var text = title
        for suffix in [" · Worked examples", " · worked examples", ": Worked examples"] where text.hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count))
        }
        text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? "Part \(number)" : text
    }

    /// "Lecture 17 · What an Extra Worker Is Worth" → ("Lecture 17", "What an
    /// Extra Worker Is Worth"), so a card can carry the lecture as its small
    /// label instead of a "Part 3" every card in the section shares.
    public static func lectureHeading(_ title: String) -> (label: String?, title: String) {
        guard let match = title.firstMatch(of: /^(Lectures?\s+[0-9][^·]*?)\s*·\s*(.+)$/) else { return (nil, title) }
        return (String(match.1), String(match.2))
    }

    /// A part's skills and traps with the lead guide's (the professor's) first
    /// and what other guides add kept apart, so the same idea worded twice
    /// doesn't read as twice the work. A line another guide words almost the
    /// same way is dropped; anything else is kept, under `moreSkills` and
    /// `moreTraps`.
    public struct Focus: Sendable {
        public let skills: [StudyGuideActions.Skill]
        public let traps: [String]
        public let moreSkills: [StudyGuideActions.Skill]
        public let moreTraps: [String]
    }

    public static func focus(_ part: StudyGuideActions.PagePart) -> Focus {
        guard part.sources.count > 1, let lead = part.sources.first?.guideId else {
            return Focus(skills: part.skills, traps: part.traps, moreSkills: [], moreTraps: [])
        }
        var skills = part.skills.filter { $0.guideId == lead }
        var more = part.skills.filter { $0.guideId != lead }
        if skills.isEmpty { skills = more; more = [] }
        more = more.filter { extra in !skills.contains { restates(extra.text, $0.text) } }
        let leadTraps = min(part.leadTrapCount ?? part.traps.count, part.traps.count)
        var traps = Array(part.traps.prefix(leadTraps))
        var moreTraps = Array(part.traps.dropFirst(leadTraps))
        if traps.isEmpty { traps = moreTraps; moreTraps = [] }
        moreTraps = moreTraps.filter { extra in !traps.contains { restates(extra, $0) } }
        return Focus(skills: skills, traps: traps, moreSkills: more, moreTraps: moreTraps)
    }

    /// Two lines that say nearly the same thing: most of the shorter one's
    /// words (by stem) are in the other.
    static func restates(_ a: String, _ b: String) -> Bool {
        let x = stems(a), y = stems(b)
        let smaller = min(x.count, y.count)
        guard smaller >= 3 else { return false }
        return Double(x.intersection(y).count) / Double(smaller) >= 0.7
    }

    private static let filler: Set<String> = [
        "the", "and", "for", "with", "from", "that", "this", "what", "which", "when", "how", "one", "more", "most",
        "than", "into", "out", "each", "their", "your", "you", "about", "between", "based", "its", "are", "not",
    ]

    private static func stems(_ text: String) -> Set<String> {
        let words: [String] = text.lowercased().split { !$0.isLetter }.map(String.init)
        let kept: [String] = words.filter { $0.count > 2 && !filler.contains($0) }
        return Set(kept.map { String($0.prefix(5)) })
    }
}
