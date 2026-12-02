// ComputerUseActTools.swift
// ChappieCore
//
// WHY THIS FILE:
// computer_screen_act and computer_window_act: the two tools that DO something. Each takes a handle
// from the view it belongs to, fires one action on that element through the shared ActRunner, waits
// for the screen to settle, and answers with the same view the looking tool gives — verdict on top.
// The pairing is the contract: whatever the model reads, it can act on, and whatever it did, it sees.
//
// A handle is checked against its scope BEFORE anything is sent. The two pairs answer for different
// things (the desktop; one window), and a number from the wrong pair would otherwise either fail
// obscurely or, worse, hit an element the model did not mean. The refusal names the tool that owns it.
//
// The picture of the view is fingerprinted before the action; when the answer's capture matches, it is
// not sent again and the text says so. That is the only signal for a press that landed on nothing.

import Foundation
import CoreGraphics
import AppKit

/// What the last look at the desktop was about, so an action on a menu bar handle can read the SAME
/// app's menus again. Without it the answer would describe the frontmost app — Chappie — and the menu
/// the press just opened would not be in it.
final class DesktopContext: @unchecked Sendable {
    static let shared = DesktopContext()
    private let lock = NSLock()
    private var monitor = 0
    private var app: String?

    func remember(monitor: Int, app: String?) {
        lock.lock(); defer { lock.unlock() }
        self.monitor = monitor
        self.app = app
    }

    func last() -> (monitor: Int, app: String?) {
        lock.lock(); defer { lock.unlock() }
        return (monitor, app)
    }
}

extension ToolExecutionService {

    // MARK: - computer_screen_act

    static func computerScreenAct(argsData: Data) async -> String {
        struct Args: Decodable {
            var handle: FlexHandle?
            var action: String?
            var value: FlexString?
            var monitor: FlexInt?
            var app: String?
        }
        guard let args = try? JSONDecoder().decode(Args.self, from: argsData),
              let handle = args.handle?.value else {
            return "❌ computer_screen_act: 'handle' is required — an e-number from computer_screen, "
                + "such as e17."
        }
        let entry: DirectoryEntry
        switch HandleRegistry.shared.resolve(handle, in: .desktop) {
        case .found(let found):
            entry = found
        case let other:
            return "❌ computer_screen_act: " + HandleRefusal.message(handle: handle, scope: .desktop,
                                                                       lookup: other)
        }

        let context = DesktopContext.shared.last()
        let monitor = args.monitor?.value ?? context.monitor
        let app = args.app ?? context.app
        let before = await desktopFingerprint(monitor: monitor)
        let outcome = await ActRunner.run(handle: handle, entry: entry, word: args.action,
                                          value: args.value?.value)
        return await screenLook(monitor: monitor, app: app, verdict: outcome.verdict,
                                unchangedFrom: outcome.sent ? before : nil)
    }

    /// Fingerprint of the display as it is right now, taken just before an action.
    private static func desktopFingerprint(monitor: Int) async -> String? {
        let ids: [CGDirectDisplayID] = await MainActor.run { NSScreen.screens.map { Self.displayID(of: $0) } }
        guard monitor >= 0, monitor < ids.count,
              let captured = try? await ComputerCapture.display(ids[monitor], includeCursor: true),
              !captured.isBlank else { return nil }
        return PictureFingerprint.of(captured.image)
    }

    // MARK: - computer_window_act

    static func computerWindowAct(argsData: Data) async -> String {
        struct Args: Decodable {
            var handle: FlexHandle?
            var action: String?
            var value: FlexString?
        }
        guard let args = try? JSONDecoder().decode(Args.self, from: argsData),
              let handle = args.handle?.value else {
            return "❌ computer_window_act: 'handle' is required — an e-number from computer_window, "
                + "such as e17."
        }
        guard let scope = HandleRegistry.shared.scope(of: handle) else {
            return "❌ computer_window_act: " + HandleRefusal.unissuedForWindowAct(handle: handle)
        }
        guard case .window(let windowID) = scope else {
            return "❌ computer_window_act: " + HandleRefusal.desktopHandleInWindowAct(handle: handle)
        }
        guard case .found(let entry) = HandleRegistry.shared.resolve(handle, in: scope) else {
            return "❌ computer_window_act: " + HandleRefusal.unissuedForWindowAct(handle: handle)
        }

        let before = await windowFingerprint(windowID)
        let outcome = await ActRunner.run(handle: handle, entry: entry, word: args.action,
                                          value: args.value?.value)
        return await windowLook(windowID: windowID, app: nil, parent: nil, filter: nil, limit: 200,
                                verdict: outcome.verdict,
                                unchangedFrom: outcome.sent ? before : nil)
    }

    private static func windowFingerprint(_ id: CGWindowID) async -> String? {
        guard let captured = try? await ComputerCapture.window(id), !captured.isBlank else { return nil }
        return PictureFingerprint.of(captured.image)
    }
}
