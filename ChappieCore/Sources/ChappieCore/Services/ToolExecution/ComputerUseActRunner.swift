// ComputerUseActRunner.swift
// ChappieCore
//
// WHY THIS FILE:
// The one path an action takes, shared by computer_screen_act and computer_window_act. The two tools
// differ in which scope a handle must belong to and in which view they answer with; everything in
// between — is the element still there, what does it declare, is it enabled, fire it, wait, did it
// change — is identical, and two copies of it would drift the first time one was fixed.
//
// THREADS. Every call here is a cross-process round trip, so it runs off the main actor, with one
// exception that is not optional: an element of THIS process is read and driven on the main actor,
// because the accessibility server raises an uncatchable NSWindow geometry exception for an own-process
// element touched from a background thread (see architecture-computer.md §2.10).
//
// The element is addressed, never aimed at: no coordinate, no cursor, no mouse. A control that ignores
// its AX action is reported as such.

import Foundation
import CoreGraphics
import ApplicationServices

/// An AXUIElement carried across a task boundary. The element is only used on the thread the runner
/// picks for it, so the wrapper is safe to hand over.
private struct LiveElement: @unchecked Sendable {
    let element: AXUIElement
}

/// What the runner reports back. `sent` is false when nothing reached the app, which tells the caller
/// whether the screen can have changed (and whether to wait for it).
struct ActOutcome: Sendable {
    let verdict: String
    let sent: Bool
}

enum ActRunner {

    /// How long the screen is given to settle after an action. The apps animate (a sheet slides, a
    /// menu fades in) and an answer taken at once shows the middle of it.
    static let settleSeconds: Double = 3

    /// Everything read about the element before acting, in one cross-process pass.
    private struct Before: Sendable {
        var alive = true
        var enabled = true
        var enabledKnown = true
        var declared: [String]?
        var state = ""
        var valueIsNumber = false
    }

    static func run(handle: Int, entry: DirectoryEntry, word: String?, value: String?,
                    settle: Double = settleSeconds) async -> ActOutcome {
        guard let element = entry.element else {
            return ActOutcome(verdict: "\(HandleParser.text(handle)) has no live element behind it. "
                + "Read the view again for current handles.", sent: false)
        }
        let live = LiveElement(element: element)
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        let own = pid == getpid()
        let label = entry.label.isEmpty ? entry.role : "\(entry.role) \"\(AXText.oneLine(entry.label, limit: 50))\""

        let before = await onRightThread(own: own) { () -> Before in
            var read = Before()
            read.alive = AXRead.isAlive(live.element)
            guard read.alive else { return read }
            let reported = AXRead.enabledState(live.element)
            read.enabled = reported.value
            read.enabledKnown = reported.known
            read.declared = AXRead.actionNames(live.element)
            read.state = AXRead.stateSummary(live.element)
            var raw: AnyObject?
            if AXUIElementCopyAttributeValue(live.element, kAXValueAttribute as CFString, &raw) == .success {
                read.valueIsNumber = raw is NSNumber
            }
            return read
        }
        guard before.alive else {
            HandleRegistry.shared.forgetEverywhere(handle)
            return ActOutcome(verdict: HandleRefusal.gone(handle: handle), sent: false)
        }

        let choice = ActChooser.choose(word: word, value: value,
                                       declared: before.declared ?? entry.actions, label: label)
        if case .refused = choice {
            return ActOutcome(verdict: ActVerdict.sentence(choice, handle: handle, label: label,
                                                           before: before.state, after: before.state),
                              sent: false)
        }
        // A disabled control declares its actions and ignores them, so nothing is sent. Focus is
        // exempt: a greyed-out field can still be the focus target of a form.
        if !before.enabled, choice != .focus {
            return ActOutcome(verdict: "\(HandleParser.text(handle)) (\(label)) is disabled — greyed "
                + "out. It declares actions and ignores them, so nothing was sent. Enable it first "
                + "(usually by setting another control), or pick another element.", sent: false)
        }

        let failure = await onRightThread(own: own) { () -> AXError in
            fire(choice, on: live.element, valueIsNumber: before.valueIsNumber)
        }
        if failure != .success, failure != .cannotComplete {
            return ActOutcome(verdict: refusal(failure, choice: choice, handle: handle, label: label),
                              sent: false)
        }
        // cannotComplete after a press usually means the app is showing something that waits for an
        // answer (a dialog opened by the very action) rather than that the action failed. The view
        // below says which, so the sentence only flags it and does not stop.
        try? await Task.sleep(for: .seconds(settle))

        let after = await onRightThread(own: own) { () -> (alive: Bool, state: String) in
            let alive = AXRead.isAlive(live.element)
            return (alive, alive ? AXRead.stateSummary(live.element) : "")
        }
        if !after.alive {
            HandleRegistry.shared.forgetEverywhere(handle)
            return ActOutcome(verdict: ActVerdict.did(choice, handle: handle, label: label) + " "
                              + ActVerdict.vanished(handle: handle), sent: true)
        }
        var text = ActVerdict.sentence(choice, handle: handle, label: label,
                                       before: before.state, after: after.state,
                                       enabledKnown: entry.enabledKnown)
        if failure == .cannotComplete {
            text += " The app did not answer within \(Int(AXRead.messagingTimeout)) s, which often means the "
                + "action opened a dialog that waits for you rather than that it failed: look at the view below."
        }
        return ActOutcome(verdict: text, sent: true)
    }

