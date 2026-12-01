// ComputerUseWindows.swift
// ChappieCore
//
// The list of windows the model may look at, and the rule that turns "which window?" into one
// window. A window — not an app — is the unit of work: one Xcode process owns three project
// windows and one Device Hub owns several simulators, so "the app" does not name a picture.
//
// Identity is `SCWindow.windowID`: it is what ScreenCaptureKit needs to draw that window and it is
// stable for the window's lifetime. The accessibility side has no window number, so an AX window is
// matched to an SCWindow by (pid, title) and capture does not depend on the match succeeding.

import Foundation
import AppKit
import ScreenCaptureKit

/// One window, as far as the tools are concerned. `frame` is in global points, top-left origin.
struct ComputerWindow: Identifiable, Equatable, Sendable {
    let id: CGWindowID
    let pid: pid_t
    let appName: String
    let bundleID: String
    let title: String
    let frame: CGRect
    let isOnScreen: Bool

    /// Size in whole points, for printing.
    var sizeText: String { "\(Int(frame.width.rounded()))×\(Int(frame.height.rounded()))" }
}

enum ComputerWindows {

    // MARK: - Tuning

    /// Smallest window worth offering. Measured: macOS reports several full-width strips of ~34 pt
    /// height with no title (menu-bar backdrops) for Calculator, Xcode and others. They are windows
    /// by the letter of the API, pure noise in a directory, and capture of them returns a fully
    /// transparent picture.
    static let minimumWidth: CGFloat = 80
    static let minimumHeight: CGFloat = 60

    // MARK: - Purity: what gets listed, and in what order

    /// A window is offered when it is an ordinary app layer window, has an owner, is big enough to
    /// hold content, and is not an untitled backdrop strip.
    static func isListable(_ window: ComputerWindow) -> Bool {
        guard window.frame.width >= minimumWidth, window.frame.height >= minimumHeight else { return false }
        if window.title.isEmpty && window.frame.height < 100 { return false }
        return true
    }

    /// Groups by app, front-most apps first, on-screen windows before hidden ones, larger before
    /// smaller. Reading order matters: the model finds a window by app name, and within an app the
    /// one it can actually see should be the first it reads.
    static func ordered(_ windows: [ComputerWindow]) -> [ComputerWindow] {
        windows.sorted { a, b in
            if a.appName != b.appName { return a.appName.localizedStandardCompare(b.appName) == .orderedAscending }
            if a.isOnScreen != b.isOnScreen { return a.isOnScreen }
            let areaA = a.frame.width * a.frame.height, areaB = b.frame.width * b.frame.height
            if areaA != areaB { return areaA > areaB }
            return a.id < b.id
        }
    }

    // MARK: - Live enumeration

    /// Every window on the machine, listable ones only, in reading order.
    ///
    /// `onScreenWindowsOnly: false` on purpose: a covered and a minimised window both stay capturable
    /// (measured), so hiding them would remove windows the model can still look at.
    static func listed() async throws -> [ComputerWindow] {
        let content = try await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: false
        )
        let mapped = content.windows.compactMap { window -> ComputerWindow? in
            guard let app = window.owningApplication, window.windowLayer == 0 else { return nil }
            return ComputerWindow(
                id: window.windowID,
                pid: app.processID,
                appName: app.applicationName,
                bundleID: app.bundleIdentifier,
                title: window.title ?? "",
                frame: window.frame,
                isOnScreen: window.isOnScreen
            )
        }
        return ordered(mapped.filter(isListable))
    }

    // MARK: - Choosing one

    enum ResolutionError: LocalizedError, Equatable {
        case noWindows
        case windowGone(CGWindowID)
        case noSuchApp(String)

        var errorDescription: String? {
            switch self {
            case .noWindows:
                return "There are no listable windows on this machine right now."
            case .windowGone(let id):
                return "Window \(id) is not open any more. Ask computer_window for the current list."
            case .noSuchApp(let name):
                return "No running app matches \"\(name)\". computer_screen lists what is running."
            }
        }
    }

    /// Resolution order: an explicit window id, then an app, then the frontmost app.
    ///
    /// `frontmost` is the frontmost application's pid, passed in so this stays a pure function. When
    /// an app owns several windows the *front* one is chosen: `SCShareableContent` returns windows
    /// front to back, which `ordered` preserves only within an app's on-screen group, so the choice
    /// falls back to the largest on-screen window when the order cannot decide.
    static func pick(
        windowID: CGWindowID?,
        app: String?,
        from windows: [ComputerWindow],
        frontmost: pid_t?
    ) throws -> ComputerWindow {
        guard !windows.isEmpty else { throw ResolutionError.noWindows }

        if let windowID {
            guard let exact = windows.first(where: { $0.id == windowID }) else {
                throw ResolutionError.windowGone(windowID)
            }
            return exact
        }

        if let app {
            let query = app.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { throw ResolutionError.noSuchApp(app) }
            let matches = windows.filter { Self.matches($0, query: query) }
            guard !matches.isEmpty else { throw ResolutionError.noSuchApp(query) }
            // Exact bundle or name match wins over a substring match.
            let exact = matches.filter {
                $0.bundleID.caseInsensitiveCompare(query) == .orderedSame
                    || $0.appName.caseInsensitiveCompare(query) == .orderedSame
            }
            return (exact.isEmpty ? matches : exact)
                .sorted { $0.isOnScreen && !$1.isOnScreen }[0]
        }

        if let frontmost, let front = windows.first(where: { $0.pid == frontmost && $0.isOnScreen }) {
            return front
        }
        // Nothing is frontmost (launching, switching): the first listed window is as good as any and
        // the answer names it, so the model can correct course.
        return windows.first { $0.isOnScreen } ?? windows[0]
    }

    private static func matches(_ window: ComputerWindow, query: String) -> Bool {
        window.bundleID.caseInsensitiveCompare(query) == .orderedSame
            || window.appName.caseInsensitiveCompare(query) == .orderedSame
            || window.appName.localizedCaseInsensitiveContains(query)
            || window.bundleID.localizedCaseInsensitiveContains(query)
    }

    // MARK: - Printing

    /// `id=837 Xcode "Chappie — architecture-computer.md" 1200×982 on screen`
    static func line(_ window: ComputerWindow) -> String {
        let title = window.title.isEmpty ? "(untitled)" : "\"\(AXText.oneLine(window.title, limit: 60))\""
        var line = "id=\(window.id)  \(window.appName)  \(title)  \(window.sizeText)"
        if !window.isOnScreen { line += "  hidden" }
        return line
    }

    /// Every window of one app, so the model can see what else that app has open.
    static func siblings(of window: ComputerWindow, in windows: [ComputerWindow]) -> String {
        let sameApp = windows.filter { $0.bundleID == window.bundleID }
        guard sameApp.count > 1 else { return "" }
        let lines = sameApp.map { candidate in
            (candidate.id == window.id ? "▶ " : "  ") + line(candidate)
        }
        return "\(window.appName) has \(sameApp.count) windows — this one is marked ▶:\n"
            + lines.joined(separator: "\n")
    }
}
