// ComputerUseRunningApps.swift
// ChappieCore
//
// The running-apps list that computer_screen prints under the Dock directory. The model needs it to
// ask computer_window for one app by name, or to see that the app it wants is not running and has to
// be launched from the Dock first. Formatting is pure; the live read is a thin layer over NSWorkspace.

import Foundation
import AppKit

struct RunningApp: Equatable, Sendable {
    let name: String
    let bundleID: String
    let pid: pid_t
    /// Listable windows only (see ComputerWindows.isListable), so backdrop strips are not counted.
    /// Nil when the window list could not be read: "unknown" must not print as "0 windows".
    let windows: Int?
    let isFrontmost: Bool
    let isHidden: Bool
}

enum ComputerRunningApps {

    static func windowsText(_ count: Int?) -> String {
        guard let count else { return "windows unknown" }
        return count == 1 ? "1 window" : "\(count) windows"
    }

    /// `Xcode — com.apple.dt.Xcode — pid 812 — 3 windows — frontmost`
    static func line(_ app: RunningApp) -> String {
        var parts = [
            app.name,
            app.bundleID.isEmpty ? "-" : app.bundleID,
            "pid \(app.pid)",
            windowsText(app.windows)
        ]
        if app.isFrontmost { parts.append("frontmost") }
        if app.isHidden { parts.append("hidden") }
        return parts.joined(separator: " — ")
    }

    /// Frontmost first, then by name: the model reads the app it is working in before the rest.
    static func ordered(_ apps: [RunningApp]) -> [RunningApp] {
        apps.sorted { a, b in
            if a.isFrontmost != b.isFrontmost { return a.isFrontmost }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    static func format(_ apps: [RunningApp]) -> String {
        guard !apps.isEmpty else { return "Running apps: none." }
        let lines = ordered(apps).map { "  " + line($0) }
        return "Running apps (\(apps.count)):\n" + lines.joined(separator: "\n")
    }

    static func counts(of windows: [ComputerWindow]) -> [pid_t: Int] {
        windows.reduce(into: [:]) { $0[$1.pid, default: 0] += 1 }
    }

    /// The app the model named. An exact bundle id or name beats a substring, and the frontmost wins
    /// among equals: "Xcode" must resolve to Xcode, not to whichever helper sorts first.
    ///
    /// This exists because the frontmost app is Chappie itself while the model is working, so a menu
    /// bar read "from the frontmost app" would always describe Chappie. Measured: AX returns the menu
    /// bar of ANY running app, frontmost or not.
    static func pick(_ query: String, from apps: [RunningApp]) -> RunningApp? {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return nil }
        let exact = apps.filter {
            $0.bundleID.lowercased() == needle || $0.name.lowercased() == needle
        }
        if let hit = ordered(exact).first { return hit }
        let partial = apps.filter {
            $0.name.lowercased().contains(needle) || $0.bundleID.lowercased().contains(needle)
        }
        return ordered(partial).first
    }

    /// Apps with a Dock icon (regular activation policy). Background agents are not something the
    /// model can switch to, so listing them would only be noise.
    @MainActor
    static func current(windows: [ComputerWindow]?) -> [RunningApp] {
        let perApp = windows.map(counts(of:))
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .map { app in
                RunningApp(
                    name: app.localizedName ?? "pid \(app.processIdentifier)",
                    bundleID: app.bundleIdentifier ?? "",
                    pid: app.processIdentifier,
                    windows: perApp.map { $0[app.processIdentifier] ?? 0 },
                    isFrontmost: app.processIdentifier == front,
                    isHidden: app.isHidden
                )
            }
    }
}
