// ComputerUseScreenToolTests.swift
// ChappieCoreTests
//
// Pure tests for what computer_screen says. The live part — capture, the Dock walk, the menu bar
// walk — is exercised by calling the tool, not here: a test bundle has neither a window server nor
// TCC grants, and SCScreenshotManager requires an NSApplication to exist.

import Testing
import Foundation
import CoreGraphics
@testable import ChappieCore

private func node(
    _ handle: Int,
    role: String = "button",
    label: String = "Finder",
    state: String = "",
    actions: [String]? = nil,
    enabled: Bool = true,
    depth: Int = 0
) -> DirectoryNode {
    DirectoryNode(handle: handle, role: role, label: label, state: state,
                  actions: actions, enabled: enabled, depth: depth)
}

private func walk(dock: [DirectoryNode] = [], menu: [DirectoryNode] = [],
                  owner: String = "Xcode", notes: [String] = []) -> DesktopWalk {
    DesktopWalk(dock: SkeletonOutcome(nodes: dock), menu: SkeletonOutcome(nodes: menu),
                menuOwner: owner, notes: notes)
}

@Suite("computer_screen text")
struct ComputerUseScreenToolTests {

    @Test("the header names the monitor, its size and both permissions")
    func headerFields() {
        let text = ToolExecutionService.header(
            monitor: 0, monitorCount: 2, display: CGRect(x: 0, y: 0, width: 1710, height: 1117),
            pictureSize: "1440×941", accessibility: true, screenRecording: false
        )
        #expect(text.contains("Monitor 0 of 2 (indexes 0...1)"))
        #expect(text.contains("1710×1117 pt"))
        #expect(text.contains("picture 1440×941 px"))
        #expect(text.contains("Accessibility: granted"))
        #expect(text.contains("Screen Recording: NOT granted"))
    }

    @Test("a missing permission is stated as missing, not as granted")
    func headerDenied() {
        let text = ToolExecutionService.header(
            monitor: 1, monitorCount: 1, display: CGRect(x: 0, y: 0, width: 100, height: 100),
            pictureSize: "", accessibility: false, screenRecording: true
        )
        #expect(text.contains("Accessibility: NOT granted"))
        #expect(!text.contains("picture"))
    }

    @Test("an empty section carries the reason instead of a bare heading")
    func emptySection() {
        let text = ToolExecutionService.section("Dock", [], empty: "the Dock is hidden.")
        #expect(text == "Dock: the Dock is hidden.")
    }

    @Test("a section counts its lines and indents every one of them")
    func filledSection() {
        let text = ToolExecutionService.section(
            "Dock", [node(1, role: "list", label: "Dock"), node(2, label: "Finder", depth: 1)],
            empty: "none"
        )
        let lines = text.split(separator: "\n")
        #expect(lines.first == "Dock — 2 lines:")
        #expect(lines.count == 3)
        #expect(lines[1].hasPrefix("  e1"))   // two spaces of section, depth 0 adds none
        #expect(lines[2].hasPrefix("    e2")) // depth 1 adds one indent level
    }

    @Test("a single line is singular")
    func singularSection() {
        #expect(ToolExecutionService.section("Dock", [node(1)], empty: "").hasPrefix("Dock — 1 line:"))
    }

    @Test("the report opens with the verdict, then the header")
    func verdictFirst() {
        let text = ToolExecutionService.desktopReport(
            monitor: 0, monitorCount: 1, display: CGRect(x: 0, y: 0, width: 1000, height: 800),
            pictureSize: "", pictureNote: "", accessibility: true, screenRecording: true,
            apps: [], windowsReadable: true, walk: walk(), verdict: "State changed: value=0 → value=1"
        )
        #expect(text.hasPrefix("State changed: value=0 → value=1"))
        #expect(text.contains("Monitor 0 of 1"))
    }

    @Test("a look has no verdict block")
    func noVerdictWhenNil() {
        let text = ToolExecutionService.desktopReport(
            monitor: 0, monitorCount: 1, display: CGRect(x: 0, y: 0, width: 1000, height: 800),
            pictureSize: "", pictureNote: "", accessibility: true, screenRecording: true,
            apps: [], windowsReadable: true, walk: walk(), verdict: nil
        )
        #expect(text.hasPrefix("Monitor 0 of 1"))
    }

