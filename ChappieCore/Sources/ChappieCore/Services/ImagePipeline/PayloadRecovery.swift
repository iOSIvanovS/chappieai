// PayloadRecovery.swift
// ChappieCore
//
// What to do after a provider refuses a request as too large (HTTP 413, FUNCTION_PAYLOAD_TOO_LARGE).
//
// WHY REACTIVE: the bulk of a request is pictures, and pictures in tool results are the state the
// model is working with. A preventive cap would throw away pictures that still fit, on every turn,
// to protect against a limit that most turns never reach. So nothing happens until the provider
// actually says no.
//
// Then the history is made smaller in three steps, cheapest first:
//   1. every picture except the last `keepImages` becomes a one-line note;
//   2. the text of old tool results is shortened, keeping its head and its tail;
//   3. the oldest complete tool exchanges are replaced by a single note.
//
// Every step keeps tool_call / tool result pairing intact: a provider rejects an orphaned result
// exactly as readily as an oversized body, and that failure is harder to explain to the model.
//
// Not done here, on purpose: the live ScreenFrame tail of mouse-era tools. It is one picture and
// is not part of the history this file shrinks.
//
// The shrinking is applied to the history the orchestrator is about to send AND keeps it, so the
// next step of the same turn does not pay for the same refusal again.

import Foundation

public enum PayloadRecovery {

    /// How many shrink-and-resend attempts one request may make before the error is reported.
    public static let maxLevel = 3

    /// Pictures that survive level 1. Two is the step being worked on plus the one before it.
    public static let keepImages = 2

    /// Tool results newer than this are never shortened: they are what the model is acting on.
    public static let keepRecentResults = 3

    /// Longest a shortened tool result may keep, head and tail together.
    public static let shortenedToolResult = 1400

    /// Complete tool exchanges that survive level 3, besides the opening messages.
    public static let keepRecentExchanges = 2

    // MARK: - Outcome

    public struct Outcome: Sendable {
        public let history: [AIMessage]
        /// False when the level found nothing left to remove: the caller must give up instead of
        /// re-sending an identical request and paying for the same refusal again.
        public let changed: Bool
        public let summary: String

        public init(history: [AIMessage], changed: Bool, summary: String) {
            self.history = history
            self.changed = changed
            self.summary = summary
        }
    }

    // MARK: - Detection

    /// True when the provider refused the request because of its SIZE, not because of its content.
    ///
    /// Covers every shape the refusal arrives in: a mapped context-limit error, a raw 413, and the
    /// `FUNCTION_PAYLOAD_TOO_LARGE` code gateways put inside an otherwise normal stream.
    public static func isTooLarge(_ error: Error) -> Bool {
        if let interrupted = error as? StreamInterruptedError {
            return isTooLarge(interrupted.underlying)
        }
        if let chappie = error as? ChappieError {
            switch chappie {
            case .aiContextLimitExceeded:
                return true
            case .networkError(let message):
                return looksTooLarge(message)
            default:
                return false
            }
        }
        if let http = error as? ProviderHTTPError {
            return http.statusCode == 413 || looksTooLarge(http.message)
        }
        if let stream = error as? ProviderStreamError {
            return looksTooLarge(stream.type) || looksTooLarge(stream.message)
        }
        return false
    }

    private static let sizeMarkers = [
        "payload_too_large", "payload too large", "entity too large", "request too large",
        "content too large", "body too large", "request entity", "413"
    ]

    private static func looksTooLarge(_ text: String?) -> Bool {
        guard let text, !text.isEmpty else { return false }
        let lower = text.lowercased()
        return sizeMarkers.contains { lower.contains($0) }
    }

    // MARK: - Shrinking

    /// Returns the history reduced to `level` (1...maxLevel). Levels accumulate: level 2 assumes
    /// level 1 has already run, which is how the orchestrator calls it.
    public static func shrink(_ history: [AIMessage], level: Int) -> Outcome {
        guard level >= 1 else { return Outcome(history: history, changed: false, summary: "") }

        var result = history
        var notes: [String] = []

        let pictures = dropOldPictures(&result)
        if pictures > 0 { notes.append("\(pictures) picture(s) replaced by a note") }

        if level >= 2 {
            let shortened = shortenOldToolResults(&result)
            if shortened > 0 { notes.append("\(shortened) old tool result(s) shortened") }
        }

        if level >= 3 {
            let removed = dropOldestExchanges(&result)
            if removed > 0 { notes.append("\(removed) message(s) of earlier steps dropped") }
        }

        return Outcome(history: result, changed: !notes.isEmpty, summary: notes.joined(separator: ", "))
    }

    // MARK: - Level 1: pictures

