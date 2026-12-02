// ComputerUseActTests.swift
// ChappieCoreTests
//
// Pure tests for the acting tools: which AX action a word means, what the verdict sentence claims,
// how a handle is written and refused, and when two pictures count as the same. Firing an action and
// the three-second wait need a live app and are exercised by calling the tools.

import Testing
import Foundation
import CoreGraphics
import ApplicationServices
@testable import ChappieCore

@Suite("Act: choosing the action")
struct ActChooserTests {

    private let declared = ["AXPress", "AXShowMenu"]

    @Test("no word takes the press when it is declared, not just the first entry")
    func defaultsToPress() {
        let choice = ActChooser.choose(word: nil, value: nil, declared: ["AXShowMenu", "AXPress"], label: "x")
        #expect(choice == .ax("AXPress"))
    }

    @Test("no word and no press takes the first declared action")
    func defaultsToFirst() {
        let choice = ActChooser.choose(word: nil, value: nil, declared: ["AXShowMenu"], label: "x")
        #expect(choice == .ax("AXShowMenu"))
    }

    @Test("an unreadable action list tries press blind")
    func unknownList() {
        #expect(ActChooser.choose(word: nil, value: nil, declared: nil, label: "x") == .ax("AXPress"))
        #expect(ActChooser.choose(word: "press", value: nil, declared: nil, label: "x") == .ax("AXPress"))
    }

    @Test("an unreadable list refuses any other word instead of guessing it")
    func unknownListOtherWord() {
        guard case .refused = ActChooser.choose(word: "menu", value: nil, declared: nil, label: "x") else {
            Issue.record("expected a refusal"); return
        }
    }

    @Test("an element that declares nothing is refused with a way forward")
    func declaresNothing() {
        guard case .refused(let why) = ActChooser.choose(word: nil, value: nil, declared: [], label: "text \"a\"") else {
            Issue.record("expected a refusal"); return
        }
        #expect(why.contains("declares no AX actions"))
        #expect(why.contains("focus"))
    }

    @Test("short, full and cased names all find the declared action")
    func spellings() {
        for word in ["menu", "AXShowMenu", "axshowmenu", " Menu "] {
            #expect(ActChooser.choose(word: word, value: nil, declared: declared, label: "x") == .ax("AXShowMenu"))
        }
    }

    @Test("click is the habit word for press and is not a mouse click")
    func clickIsPress() {
        #expect(ActChooser.choose(word: "click", value: nil, declared: declared, label: "x") == .ax("AXPress"))
    }

    @Test("an undeclared action is refused with the declared list")
    func notDeclared() {
        guard case .refused(let why) = ActChooser.choose(word: "inc", value: nil, declared: declared, label: "button \"Run\"") else {
            Issue.record("expected a refusal"); return
        }
        #expect(why.contains("does not declare"))
        #expect(why.contains("press"))
        #expect(why.contains("menu"))
    }

    @Test("focus, reveal and set need no declaration")
    func universal() {
        #expect(ActChooser.choose(word: "focus", value: nil, declared: [], label: "x") == .focus)
        #expect(ActChooser.choose(word: "reveal", value: nil, declared: [], label: "x") == .ax(ActChooser.scrollToVisible))
        #expect(ActChooser.choose(word: "set", value: "hi", declared: [], label: "x") == .set("hi"))
    }

    @Test("a value with no action word means set")
    func valueImpliesSet() {
        #expect(ActChooser.choose(word: nil, value: "42", declared: [], label: "x") == .set("42"))
    }

    @Test("set without a value is refused")
    func setNeedsValue() {
        guard case .refused(let why) = ActChooser.choose(word: "set", value: nil, declared: [], label: "x") else {
            Issue.record("expected a refusal"); return
        }
        #expect(why.contains("value"))
    }
}

@Suite("Act: values and verdicts")
struct ActVerdictTests {

    @Test("a numeric field takes a number, a text field keeps the text")
    func coerce() {
        #expect(ActValue.coerce("0.5", currentIsNumber: true) as? NSNumber == NSNumber(value: 0.5))
        #expect(ActValue.coerce("0.5", currentIsNumber: false) as? String == "0.5")
        #expect(ActValue.coerce("abc", currentIsNumber: true) as? String == "abc")
    }

    @Test("a changed state is reported as a change, with both sides")
    func changed() {
        let text = ActVerdict.sentence(.ax("AXPress"), handle: 17, label: "twist \"Models\"",
                                       before: "value=0", after: "value=1")
        #expect(text.contains("Sent press to e17"))
        #expect(text.contains("value=0 → value=1"))
    }

