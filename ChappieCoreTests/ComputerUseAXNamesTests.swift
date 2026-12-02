// ComputerUseAXNamesTests.swift
// ChappieCoreTests
//
// The shared AX vocabulary: what counts as visible, which roles are controls, how action names are
// shortened and matched, and how an expansion state is read. The directory prints these words and
// the action tools accept them back, so a change here must fail loudly.

import Testing
import Foundation
import CoreGraphics
import ApplicationServices
@testable import ChappieCore

@Suite("AX visibility")
struct AXVisibilityTests {

    private let display = CGRect(x: 0, y: 0, width: 1000, height: 800)

    @Test("Without a window the whole display is visible")
    func noWindow() {
        #expect(AXVisibility.visibleArea(window: nil, display: display) == display)
    }

    @Test("A window hanging over the edge contributes only what is on screen")
    func windowOverEdge() {
        let window = CGRect(x: -200, y: 100, width: 400, height: 300)
        let area = AXVisibility.visibleArea(window: window, display: display)
        #expect(area == CGRect(x: 0, y: 100, width: 200, height: 300))
    }

    @Test("A window entirely off screen leaves nothing visible")
    func windowAway() {
        let window = CGRect(x: 2000, y: 0, width: 400, height: 300)
        #expect(AXVisibility.visibleArea(window: window, display: display).isEmpty)
    }

    @Test("A scroll area narrows what its children may occupy")
    func scrolledAway() {
        let scroll = CGRect(x: 0, y: 0, width: 300, height: 400)
        let clip = AXVisibility.narrow(display, to: scroll)
        #expect(AXVisibility.isVisible(CGRect(x: 20, y: 20, width: 30, height: 20), clip: clip, display: display))
        #expect(!AXVisibility.isVisible(CGRect(x: 20, y: 600, width: 30, height: 20), clip: clip, display: display))
        // Inside the scroll area's column but outside the display is also refused.
        #expect(!AXVisibility.isVisible(CGRect(x: 1200, y: 20, width: 30, height: 20), clip: clip, display: display))
    }

    @Test("A box straddling the clip edge is still visible")
    func straddling() {
        let clip = CGRect(x: 0, y: 0, width: 300, height: 400)
        #expect(AXVisibility.isVisible(CGRect(x: 290, y: 10, width: 40, height: 20), clip: clip, display: display))
    }

    @Test("Controls a human operates are listed, containers are not")
    func roles() {
        for role in [kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole,
                     kAXMenuItemRole, kAXTextFieldRole, "AXLink", "AXSearchField"] {
            #expect(AXControlRoles.targets.contains(role))
        }
        for role in [kAXGroupRole, kAXWindowRole, kAXOutlineRole, kAXRowRole, kAXCellRole,
                     kAXScrollAreaRole, kAXSplitGroupRole] {
            #expect(!AXControlRoles.targets.contains(role))
        }
    }
}

@Suite("AX action names")
struct AXActionNameTests {

    @Test("Short names are what the directory prints")
    func short() {
        #expect(AXActionName.short("AXPress") == "press")
        #expect(AXActionName.short("AXShowMenu") == "menu")
        #expect(AXActionName.short("AXIncrement") == "inc")
        // An unknown action still reads as something.
        #expect(AXActionName.short("AXSomethingNew") == "somethingnew")
    }

    @Test("A multi-line action name stays on one line and is bounded")
    func noisyName() {
        let noisy = "Name:move previous\ntarget:0x0\nselector:(null)\r\nname:move next"
        let short = AXActionName.short(noisy)
        #expect(!short.contains("\n") && !short.contains("\r"))
        #expect(short.count <= AXActionName.maxShortLength)
        #expect(AXActionName.short("\n") == "?")
    }

    @Test("Listed actions are deduplicated and capped")
    func listedDedupe() {
        #expect(AXActionName.listed(["AXPress", "AXPress", "AXShowMenu"]) == ["press", "menu"])
        let many = (1...9).map { "AXCustom\($0)" }
        let listed = AXActionName.listed(many)
        #expect(listed.count == 7)
        #expect(listed.last == "+3")
    }

    @Test("oneLine collapses whitespace and truncates with an ellipsis")
    func oneLine() {
        #expect(AXText.oneLine("a \n\t b", limit: 10) == "a b")
        #expect(AXText.oneLine("abcdefghij", limit: 5) == "abcd…")
    }

    @Test("The model's word resolves to the element's own action, whatever its case")
    func match() {
        let declared = ["AXPress", "AXShowMenu"]
        #expect(AXActionName.match("press", in: declared) == "AXPress")
        #expect(AXActionName.match("AXPress", in: declared) == "AXPress")
        #expect(AXActionName.match("PRESS", in: declared) == "AXPress")
        #expect(AXActionName.match("menu", in: declared) == "AXShowMenu")
        #expect(AXActionName.match("inc", in: declared) == nil)
    }
}

@Suite("AX expansion state")
struct AXExpansionTests {

    @Test("A chevron's numeric value is what the directory reports")
    func numeric() {
        // Xcode's outline exposes AXValue as a CFNumber, not a string: read as text alone it gave
        // nil, so every folder printed as collapsed — including the open one listing its children.
        #expect(AXRead.expansionNote(expanded: nil, value: "1") == "expanded")
        #expect(AXRead.expansionNote(expanded: nil, value: "0") == "collapsed")
    }

    @Test("The flag is the fallback for apps whose chevron has no numeric value")
    func flag() {
        #expect(AXRead.expansionNote(expanded: true, value: nil) == "expanded")
        #expect(AXRead.expansionNote(expanded: false, value: nil) == "collapsed")
    }

    @Test("A readable value wins, so a stale flag cannot contradict what was measured")
    func valueWins() {
        #expect(AXRead.expansionNote(expanded: false, value: "1") == "expanded")
    }

    @Test("No readable state is silence, never a guessed 'collapsed'")
    func unknown() {
        #expect(AXRead.expansionNote(expanded: nil, value: nil) == nil)
        #expect(AXRead.expansionNote(expanded: nil, value: "Bogus") == nil)
    }
}
