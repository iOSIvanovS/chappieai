import Testing
import Foundation
@testable import ChappieCore

@Suite("Typing: the keyboard fallback")
struct ComputerUseTypingTests {

    @Test("plain text is one run")
    func plain() {
        #expect(AXTyping.pieces("hello") == [.text("hello")])
    }

    @Test("a line break becomes a Return press between two runs")
    func newline() {
        #expect(AXTyping.pieces("a\nb") == [.text("a"), .returnKey, .text("b")])
    }

    @Test("a trailing break still presses Return, an empty string types nothing")
    func edges() {
        #expect(AXTyping.pieces("go\n") == [.text("go"), .returnKey])
        #expect(AXTyping.pieces("").isEmpty)
    }

    @Test("a run is cut into events of bounded size")
    func chunkSize() {
        let parts = AXTyping.chunks(String(repeating: "a", count: 40), maxUnits: 16)
        #expect(parts.map { $0.utf16.count } == [16, 16, 8])
        #expect(parts.joined() == String(repeating: "a", count: 40))
    }

    @Test("a two-unit character is never split across events")
    func surrogates() {
        let text = String(repeating: "😀", count: 5)
        let parts = AXTyping.chunks(text, maxUnits: 5)
        #expect(parts.joined() == text)
        #expect(parts.allSatisfy { $0.utf16.count <= 5 })
        #expect(parts.allSatisfy { $0.unicodeScalars.count == $0.count })
    }

    @Test("type needs a value and takes it verbatim")
    func chooser() {
        #expect(ActChooser.choose(word: "type", value: "hi", declared: ["AXPress"], label: "field") == .type("hi"))
        if case .refused = ActChooser.choose(word: "type", value: nil, declared: [], label: "field") {
        } else {
            Issue.record("type without a value must be refused")
        }
    }

    @Test("the verdict names the keyboard and does not claim the keys were lost")
    func verdict() {
        let text = ActVerdict.sentence(.type("abc"), handle: 7, label: "field", before: "value=", after: "value=")
        #expect(text.contains("typed"))
        #expect(text.contains("does not prove"))
        #expect(!text.lowercased().contains("mouse"))
    }

    @Test("a changed value is reported as a change")
    func verdictChanged() {
        let text = ActVerdict.sentence(.type("abc"), handle: 7, label: "field", before: "value=", after: "value=abc")
        #expect(text.contains("State changed"))
    }
}
