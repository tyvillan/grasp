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
        #expect(ChoiceSpeech.value(choice: "A", selected: "A", correct: "B", answered: false) == "")
        #expect(ChoiceSpeech.value(choice: "B", selected: "B", correct: "B", answered: true) == "Your answer, correct")
        #expect(ChoiceSpeech.value(choice: "A", selected: "A", correct: "B", answered: true) == "Your answer, wrong")
        #expect(ChoiceSpeech.value(choice: "B", selected: "A", correct: "B", answered: true) == "Correct answer")
        #expect(ChoiceSpeech.value(choice: "C", selected: "A", correct: "B", answered: true) == "")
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
