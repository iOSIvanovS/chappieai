// ComputerUseRunningAppsTests.swift
// ChappieCoreTests
//
// Pure tests for the running-apps list printed by computer_screen. The live NSWorkspace read is not
// exercised: a test bundle has no meaningful set of running apps to assert on.

import Testing
import Foundation
import CoreGraphics
@testable import ChappieCore

private func app(
    name: String = "Xcode",
    bundle: String = "com.apple.dt.Xcode",
    pid: pid_t = 812,
    windows: Int? = 3,
    front: Bool = false,
    hidden: Bool = false
) -> RunningApp {
    RunningApp(name: name, bundleID: bundle, pid: pid, windows: windows, isFrontmost: front, isHidden: hidden)
}

@Suite("Running apps listing")
struct ComputerUseRunningAppsTests {

    @Test("a line names app, bundle, pid, window count and front state")
    func fullLine() {
        let line = ComputerRunningApps.line(app(front: true))
        #expect(line == "Xcode — com.apple.dt.Xcode — pid 812 — 3 windows — frontmost")
    }

    @Test("one window is singular and an empty bundle id prints a dash")
    func singularAndDash() {
        let line = ComputerRunningApps.line(app(bundle: "", windows: 1))
        #expect(line == "Xcode — - — pid 812 — 1 window")
    }

    @Test("an unreadable window list is unknown, never zero")
    func unknownIsNotZero() {
        let line = ComputerRunningApps.line(app(windows: nil))
        #expect(line.contains("windows unknown"))
        #expect(!line.contains("0 windows"))
    }

    @Test("a hidden app is marked")
    func hiddenMarked() {
        #expect(ComputerRunningApps.line(app(hidden: true)).hasSuffix("— hidden"))
    }

    @Test("the frontmost app comes first, the rest by name")
    func ordering() {
        let sorted = ComputerRunningApps.ordered([
            app(name: "Safari", pid: 3),
            app(name: "Notes", pid: 2),
            app(name: "Xcode", pid: 1, front: true)
        ])
        #expect(sorted.map(\.name) == ["Xcode", "Notes", "Safari"])
    }

    @Test("an empty list says so")
    func emptyList() {
        #expect(ComputerRunningApps.format([]) == "Running apps: none.")
    }

    @Test("the list header carries the count")
    func headerCount() {
        let text = ComputerRunningApps.format([app(), app(name: "Notes", pid: 2)])
        #expect(text.hasPrefix("Running apps (2):"))
    }

    @Test("an exact app name beats a longer one that contains it")
    func pickExact() {
        let found = ComputerRunningApps.pick("Xcode", from: [
            app(name: "Xcode Help", bundle: "com.apple.help", pid: 2),
            app(name: "Xcode", pid: 1)
        ])
        #expect(found?.name == "Xcode")
    }

    @Test("a bundle id resolves to its app")
    func pickBundle() {
        #expect(ComputerRunningApps.pick("com.apple.dt.Xcode", from: [app()])?.pid == 812)
    }

    @Test("a partial name resolves when nothing is exact")
    func pickPartial() {
        let found = ComputerRunningApps.pick("chrom", from: [app(name: "Google Chrome", bundle: "com.google.Chrome", pid: 7)])
        #expect(found?.name == "Google Chrome")
    }

    @Test("an unknown name resolves to nothing rather than to the first app")
    func pickUnknown() {
        #expect(ComputerRunningApps.pick("Photoshop", from: [app()]) == nil)
        #expect(ComputerRunningApps.pick("   ", from: [app()]) == nil)
    }

    @Test("windows are counted per owning pid")
    func perPidCounts() {
        func window(_ id: CGWindowID, _ pid: pid_t) -> ComputerWindow {
            ComputerWindow(
                id: id, pid: pid, appName: "A", bundleID: "a", title: "t",
                frame: CGRect(x: 0, y: 0, width: 400, height: 300), isOnScreen: true
            )
        }
        let counts = ComputerRunningApps.counts(of: [window(1, 10), window(2, 10), window(3, 20)])
        #expect(counts[10] == 2)
        #expect(counts[20] == 1)
        #expect(counts[30] == nil)
    }
}
