// PayloadRecoveryTests.swift
// ChappieCoreTests
//
// The reactive path for a request the provider refused as too large (see PayloadRecovery).

import Testing
import Foundation
@testable import ChappieCore

// MARK: - Helpers

private func picture(_ seed: String = "A") -> AIMultimodalPart {
    .imageURL("data:image/jpeg;base64,\(seed)")
}

private func toolCall(_ id: String, _ name: String = "computer_window") -> AIToolCall {
    AIToolCall(id: id, type: "function", function: AIToolCallFunction(name: name, arguments: "{}"))
}

private func toolResult(_ id: String, _ text: String, name: String = "computer_window") -> AIMessage {
    AIMessage(role: "tool", content: text, tool_call_id: id, name: name)
}

/// One agentic step: the call, its result, and the pictures that came back with it.
private func step(_ index: Int, text: String = "ok", pictures: Int = 1) -> [AIMessage] {
    var messages = [
        AIMessage(role: "assistant", content: nil, toolCalls: [toolCall("call\(index)")]),
        toolResult("call\(index)", text)
    ]
    if pictures > 0 {
        var parts: [AIMultimodalPart] = [.text("Picture returned by `computer_window`:")]
        parts.append(contentsOf: (0..<pictures).map { picture("\(index)-\($0)") })
        messages.append(AIMessage(role: "user", multimodalParts: parts))
    }
    return messages
}

private func picturesIn(_ messages: [AIMessage]) -> Int {
    messages.reduce(0) { total, message in
        guard case .multimodal(let parts)? = message.content else { return total }
        return total + parts.filter { if case .imageURL = $0 { return true }; return false }.count
    }
}

// MARK: - Detection

@Suite("Payload recovery — what counts as too large")
struct PayloadRecoveryDetectionTests {

    @Test("A context-limit error is a size refusal")
    func contextLimit() {
        #expect(PayloadRecovery.isTooLarge(ChappieError.aiContextLimitExceeded))
    }

    @Test("A raw 413 is a size refusal")
    func raw413() {
        #expect(PayloadRecovery.isTooLarge(ProviderHTTPError(statusCode: 413, message: "no body", retryAfter: nil)))
    }

    @Test("The gateway code inside a normal stream is a size refusal")
    func gatewayCode() {
        let stream = ProviderStreamError(type: "FUNCTION_PAYLOAD_TOO_LARGE", message: "Request Entity Too Large")
        #expect(PayloadRecovery.isTooLarge(stream))
    }

    @Test("An overloaded provider is not")
    func overloaded() {
        #expect(!PayloadRecovery.isTooLarge(ProviderStreamError(type: "overloaded_error", message: "busy")))
        #expect(!PayloadRecovery.isTooLarge(URLError(.timedOut)))
        #expect(!PayloadRecovery.isTooLarge(ChappieError.networkError("connection reset")))
    }

    @Test("A stream cut that hid a size refusal is still one")
    func interrupted() {
        let error = StreamInterruptedError(
            underlying: ChappieError.aiContextLimitExceeded,
            partialText: "half an answer"
        )
        #expect(PayloadRecovery.isTooLarge(error))
    }
}

// MARK: - Level 1

@Suite("Payload recovery — pictures")
struct PayloadRecoveryPictureTests {

    @Test("All but the newest pictures become a note")
    func keepsNewest() {
        let history = step(1) + step(2) + step(3) + step(4) + step(5)
        #expect(picturesIn(history) == 5)

        let outcome = PayloadRecovery.shrink(history, level: 1)
        #expect(outcome.changed)
        #expect(picturesIn(outcome.history) == PayloadRecovery.keepImages)
        #expect(outcome.history.count == history.count)
    }

    @Test("Nothing is dropped when the pictures still fit")
    func noChange() {
        let history = step(1) + step(2)
        let outcome = PayloadRecovery.shrink(history, level: 1)
        #expect(!outcome.changed)
        #expect(outcome.history.count == history.count)
        #expect(picturesIn(outcome.history) == 2)
    }

    @Test("The note names the tool that returned the picture")
    func namesTheSource() {
        let history = step(1) + step(2) + step(3)
        let outcome = PayloadRecovery.shrink(history, level: 1)
        let text = outcome.history.flatMap { message -> [String] in
            guard case .multimodal(let parts)? = message.content else { return [] }
            return parts.compactMap { if case .text(let t) = $0 { return t }; return nil }
        }
        #expect(text.contains { $0.contains("`computer_window`") && $0.contains("omitted") })
    }

