import Foundation
import SwiftUI
import Testing
@testable import GRASP

@Suite("Dynamic Type")
struct DynamicTypeTests {
    static let all: [GRASPType] = [.display, .title, .rowTitle, .eyebrow, .body, .meta, .numeral, .numeralSmall,
                                   .studyPrompt, .studyAnswer, .prose, .lede, .lessonTitle, .proseH2, .mono, .formula]

    @Test("every type style keeps its DESIGN.md size at the default text size")
    func defaultSizes() {
        let expected: [GRASPType: CGFloat] = [
            .display: 36, .lessonTitle: 32, .numeral: 30, .studyPrompt: 26, .proseH2: 22, .lede: 19,
            .title: 18, .numeralSmall: 17, .studyAnswer: 17, .prose: 16, .formula: 16,
            .body: 14, .rowTitle: 14, .mono: 14, .meta: 12.5, .eyebrow: 12,
        ]
        #expect(expected.count == Self.all.count)
        for style in Self.all { #expect(style.size == expected[style], "\(style)") }
    }

    @Test("every type style grows with a text style suited to it")
    func textStyles() {
        // Bigger type never follows a smaller text style than smaller type does.
        let order: [Font.TextStyle] = [.caption2, .caption, .footnote, .callout, .body, .headline, .title3, .title2, .title, .largeTitle]
        for a in Self.all {
            for b in Self.all where a.size > b.size + 2 {
                let ra = order.firstIndex(of: a.textStyle) ?? -1
                let rb = order.firstIndex(of: b.textStyle) ?? -1
                #expect(ra >= rb, "\(a) (\(a.size)) follows a smaller style than \(b) (\(b.size))")
            }
        }
        #expect(GRASPType.display.textStyle == .largeTitle)
        #expect(GRASPType.body.textStyle == .body)
        #expect(GRASPType.meta.textStyle == .caption)
    }

    @Test("a raw size picks the nearest text style, smallest to largest")
    func sizeMapping() {
        #expect(Font.TextStyle.grasp(forSize: 11) == .caption2)
        #expect(Font.TextStyle.grasp(forSize: 12) == .caption)
        #expect(Font.TextStyle.grasp(forSize: 14) == .body)
        #expect(Font.TextStyle.grasp(forSize: 22) == .title2)
        #expect(Font.TextStyle.grasp(forSize: 30) == .largeTitle)
    }

    @Test("no view builds a fixed-size GRASP font; only hero numerals in Theme.swift may")
    func noFixedFontsInViews() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var offenders: [String] = []
        for dir in ["Sources/GRASP", "GRASPiOS"] {
            guard let walker = FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walker where url.pathExtension == "swift" && url.lastPathComponent != "Theme.swift" {
                let text = try String(contentsOf: url, encoding: .utf8)
                if text.contains(".custom(") && text.contains("fixedSize:") { offenders.append(url.lastPathComponent) }
            }
        }
        #expect(offenders.isEmpty, "\(offenders)")
    }
}

@Suite("VoiceOver wording")
struct VoiceOverWordingTests {
    @Test("an answer option reads its letter and text")
    func choiceLabel() {
        #expect(ChoiceSpeech.label(position: 0, text: "Paris") == "Choice A: Paris")
        #expect(ChoiceSpeech.label(position: 3, text: "4") == "Choice D: 4")
        #expect(ChoiceSpeech.letter(30) == "Z")
    }

    @Test("an option says nothing extra before checking, and its outcome after")
    func choiceValue() {
        // Options A=0, B=1, C=2; B is right.
        #expect(ChoiceSpeech.value(position: 0, selected: 0, correct: 1, answered: false) == "")
        #expect(ChoiceSpeech.value(position: 1, selected: 1, correct: 1, answered: true) == "Your answer, correct")
        #expect(ChoiceSpeech.value(position: 0, selected: 0, correct: 1, answered: true) == "Your answer, wrong")
        #expect(ChoiceSpeech.value(position: 1, selected: 0, correct: 1, answered: true) == "Correct answer")
        #expect(ChoiceSpeech.value(position: 2, selected: 0, correct: 1, answered: true) == "")
    }