    // MARK: - Firing

    /// Sends the choice to the element and returns the system's answer.
    private static func fire(_ choice: ActChoice, on element: AXUIElement, valueIsNumber: Bool) -> AXError {
        switch choice {
        case .ax(let action):
            return AXUIElementPerformAction(element, action as CFString)
        case .focus:
            return AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        case .set(let text):
            var settable: DarwinBoolean = false
            let probe = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable)
            guard probe == .success, settable.boolValue else { return .attributeUnsupported }
            let value = ActValue.coerce(text, currentIsNumber: valueIsNumber)
            return AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value)
        case .type(let text):
            let focused = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            guard focused == .success else { return focused }
            var pid: pid_t = 0
            AXUIElementGetPid(element, &pid)
            return AXTyping.post(text, toPid: pid) ? .success : .failure
        case .refused:
            return .failure
        }
    }

    /// Words for an error that stopped the action. Each says what the app is doing, not just a code.
    static func refusal(_ error: AXError, choice: ActChoice, handle: Int, label: String) -> String {
        let name = "\(HandleParser.text(handle)) (\(label))"
        switch error {
        case .actionUnsupported:
            return "\(name) refused the action: it is not one this element performs (AX error "
                + "\(error.rawValue)), whatever its declared list says. Reach the result another way."
        case .attributeUnsupported:
            if case .set = choice {
                return "\(name) is not writable through AX (AX error \(error.rawValue)): it has no "
                    + "settable value. For a text field in an app that hides its text from AX, "
                    + "use action type: it focuses the element and presses the keys in that app "
                    + "(typed at the caret, nothing is selected or replaced, and the app is not "
                    + "brought to the front)."
            }
            return "\(name) does not support that (AX error \(error.rawValue))."
        case .invalidUIElement:
            return HandleRefusal.gone(handle: handle)
        case .notImplemented:
            return "\(name) belongs to an app that does not implement accessibility actions (AX error "
                + "\(error.rawValue)) — typical of apps that draw their own controls."
        case .apiDisabled:
            return "Accessibility is turned off for Chappie, so nothing was sent. Grant it in System "
                + "Settings → Privacy & Security → Accessibility."
        default:
            return "\(name) refused the action (AX error \(error.rawValue)). Nothing was sent as far as "
                + "the system reports."
        }
    }

    // MARK: - Threading

    private static func onRightThread<T: Sendable>(own: Bool,
                                                   _ work: @escaping @Sendable () -> T) async -> T {
        if own { return await MainActor.run { work() } }
        return await Task.detached(priority: .userInitiated) { work() }.value
    }
}