    @Test("an unreadable window list is declared, not left as zeros")
    func windowsUnreadable() {
        let text = ToolExecutionService.desktopReport(
            monitor: 0, monitorCount: 1, display: CGRect(x: 0, y: 0, width: 1000, height: 800),
            pictureSize: "", pictureNote: "", accessibility: true, screenRecording: false,
            apps: [], windowsReadable: false, walk: walk(), verdict: nil
        )
        #expect(text.contains("window counts unavailable"))
    }

    @Test("a hidden Dock explains why pressing it is not the remedy")
    func hiddenDockExplains() {
        let text = ToolExecutionService.desktopReport(
            monitor: 0, monitorCount: 1, display: CGRect(x: 0, y: 0, width: 1000, height: 800),
            pictureSize: "", pictureNote: "", accessibility: true, screenRecording: true,
            apps: [], windowsReadable: true, walk: walk(), verdict: nil
        )
        #expect(text.contains("Dock: no Dock items are on screen"))
        #expect(text.contains("only a real pointer move"))
    }

    @Test("walk notes reach the model")
    func notesIncluded() {
        let text = ToolExecutionService.desktopReport(
            monitor: 0, monitorCount: 1, display: CGRect(x: 0, y: 0, width: 1000, height: 800),
            pictureSize: "", pictureNote: "", accessibility: false, screenRecording: true,
            apps: [], windowsReadable: true,
            walk: walk(notes: ["Accessibility permission is not granted"]), verdict: nil
        )
        #expect(text.contains("Accessibility permission is not granted"))
    }

    @Test("the menu section is named after the app it belongs to")
    func menuOwnerNamed() {
        let text = ToolExecutionService.desktopReport(
            monitor: 0, monitorCount: 1, display: CGRect(x: 0, y: 0, width: 1000, height: 800),
            pictureSize: "", pictureNote: "", accessibility: true, screenRecording: true,
            apps: [], windowsReadable: true,
            walk: walk(menu: [node(9, role: "menubar", label: "Файл")], owner: "Chappie"), verdict: nil
        )
        #expect(text.contains("Menu bar of Chappie — 1 line:"))
        #expect(text.contains("\"Файл\""))
    }

    @Test("a picture note is printed when the capture has no content")
    func pictureNotePrinted() {
        let text = ToolExecutionService.desktopReport(
            monitor: 0, monitorCount: 1, display: CGRect(x: 0, y: 0, width: 1000, height: 800),
            pictureSize: "", pictureNote: "the capture came back empty",
            accessibility: true, screenRecording: true,
            apps: [], windowsReadable: true, walk: walk(), verdict: nil
        )
        #expect(text.contains("Picture: the capture came back empty"))
    }

    @Test("a menu bar that was not read says why, instead of naming the wrong app")
    func menuNotRead() {
        let text = ToolExecutionService.desktopReport(
            monitor: 0, monitorCount: 1, display: CGRect(x: 0, y: 0, width: 1000, height: 800),
            pictureSize: "", pictureNote: "", accessibility: true, screenRecording: true,
            apps: [], windowsReadable: true,
            menuEmpty: "no running app matches \"Photoshop\"",
            walk: walk(owner: ""), verdict: nil
        )
        #expect(text.contains("Menu bar of the frontmost app: no running app matches \"Photoshop\""))
    }

    @Test("an own menu bar that yields nothing is explained, not printed as an empty bar")
    func ownMenuBarNote() {
        let note = ToolExecutionService.emptyOwnMenuNote("ChappieAI")
        #expect(note.contains("ChappieAI"))
        #expect(note.contains("no items"))
        #expect(note.contains("app:"), "points at the way out")
        #expect(!note.contains("-25200"), "an internal error code is not advice")
    }

    @Test("the encoded picture's size is read back, without upscaling")
    func pixelSize() throws {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try #require(CGContext(
            data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(context.makeImage())
        let prepared = try #require(ImageDownscaler.prepare(image, longSide: 1440))
        #expect(ToolExecutionService.pixelSizeText(of: prepared.data) == "40×30")
    }
}

@Suite("AX walk and the own process")
struct AXOwnProcessTests {

    @Test("the own tree is walked with a short deadline, another app's with a long one")
    func deadlines() {
        #expect(ToolExecutionService.walkSeconds(isOwnProcess: true) <= 5,
                "the own walk blocks the main thread: seconds, not the three minutes another app gets")
        #expect(ToolExecutionService.walkSeconds(isOwnProcess: false) == 180)
    }
}