    @Test("two options with the same text: only the picked one reads as picked, only one as right")
    func duplicateChoiceText() {
        let choices = ["Paris", "Lyon", "Paris", "Nice"]
        let correct = ChoiceSpeech.correctPosition(in: choices, correct: "Paris")
        #expect(correct == 0)
        let spoken = choices.indices.map { ChoiceSpeech.value(position: $0, selected: 0, correct: correct, answered: true) }
        #expect(spoken == ["Your answer, correct", "", "", ""])
        #expect(spoken.filter { $0.hasPrefix("Your answer") }.count == 1)
        // Before checking, nothing is announced for either duplicate.
        #expect(choices.indices.allSatisfy { ChoiceSpeech.value(position: $0, selected: 2, correct: correct, answered: false).isEmpty })
    }

    @Test("picking the right answer's text is graded right, whichever copy it is")
    func gradedByText() {
        let choices = ["Paris", "Lyon", "Paris", "Nice"]
        #expect(ChoiceSpeech.isCorrect(position: 0, in: choices, correct: "Paris"))
        #expect(ChoiceSpeech.isCorrect(position: 2, in: choices, correct: "Paris"))
        #expect(!ChoiceSpeech.isCorrect(position: 1, in: choices, correct: "Paris"))
        #expect(!ChoiceSpeech.isCorrect(position: 9, in: choices, correct: "Paris"))
    }

    @Test("duplicate options are dropped before they are shown, keeping the order")
    func distinctChoices() {
        #expect(ChoiceSpeech.distinct(["Paris", "Lyon", "Paris", "Nice"]) == ["Paris", "Lyon", "Nice"])
        #expect(ChoiceSpeech.distinct(nil) == [])
        #expect(ChoiceSpeech.distinct(["a", "b"]) == ["a", "b"])
    }

    @Test("the right option is found by its text; none when the answer is not among them")
    func correctPosition() {
        #expect(ChoiceSpeech.correctPosition(in: ["a", "b", "c"], correct: "c") == 2)
        #expect(ChoiceSpeech.correctPosition(in: ["a", "b"], correct: "z") == nil)
        #expect(ChoiceSpeech.value(position: 0, selected: 0, correct: nil, answered: true) == "Your answer, wrong")
    }

    @Test("the AI sparkle reads as AI, and no view draws it without that label")
    func sparkleLabel() throws {
        #expect(AIGlyph.spokenLabel == "AI")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var offenders: [String] = []
        for dir in ["Sources/GRASP", "GRASPiOS"] {
            guard let walker = FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walker where url.pathExtension == "swift" && url.lastPathComponent != "Controls.swift" {
                let text = try String(contentsOf: url, encoding: .utf8)
                if text.contains("Image(systemName: AIGlyph.symbol)") { offenders.append(url.lastPathComponent) }
            }
        }
        #expect(offenders.isEmpty, "\(offenders)")
    }
}

/// Forces Reduce Motion on with the debug launch flag, for one test.
private func withReducedMotion(_ body: () -> Void) {
    let key = "GRASPForceReduceMotion"
    let defaults = UserDefaults.standard
    let before = defaults.object(forKey: key)
    defer { if let before { defaults.set(before, forKey: key) } else { defaults.removeObject(forKey: key) } }
    defaults.set(true, forKey: key)
    body()
}

@Suite("Reduce Motion", .serialized)
struct ReduceMotionTests {
    @Test("opacity-only changes become instant")
    func instantTokens() {
        withReducedMotion {
            for token in [Motion.base, Motion.fade, Motion.countUp, Motion.numeral, Motion.thumb, Motion.swapOut, Motion.swapIn] {
                #expect(token == Motion.instant)
            }
        }
    }

    @Test("positional motion becomes a quick fade")
    func quickTokens() {
        withReducedMotion {
            for token in [Motion.glide, Motion.glideInOut, Motion.snappy, Motion.settle, Motion.bouncy, Motion.fill, Motion.sweep] {
                #expect(token == Motion.quick)
            }
            #expect(Motion.choose(Motion.inOut(Motion.glideDuration), reduceMotion: false) == Motion.quick)
        }
    }
}