    @Test("an unchanged menu is not called a failure")
    func menuUnchanged() {
        let text = ActVerdict.sentence(.ax("AXShowMenu"), handle: 4, label: "x", before: "a", after: "a")
        #expect(text.contains("says nothing either way"))
        #expect(!text.contains("does not react"))
    }

    @Test("an unchanged press points at another route and never at the mouse")
    func pressUnchanged() {
        let text = ActVerdict.sentence(.ax("AXPress"), handle: 4, label: "x", before: "a", after: "a")
        #expect(text.contains("does not react to AX"))
        #expect(!text.lowercased().contains("action: mouse"))
    }

    @Test("a scroll-into-view says the element did not change, the screen did")
    func reveal() {
        let text = ActVerdict.sentence(.ax(ActChooser.scrollToVisible), handle: 9, label: "row",
                                       before: "a", after: "a")
        #expect(text.contains("came into view"))
    }

    @Test("a write that reads back the same is flagged as possibly refused")
    func setUnchanged() {
        let text = ActVerdict.sentence(.set("hello"), handle: 3, label: "field \"Name\"",
                                       before: "value=hello", after: "value=hello")
        #expect(text.contains("Wrote \"hello\" into e3"))
        #expect(text.contains("may have refused"))
    }

    @Test("a long written text is shortened in the sentence")
    func longValue() {
        let text = ActVerdict.did(.set(String(repeating: "x", count: 200)), handle: 1, label: "field")
        #expect(text.count < 200)
    }

    @Test("a refusal is the verdict by itself")
    func refusedVerbatim() {
        let text = ActVerdict.sentence(.refused("nothing doing"), handle: 1, label: "x", before: "a", after: "a")
        #expect(text == "nothing doing")
    }

    @Test("a vanished element names its handle and says it is expected")
    func vanished() {
        let text = ActVerdict.vanished(handle: 12)
        #expect(text.contains("e12"))
        #expect(text.contains("expected"))
    }
}

@Suite("Act: enabled state the app does not report")
struct EnabledUnknownTests {

    private func node(known: Bool, enabled: Bool = true, actions: [String]? = ["AXPress"]) -> DirectoryNode {
        DirectoryNode(handle: 1, role: "button", label: "step over", state: "", actions: actions,
                      enabled: enabled, enabledKnown: known, depth: 0)
    }

    @Test("a control that never reported AXEnabled is marked, not presented as enabled")
    func marked() {
        #expect(ComputerUseDirectory.actionHint(node(known: false)) == "[press] enabled?")
    }

    @Test("a control that reported it prints the plain hint")
    func plain() {
        #expect(ComputerUseDirectory.actionHint(node(known: true)) == "[press]")
    }

    @Test("a reported false still wins over everything")
    func reportedFalse() {
        #expect(ComputerUseDirectory.actionHint(node(known: true, enabled: false)) == "disabled")
    }

    @Test("an element with no actions stays no-actions, unmarked")
    func noActions() {
        #expect(ComputerUseDirectory.actionHint(node(known: false, actions: [])) == "no-actions")
    }

    @Test("the guidance explains the marker")
    func guidanceExplains() {
        #expect(ComputerUseDirectory.guidance.contains("enabled?"))
    }

    @Test("an unchanged press on an unreported control says it may have been greyed out")
    func verdictAdmitsDoubt() {
        let text = ActVerdict.sentence(.ax("AXPress"), handle: 3, label: "button \"step over\"",
                                       before: "no readable state", after: "no readable state",
                                       enabledKnown: false)
        #expect(text.contains("does not report whether the control is enabled"))
        #expect(!text.contains("mouse"))
    }

    @Test("the same press on a control that reports its state keeps the general wording")
    func verdictKnown() {
        let text = ActVerdict.sentence(.ax("AXPress"), handle: 3, label: "button",
                                       before: "enabled=true", after: "enabled=true", enabledKnown: true)
        #expect(!text.contains("does not report whether"))
    }

    @Test("a menu opening is never blamed on the missing flag")
    func menuNotBlamed() {
        let text = ActVerdict.sentence(.ax("AXShowMenu"), handle: 3, label: "button",
                                       before: "x", after: "x", enabledKnown: false)
        #expect(text.contains("Opening a menu"))
    }

    @Test("only controls are flagged for a missing AXEnabled")
    func roles() {
        #expect(SkeletonRole.reportsEnabled("AXButton"))
        #expect(!SkeletonRole.reportsEnabled("AXRow"))
        #expect(!SkeletonRole.reportsEnabled("AXDockItem"))
    }
}

@Suite("Act: handles")
struct ActHandleTests {

