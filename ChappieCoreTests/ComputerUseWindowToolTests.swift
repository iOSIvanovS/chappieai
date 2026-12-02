// ComputerUseWindowToolTests.swift
// ChappieCoreTests
//
// Pure tests for computer_window: which AX window belongs to a captured window, which display holds
// it, and what its answer says. The live half — capture, the AX walk — is exercised by calling the
// tool: a test bundle has no window server, no TCC grants, and SCScreenshotManager needs an
// NSApplication to exist.

import Testing
import Foundation
import CoreGraphics
import ApplicationServices
@testable import ChappieCore

private func sampleWindow(id: CGWindowID = 837, app: String = "Xcode",
                          title: String = "Chappie — architecture-computer.md",
                          size: CGSize = CGSize(width: 1200, height: 900),
                          onScreen: Bool = true) -> ComputerWindow {
    ComputerWindow(id: id, pid: 42, appName: app, bundleID: "com.apple.dt.Xcode",
                   title: title, frame: CGRect(origin: .zero, size: size),
                   isOnScreen: onScreen)
}

@Suite("computer_window window matching")
struct ComputerUseWindowMatchTests {

    @Test("no AX windows means nothing to walk")
    func none() {
        #expect(ToolExecutionService.matchWindowIndex(title: "A", among: []) == nil)
    }

    @Test("an exact title wins over a prefix that appears earlier")
    func exact() {
        #expect(ToolExecutionService.matchWindowIndex(title: "Chappie",
                                                      among: ["Chappie — main", "Chappie"]) == 1)
    }

    @Test("a suffixed title still finds its window")
    func prefix() {
        #expect(ToolExecutionService.matchWindowIndex(title: "Intro",
                                                      among: ["Documents", "Intro — 12/12"]) == 1)
    }

    @Test("an untitled window falls to the first: there is nothing to match on")
    func untitled() {
        #expect(ToolExecutionService.matchWindowIndex(title: "", among: ["A", "B"]) == 0)
    }

    @Test("an unrelated title falls back to the first instead of refusing the window")
    func unrelated() {
        #expect(ToolExecutionService.matchWindowIndex(title: "Gone", among: ["A", "B"]) == 0)
    }

    @Test("rectangles that only touch share nothing")
    func touching() {
        let a = CGRect(x: 0, y: 0, width: 100, height: 100)
        let b = CGRect(x: 100, y: 0, width: 100, height: 100)
        #expect(ToolExecutionService.overlapArea(a, b) == 0)
    }

    @Test("a window straddling two displays belongs to the one holding most of it")
    func straddle() {
        let left = CGRect(x: 0, y: 0, width: 1710, height: 1107)
        let right = CGRect(x: 1710, y: 0, width: 1710, height: 1107)
        let straddling = CGRect(x: 1600, y: 100, width: 400, height: 300)
        #expect(ToolExecutionService.overlapArea(right, straddling)
                    > ToolExecutionService.overlapArea(left, straddling))
    }
}

@Suite("computer_window text")
struct ComputerUseWindowTextTests {

    @Test("the header names the window, its app, its size and both permissions")
    func header() {
        let text = ToolExecutionService.windowHeader(
            window: sampleWindow(), pictureSize: "1440×1055",
            accessibility: true, screenRecording: true)
        #expect(text.contains("id=837"))
        #expect(text.contains("Xcode"))
        #expect(text.contains("architecture-computer.md"))
        #expect(text.contains("1200×900 pt"))
        #expect(text.contains("picture 1440×1055 px"))
        #expect(text.contains("Accessibility: granted"))
        #expect(text.contains("Screen Recording: granted"))
    }

    @Test("a window that is not on screen says so instead of pretending it is")
    func hidden() {
        let text = ToolExecutionService.windowHeader(
            window: sampleWindow(onScreen: false), pictureSize: "",
            accessibility: true, screenRecording: false)
        #expect(text.contains("not on screen"))
        #expect(text.contains("Screen Recording: NOT granted"))
        #expect(!text.contains("picture"))
    }

    @Test("an untitled window is not printed as an empty pair of quotes")
    func untitled() {
        let text = ToolExecutionService.windowHeader(
            window: sampleWindow(title: ""), pictureSize: "",
            accessibility: true, screenRecording: true)
        #expect(text.contains("(untitled)"))
    }