    @Test("Tool results keep their text and their call id")
    func pairingSurvives() {
        let history = step(1, text: "window 837, 150 elements") + step(2) + step(3)
        let outcome = PayloadRecovery.shrink(history, level: 1)
        let results = outcome.history.filter { $0.role == "tool" }
        #expect(results.count == 3)
        #expect(results.first?.tool_call_id == "call1")
        #expect(results.first?.contentString == "window 837, 150 elements")
    }
}

// MARK: - Level 2

@Suite("Payload recovery — long tool results")
struct PayloadRecoveryTextTests {

    @Test("Old results are shortened, the newest three are not")
    func shortensOldOnly() {
        let long = String(repeating: "x", count: 20_000)
        let history = step(1, text: long) + step(2, text: long) + step(3, text: long)
            + step(4, text: long) + step(5, text: long) + step(6, text: long)

        let outcome = PayloadRecovery.shrink(history, level: 2)
        #expect(outcome.changed)

        let results = outcome.history.filter { $0.role == "tool" }
        #expect(results.count == 6)
        #expect(results[0].contentString?.count ?? 0 < 2_000)
        #expect(results[5].contentString?.count == 20_000)
    }

    @Test("A shortened result keeps its head, its tail and a note about the cut")
    func headAndTail() {
        let text = String(repeating: "H", count: 5_000) + String(repeating: "T", count: 5_000)
        let shortened = PayloadRecovery.shorten(text)
        #expect(shortened.hasPrefix("HHH"))
        #expect(shortened.hasSuffix("TTT"))
        #expect(shortened.contains("characters cut"))
        #expect(shortened.count < text.count)
    }

    @Test("Level 2 does nothing when the old results are already short")
    func noChange() {
        // No pictures at all: level 1, which every level runs, has nothing to drop either.
        let history = step(1, text: "short", pictures: 0) + step(2, text: "short", pictures: 0)
            + step(3, text: "short", pictures: 0) + step(4, text: "short", pictures: 0)
            + step(5, text: "short", pictures: 0)
        let outcome = PayloadRecovery.shrink(history, level: 2)
        #expect(!outcome.changed)
    }
}

// MARK: - Level 3

@Suite("Payload recovery — whole steps")
struct PayloadRecoveryStepTests {

    private func longTurn() -> [AIMessage] {
        var history = [AIMessage(role: "user", content: "Open the project in Xcode and press Run.")]
        for index in 1...8 {
            history.append(contentsOf: step(index))
        }
        return history
    }

    @Test("The oldest steps go, the opening and the last steps stay")
    func dropsOldest() {
        let history = longTurn()
        let outcome = PayloadRecovery.shrink(history, level: 3)
        #expect(outcome.changed)
        #expect(outcome.history.count < history.count)

        // The opening request survives.
        #expect(outcome.history.first?.role == "user")
        #expect(outcome.history.first?.contentString?.contains("press Run") == true)

        // So do the newest exchanges.
        let toolIds = outcome.history.compactMap(\.tool_call_id)
        #expect(toolIds.contains("call7"))
        #expect(toolIds.contains("call8"))
        #expect(!toolIds.contains("call1"))
    }

    @Test("No tool result is left without its call")
    func pairingSurvives() {
        let outcome = PayloadRecovery.shrink(longTurn(), level: 3)
        var knownCalls: Set<String> = []
        for message in outcome.history {
            if let calls = message.tool_calls { knownCalls.formUnion(calls.map(\.id)) }
            if message.role == "tool" {
                #expect(message.tool_call_id.map { knownCalls.contains($0) } == true)
            }
        }
        #expect(outcome.history.first?.role != "tool")
    }

    @Test("A short turn is left alone")
    func nothingToDrop() {
        let history = [AIMessage(role: "user", content: "hi")] + step(1) + step(2)
        let outcome = PayloadRecovery.shrink(history, level: 3)
        #expect(!outcome.changed)
    }

    @Test("The ladder ends with far fewer pictures than it started with")
    func ladder() {
        let history = longTurn()
        var current = history
        var level = 0
        while level < PayloadRecovery.maxLevel {
            level += 1
            let outcome = PayloadRecovery.shrink(current, level: level)
            current = outcome.history
        }
        #expect(picturesIn(current) <= PayloadRecovery.keepImages)
        #expect(current.count < history.count)
    }
}
