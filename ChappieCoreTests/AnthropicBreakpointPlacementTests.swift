import Testing
import Foundation
@testable import ChappieCore

// Cache breakpoint placement on the Anthropic route. The live-frame exception is gone (step 8):
// every picture now sits in the history, so the breakpoint simply goes on the last block.
@Suite("Anthropic cache breakpoint placement")
struct AnthropicBreakpointPlacementTests {

    private func client(caching: Bool = true) -> AnthropicClient {
        AnthropicClient(
            baseURL: "https://example.invalid",
            apiKey: "test-key",
            modelName: "claude-test",
            supportsCaching: caching
        )
    }

    private static func blocks(in message: AnthropicMessage) -> [AnthropicContentBlock] {
        switch message.content {
        case .blocks(let blocks): return blocks
        case .text(let text): return text.isEmpty ? [] : [AnthropicContentBlock(type: "text", text: text)]
        case .toolResult(let result): return [AnthropicContentBlock(type: result.type, text: nil, toolResult: result)]
        }
    }

    private var history: [AIMessage] {
        [
            AIMessage(role: "user", content: "read it"),
            AIMessage(role: "tool", content: "window text", tool_call_id: "toolu_a"),
            AIMessage(role: "user", multimodalParts: [
                .text("Picture returned by `computer_window`:"),
                .imageURL("data:image/png;base64,PIC")
            ])
        ]
    }

    @Test("The breakpoint lands on the last block, picture included")
    func breakpointOnLastBlock() {
        let cached = client()
        let messages = cached.applyingCacheBreakpoints(to: cached.buildAnthropicMessages(from: history))
        let allBlocks = messages.flatMap(Self.blocks)

        #expect(allBlocks.last?.cacheControl != nil)
        #expect(allBlocks.last?.source != nil)
        #expect(allBlocks.filter { $0.cacheControl != nil }.count == 1)
    }

    @Test("With caching off nothing changes for a strict provider")
    func cachingOffLeavesNoBreakpoints() {
        let plain = client(caching: false)
        let messages = plain.applyingCacheBreakpoints(to: plain.buildAnthropicMessages(from: history))
        for message in messages {
            for block in Self.blocks(in: message) {
                #expect(block.cacheControl == nil)
            }
        }
    }
}