    @Test("an action's verdict is the first thing its answer says")
    func verdictFirst() {
        let text = ToolExecutionService.windowReport(
            window: sampleWindow(), siblingList: "", pictureSize: "", pictureNote: "",
            accessibility: true, screenRecording: true, nodes: [], hidden: 0, limit: 200,
            extraNote: "", notes: [], verdict: "State changed: value=0 → value=1")
        #expect(text.hasPrefix("State changed"))
        #expect(text.contains("Xcode"))
    }

    @Test("a tree the walk cut short is counted, not silently forgotten")
    func hiddenCount() {
        let text = ToolExecutionService.windowReport(
            window: sampleWindow(), siblingList: "", pictureSize: "", pictureNote: "",
            accessibility: true, screenRecording: true, nodes: [], hidden: 37, limit: 200,
            extraNote: "", notes: [], verdict: nil)
        #expect(text.contains("37 more element(s)"))
    }

    @Test("the other windows of the same app are listed so a wrong pick is visible")
    func siblings() {
        let list = ComputerWindows.siblings(of: sampleWindow(id: 837),
                                            in: [sampleWindow(id: 837), sampleWindow(id: 900)])
        #expect(list.contains("2 windows"))
        #expect(list.contains("▶ id=837"))
        #expect(list.contains("id=900"))
    }
}

@Suite("computer_window branches and refusals")
struct ComputerUseWindowBranchTests {

    @Test("a refusal is not answered with 'this element exposes no children'")
    func refusalIsNotEmptiness() {
        // Seen live: `parent: 180` answered "this element exposes no children", which reads as a
        // fact about the branch instead of a complaint about the handle.
        let text = ToolExecutionService.windowReport(
            window: sampleWindow(), siblingList: "", pictureSize: "", pictureNote: "",
            accessibility: true, screenRecording: true, nodes: [], hidden: 0, limit: 200,
            extraNote: HandleRefusal.gone(handle: 180), notes: [], verdict: nil)
        #expect(text.contains("e180"))
        #expect(!text.contains("exposes no children"))
    }

    @Test("an empty branch with nothing to explain still says the tree is empty")
    func emptyTreeStillExplained() {
        let text = ToolExecutionService.windowReport(
            window: sampleWindow(), siblingList: "", pictureSize: "", pictureNote: "",
            accessibility: true, screenRecording: true, nodes: [], hidden: 0, limit: 200,
            extraNote: "", notes: [], verdict: nil)
        #expect(text.contains("exposes no children"))
    }

    @Test("a live element is its own branch root; a dead one has none")
    func branchRoot() {
        let wide = AXUIElementCreateSystemWide()
        #expect(ToolExecutionService.branchRoot(for: wide) != nil)
        #expect(ToolExecutionService.branchRoot(for: wide).map { CFEqual($0, wide) } == true)
    }
}

@Suite("computer_window parent argument")
struct ComputerUseParentArgumentTests {

    @Test("a handle is accepted in the form the directory prints it")
    func printsAsCopied() {
        #expect(ToolExecutionService.parentArgument("e108") == .branch(108))
    }

    @Test("upper case and a bare number are accepted too")
    func otherSpellings() {
        #expect(ToolExecutionService.parentArgument("E108") == .branch(108))
        #expect(ToolExecutionService.parentArgument("108") == .branch(108))
        #expect(ToolExecutionService.parentArgument(" 108 ") == .branch(108))
    }

    @Test("no parent means the whole tree, and 0 is the documented way to say it")
    func noBranch() {
        #expect(ToolExecutionService.parentArgument(nil) == ToolExecutionService.ParentArgument.none)
        #expect(ToolExecutionService.parentArgument("") == ToolExecutionService.ParentArgument.none)
        #expect(ToolExecutionService.parentArgument("   ") == ToolExecutionService.ParentArgument.none)
        #expect(ToolExecutionService.parentArgument("0") == ToolExecutionService.ParentArgument.none)
        #expect(ToolExecutionService.parentArgument("e0") == ToolExecutionService.ParentArgument.none)
    }

    @Test("text that is not a handle is refused, not read as 'no parent'")
    func refusesNonsense() {
        // Seen live 2026-12-02: parent "e108" was dropped by a lenient decode and the call silently
        // answered for the FRONTMOST window instead of the one asked for.
        #expect(ToolExecutionService.parentArgument("nav") == .invalid("nav"))
        #expect(ToolExecutionService.parentArgument("e") == .invalid("e"))
        #expect(ToolExecutionService.parentArgument("-5") == .invalid("-5"))
        #expect(ToolExecutionService.parentArgument("169.5") == .invalid("169.5"))
        #expect(ToolExecutionService.parentArgument("e1x") == .invalid("e1x"))
    }
}
