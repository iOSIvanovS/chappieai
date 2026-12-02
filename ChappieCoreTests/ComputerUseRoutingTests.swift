// ComputerUseRoutingTests.swift
// ChappieCoreTests
//
// The four computer tools may answer with text plus a picture, the mouse-era nine are gone from the
// offered list, and the size gate still refuses an oversized text half.

import Testing
import Foundation
@testable import ChappieCore

@Suite("Computer tool result routing")
struct ComputerResultRoutingTests {

    static let theFour = ["computer_screen", "computer_window", "computer_screen_act", "computer_window_act"]

    @Test("All computer tools may answer with text plus a picture")
    func allowed() {
        for tool in Self.theFour {
            #expect(ToolExecutionService.textAndImageTools.contains(tool),
                    "\(tool) must be allowed to answer with text plus a picture")
        }
        // Adding the computer tools must not remove the document readers.
        for tool in ToolExecutionService.documentImageTools {
            #expect(ToolExecutionService.textAndImageTools.contains(tool))
        }
    }

    @Test("The mouse-era nine are no longer offered, and nothing routes their pictures")
    func theNineAreGone() {
        let legacy = ["computer_screenshot", "computer_move_to", "computer_move_by", "computer_click",
                      "computer_scroll", "computer_type", "computer_zoom", "computer_elements",
                      "computer_target_ax_action"]
        for tool in legacy {
            #expect(!ToolExecutionService.textAndImageTools.contains(tool))
            #expect(!ToolExecutionService.imageResultTools.contains(tool))
            #expect(ToolPolicy.capability(of: tool) == nil, "\(tool) is still classified, so it is still callable")
        }
    }

    @Test("The offered computer tools are exactly the four")
    func exactlyFour() {
        let listed = ToolPolicy.dangerOrder.filter { $0.hasPrefix("computer_") }
        #expect(Set(listed) == Set(Self.theFour))
        #expect(listed.count == Self.theFour.count)
        for tool in listed {
            #expect(ToolPolicy.capability(of: tool) == .computerUse)
        }
    }

    @Test("A computer result survives the size gate, and an oversized text half does not")
    func guardPasses() {
        let result = ToolImageResult(
            text: "Monitor 0 of 1 connected (indexes 0...0), image 1440x932.",
            images: [.init(label: "Screenshot", dataURI: "data:image/jpeg;base64,AAAA")]
        ).encoded()
        #expect(OutputGuard.apply(toolName: "computer_screen", output: result) == result)

        // The picture is exempt from the text limit, the text is not.
        let bloated = ToolImageResult(
            text: String(repeating: "A", count: OutputGuard.readLimit + 1),
            images: [.init(label: "Screenshot", dataURI: "data:image/jpeg;base64,AAAA")]
        ).encoded()
        #expect(OutputGuard.apply(toolName: "computer_screen", output: bloated).contains("NOT PASSED"))
    }
}