/// Reads the palette straight from Theme.swift, so the contrast check sees
/// exactly the hex values the app ships.
@Suite("Contrast")
struct ContrastTests {
    typealias Pair = (light: UInt32, dark: UInt32)

    static func palette() throws -> [String: Pair] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("Sources/GRASP/Shared/Theme.swift"), encoding: .utf8)
        let pattern = try NSRegularExpression(pattern: #"static let (\w+) = dynamic\(light: 0x([0-9A-Fa-f]{6}), dark: 0x([0-9A-Fa-f]{6})\)"#)
        var colors: [String: Pair] = [:]
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let part = { (i: Int) in String(text[Range(match.range(at: i), in: text)!]) }
            colors[part(1)] = (UInt32(part(2), radix: 16)!, UInt32(part(3), radix: 16)!)
        }
        return colors
    }

    static func luminance(_ hex: UInt32) -> Double {
        let channels = [16, 8, 0].map { Double((hex >> UInt32($0)) & 0xFF) / 255 }
            .map { $0 <= 0.03928 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2]
    }

    static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    static let surfaces = ["canvas", "inset", "surface", "surfaceRaised"]
    static let tints = ["accentSoft", "successSoft", "rejectedSoft"]

    @Test("text colors clear 4.5:1 on every surface and soft tint, in both modes")
    func textContrast() throws {
        let colors = try Self.palette()
        var failures: [String] = []
        for text in ["textPrimary", "textSecondary", "textTertiary", "accent", "success", "rejected"] {
            for background in Self.surfaces + Self.tints {
                let (fg, bg) = (try #require(colors[text]), try #require(colors[background]))
                for (mode, f, b) in [("light", fg.light, bg.light), ("dark", fg.dark, bg.dark)] where Self.ratio(f, b) < 4.5 {
                    failures.append("\(text) on \(background), \(mode): \(Self.ratio(f, b))")
                }
            }
        }
        #expect(failures.isEmpty, "\(failures)")
    }

    @Test("accentMuted, a fill for progress and step dots, clears 3:1 on every surface")
    func fillContrast() throws {
        let colors = try Self.palette()
        let fill = try #require(colors["accentMuted"])
        for background in Self.surfaces {
            let bg = try #require(colors[background])
            #expect(Self.ratio(fill.light, bg.light) >= 3, "light on \(background)")
            #expect(Self.ratio(fill.dark, bg.dark) >= 3, "dark on \(background)")
        }
    }
}

@Suite("Sample notes VoiceOver")
struct SampleVoiceOverTests {
    @Test("the tour card reads the sample offer and a load failure when they show")
    func coachCardLabel() {
        let plain = CoachCard.spokenLabel(progress: "1 of 7", title: "Welcome to GRASP",
                                          body: "Here's the quick tour.", sampleLine: nil, failure: nil)
        #expect(plain == "1 of 7. Welcome to GRASP. Here's the quick tour.")

        let offer = CoachCard.spokenLabel(progress: "1 of 7", title: "Welcome to GRASP",
                                          body: "Here's the quick tour.", sampleLine: CoachCard.sampleLine,
                                          failure: "Couldn't load the sample notes.")
        #expect(offer == "1 of 7. Welcome to GRASP. Here's the quick tour. "
                + "Try it on six sample cards about how memory works, or take the tour without them. "
                + "Couldn't load the sample notes.")
        #expect(!offer.contains(".."))
    }

    @Test("the Undo bar announces its message and that Undo is on offer")
    func undoAnnouncement() {
        #expect(UndoNotice.announcement(for: "Removed the sample notes.") == "Removed the sample notes. Undo available.")
        #expect(UndoNotice.announcement(for: "Card deleted") == "Card deleted. Undo available.")
    }

    @Test("the Undo bar stays up longer while VoiceOver runs, never shorter")
    func undoDuration() {
        #expect(UndoNotice.duration(8, voiceOverRunning: false) == 8)
        #expect(UndoNotice.duration(8, voiceOverRunning: true) == UndoNotice.voiceOverSeconds)
        #expect(UndoNotice.voiceOverSeconds == 20)
        #expect(UndoNotice.duration(30, voiceOverRunning: true) == 30)
    }
}