    /// Replaces every picture except the newest `keepImages`, naming the tool that returned it.
    /// The name matters: a note that says which step carried the picture lets the model ask for a
    /// fresh look instead of assuming it never saw that window.
    private static func dropOldPictures(_ messages: inout [AIMessage]) -> Int {
        var pictures: [(message: Int, part: Int, source: String)] = []
        var lastTool = "an earlier step"

        for (index, message) in messages.enumerated() {
            if case .multimodal(let parts)? = message.content {
                for (partIndex, part) in parts.enumerated() {
                    if case .imageURL = part {
                        pictures.append((index, partIndex, lastTool))
                    }
                }
            }
            // Updated after the message: the pictures of a user message belong to the tool result
            // that immediately precedes it.
            if message.role == "tool", let name = message.name, !name.isEmpty { lastTool = name }
        }

        guard pictures.count > keepImages else { return 0 }

        var replacements: [Int: [Int: String]] = [:]
        for picture in pictures.prefix(pictures.count - keepImages) {
            replacements[picture.message, default: [:]][picture.part] = picture.source
        }

        var dropped = 0
        for (index, partsToReplace) in replacements {
            guard case .multimodal(let parts)? = messages[index].content else { continue }
            var newParts: [AIMultimodalPart] = []
            newParts.reserveCapacity(parts.count)
            for (partIndex, part) in parts.enumerated() {
                if let source = partsToReplace[partIndex] {
                    newParts.append(.text(pictureNote(source: source)))
                    dropped += 1
                } else {
                    newParts.append(part)
                }
            }
            messages[index].content = .multimodal(newParts)
        }
        return dropped
    }

    static func pictureNote(source: String) -> String {
        "[picture from `\(source)` omitted: the request outgrew the provider's size limit. "
        + "Take a fresh look if you still need it.]"
    }

    // MARK: - Level 2: long tool results

    private static func shortenOldToolResults(_ messages: inout [AIMessage]) -> Int {
        let toolIndexes = messages.indices.filter { messages[$0].role == "tool" }
        guard toolIndexes.count > keepRecentResults else { return 0 }

        var shortened = 0
        for index in toolIndexes.dropLast(keepRecentResults) {
            guard case .text(let text)? = messages[index].content,
                  text.count > shortenedToolResult else { continue }
            messages[index].content = .text(shorten(text))
            shortened += 1
        }
        return shortened
    }

    /// Head and tail, with the cut announced in the middle: the head carries what the call was
    /// for, the tail carries the verdict or the last lines of output.
    static func shorten(_ text: String) -> String {
        let headCount = shortenedToolResult * 2 / 3
        let tailCount = shortenedToolResult - headCount
        let cut = text.count - shortenedToolResult
        let head = text.prefix(headCount)
        let tail = text.suffix(tailCount)
        return "\(head)\n…[\(cut) characters cut from an earlier tool result: "
            + "the request outgrew the provider's size limit]…\n\(tail)"
    }

    // MARK: - Level 3: whole steps

    /// Drops the oldest complete tool exchanges, from the first one after the opening messages to
    /// the one before the last `keepRecentExchanges`. The opening stays: it holds the request that
    /// started the work, and losing it costs more than the bytes it occupies.
    private static func dropOldestExchanges(_ messages: inout [AIMessage]) -> Int {
        var groups: [Range<Int>] = []
        var index = 0
        while index < messages.count {
            guard messages[index].role == "assistant",
                  !(messages[index].tool_calls?.isEmpty ?? true) else {
                index += 1
                continue
            }
            var end = index + 1
            while end < messages.count, messages[end].role == "tool" { end += 1 }
            // The picture message a tool result brings along belongs to the same exchange; left
            // behind it would be a picture with no step to explain it.
            while end < messages.count, messages[end].role == "user", messages[end].multimodalParts != nil {
                end += 1
            }
            groups.append(index..<end)
            index = end
        }

        // The opening needs no explicit protection: everything before the first exchange is the
        // request that started the work, and it is never part of a group.
        let candidates = groups.dropLast(keepRecentExchanges)
        guard let first = candidates.first, let last = candidates.last else { return 0 }

        let removed = candidates.reduce(0) { $0 + $1.count }
        guard removed > 0 else { return 0 }

        var rebuilt = Array(messages[..<first.lowerBound])
        rebuilt.append(AIMessage(role: "user", content: omittedNote(steps: candidates.count)))
        rebuilt.append(contentsOf: messages[last.upperBound...])
        messages = rebuilt
        return removed
    }

    static func omittedNote(steps: Int) -> String {
        "[\(steps) earlier step(s) of this turn were dropped from the context: the conversation "
        + "outgrew the provider's size limit. Their results are gone; re-run a tool if you need "
        + "its output again.]"
    }
}