    private struct Box: Decodable { var handle: FlexHandle }
    private struct Text: Decodable { var value: FlexString }

    private func handle(_ json: String) -> Int? {
        (try? JSONDecoder().decode(Box.self, from: Data(json.utf8)))?.handle.value
    }

    @Test("a handle is read as a number, a numeric string, or the e-form copied from the directory")
    func forms() {
        #expect(handle(#"{"handle": 17}"#) == 17)
        #expect(handle(#"{"handle": "17"}"#) == 17)
        #expect(handle(#"{"handle": "e17"}"#) == 17)
        #expect(handle(#"{"handle": "E17"}"#) == 17)
    }

    @Test("zero, negative and nonsense are not handles")
    func bad() {
        #expect(handle(#"{"handle": 0}"#) == nil)
        #expect(handle(#"{"handle": -3}"#) == nil)
        #expect(handle(#"{"handle": "run"}"#) == nil)
    }

    @Test("a value may arrive as text, number or bool")
    func flexString() throws {
        func read(_ json: String) throws -> String {
            try JSONDecoder().decode(Text.self, from: Data(json.utf8)).value.value
        }
        #expect(try read(#"{"value": "hi"}"#) == "hi")
        #expect(try read(#"{"value": 5}"#) == "5")
        #expect(try read(#"{"value": true}"#) == "true")
    }

    @Test("the registry names the scope that issued a number, whichever it is")
    func scopeOf() {
        let registry = HandleRegistry.shared
        registry.reset()
        let entry = DirectoryEntry(handle: 5, role: "button", label: "Run", state: "", actions: ["AXPress"],
                                   enabled: true, depth: 0, element: nil)
        registry.publish(.window(77), entries: [entry])
        #expect(registry.scope(of: 5) == .window(77))
        #expect(registry.scope(of: 6) == nil)
        registry.reset()
    }

    @Test("forgetting a handle removes it from the scope that held it and leaves the others")
    func forgetEverywhere() {
        let registry = HandleRegistry.shared
        registry.reset()
        func entry(_ n: Int) -> DirectoryEntry {
            DirectoryEntry(handle: n, role: "button", label: "b", state: "", actions: nil,
                           enabled: true, depth: 0, element: nil)
        }
        registry.publish(.desktop, entries: [entry(1), entry(2)])
        registry.forgetEverywhere(1)
        #expect(registry.scope(of: 1) == nil)
        #expect(registry.scope(of: 2) == .desktop)
        registry.reset()
    }

    @Test("a desktop handle in the window tool is sent to the screen tool by name")
    func desktopInWindow() {
        #expect(HandleRefusal.desktopHandleInWindowAct(handle: 3).contains("computer_screen_act"))
        #expect(HandleRefusal.unissuedForWindowAct(handle: 3).contains("computer_window"))
    }
}

@Suite("Act: picture fingerprint")
struct PictureFingerprintTests {

    private func image(fill: UInt8, pixel: (Int, Int)? = nil) -> CGImage {
        let side = 16
        var bytes = [UInt8](repeating: fill, count: side * side * 4)
        if let (x, y) = pixel { bytes[(y * side + x) * 4] = fill &+ 1 }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = bytes.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: side, height: side, bitsPerComponent: 8,
                      bytesPerRow: side * 4, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        }
        return context.makeImage()!
    }

    @Test("the same pixels give the same fingerprint")
    func same() {
        #expect(PictureFingerprint.of(image(fill: 40)) == PictureFingerprint.of(image(fill: 40)))
    }

    @Test("a single changed pixel changes it — a ticking checkbox is a few pixels")
    func onePixel() {
        #expect(PictureFingerprint.of(image(fill: 40)) != PictureFingerprint.of(image(fill: 40, pixel: (3, 5))))
    }

    @Test("different content differs")
    func different() {
        #expect(PictureFingerprint.of(image(fill: 40)) != PictureFingerprint.of(image(fill: 200)))
    }
}

@Suite("Act: routing")
struct ActRoutingTests {

    @Test("both acting tools carry text plus a picture and are classified for the policy")
    func registered() {
        for name in ["computer_screen_act", "computer_window_act"] {
            #expect(ToolExecutionService.textAndImageTools.contains(name))
            #expect(!ToolExecutionService.screenFrameTools.contains(name))
            #expect(ToolPolicy.dangerOrder.contains(name))
        }
    }

    @Test("an acting call gets the same ceiling as a look")
    func deadline() {
        #expect(ToolDeadlines.seconds(tool: "computer_window_act", arguments: "{}")
                == ToolDeadlines.seconds(tool: "computer_window", arguments: "{}"))
    }
}
