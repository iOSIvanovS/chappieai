// ComputerUseActVerdict.swift
// ChappieCore
//
// WHY THIS FILE:
// Everything the two acting tools decide WITHOUT touching a live element: which action a word stands
// for, what value a text becomes, what the answer says about the outcome, and how two pictures are
// compared. It is separate from the code that fires the action because the wording is the only
// evidence the model has that an action did anything — a sentence that overclaims ("opened") or
// underclaims ("nothing happened") sends it down the wrong path — so it is pinned by tests instead of
// by a live run.
//
// There is no mouse in this vocabulary. The old verdict told the model to "retry with action: mouse";
// here a control that ignores AX is reported as such, and the model is pointed at another route to the
// same result (a menu item, another control), because the cursor is not a tool.

import Foundation
import CoreGraphics
import CryptoKit
import ApplicationServices

/// What the model's `action` word resolves to.
enum ActChoice: Equatable {
    /// An AX action by its full name (`AXPress`).
    case ax(String)
    /// Give the element keyboard focus.
    case focus
    /// Write the element's value.
    case set(String)
    /// Focus the element, then press the keys of this text in its process (the fallback for a field
    /// whose value AX will not write).
    case type(String)
    /// Nothing is sent; the text says why.
    case refused(String)
}

enum ActChooser {

    /// Not declared by most elements, but accepted by many: it is how a row below the fold is brought
    /// into view, which is the AX answer to scrolling. Sent without checking the declared list.
    static let scrollToVisible = "AXScrollToVisible"

    /// `declared` is nil when the action list could not be read; the default press is then tried
    /// optimistically, and the state check reports the truth.
    static func choose(word: String?, value: String?, declared: [String]?, label: String) -> ActChoice {
        var wanted = (word ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // A value with no action can only mean "write it".
        if wanted.isEmpty, value != nil { wanted = "set" }
        // The model reaches for "click" from habit; on an element it means the default press.
        if wanted == "click" { wanted = "press" }

        switch wanted {
        case "focus":
            return .focus
        case "set":
            guard let value else {
                return .refused("action set needs a value: pass value with the text to write into \(label).")
            }
            return .set(value)
        case "type":
            guard let value else {
                return .refused("action type needs a value: pass value with the text to type into \(label).")
            }
            return .type(value)
        case "reveal", "scrolltovisible":
            return .ax(scrollToVisible)
        case "":
            guard let declared else { return .ax(kAXPressAction) }
            if declared.isEmpty {
                return .refused("\(label) declares no AX actions. Try focus, or set with a value if it is "
                    + "a field; otherwise it is not something AX can press.")
            }
            return .ax(declared.first { $0 == kAXPressAction } ?? declared[0])
        default:
            if let declared {
                if let hit = AXActionName.match(wanted, in: declared) { return .ax(hit) }
                return .refused(notDeclared(wanted, label: label, declared: declared))
            }
            if wanted == "press" { return .ax(kAXPressAction) }
            return .refused("\(label) did not report which AX actions it declares, so only press is "
                + "tried blind. Read the directory again for the list.")
        }
    }

    static func notDeclared(_ word: String, label: String, declared: [String]) -> String {
        let names = AXActionName.listed(declared)
        let own = names.isEmpty ? "none" : names.joined(separator: ", ")
        return "\(label) does not declare the action \"\(word)\". It declares: \(own). "
            + "Every element also accepts focus, set (with value), type (with value) and reveal."
    }
}

enum ActValue {

    /// A slider's value is a number and a field's is text, and writing the wrong kind is refused by
    /// the app. The kind already there decides: a numeric value takes a number if the text is one.
    static func coerce(_ text: String, currentIsNumber: Bool) -> AnyObject {
        if currentIsNumber, let number = Double(text.trimmingCharacters(in: .whitespaces)) {
            return NSNumber(value: number)
        }
        return text as NSString
    }
}

enum ActVerdict {

    /// What was sent, before the outcome: "Sent press to e17 (button "Run")."
    static func did(_ choice: ActChoice, handle: Int, label: String) -> String {
        let name = HandleParser.text(handle)
        switch choice {
        case .ax(let action): return "Sent \(AXActionName.short(action)) to \(name) (\(label))."
        case .focus:          return "Gave keyboard focus to \(name) (\(label))."
        case .set(let text):
            return "Wrote \"\(AXText.oneLine(text, limit: 60))\" into \(name) (\(label))."
        case .type(let text):
            return "Focused \(name) (\(label)) and typed \"\(AXText.oneLine(text, limit: 60))\" with the keyboard."
        case .refused:        return ""
        }
    }

    /// The whole verdict. `before` and `after` are `AXRead.stateSummary` values taken around the
    /// action; an element whose state changed is the one case where the sentence can be certain.
    static func sentence(_ choice: ActChoice, handle: Int, label: String,
                         before: String, after: String, enabledKnown: Bool = true) -> String {
        let lead = did(choice, handle: handle, label: label)
        if before != after { return lead + " State changed: \(before) → \(after)." }
        switch choice {
        case .ax(let action) where !enabledKnown && action != ActChooser.scrollToVisible
            && AXActionName.short(action) != "menu":
            return lead + " State unchanged (\(after)). This app does not report whether the control is "
                + "enabled, so it may have been greyed out and ignored the press: the picture shows "
                + "which, AX cannot. Read the answer below before concluding anything."
        case .ax(let action) where AXActionName.short(action) == "menu":
            return lead + " State unchanged (\(after)). Opening a menu never changes the control's own "
                + "state, so this says nothing either way: the open menu, if any, is in the answer below."
        case .ax(let action) where action == ActChooser.scrollToVisible:
            return lead + " State unchanged (\(after)). A scroll changes what is on screen, not the "
                + "element: read the answer below to see whether it came into view."
        case .ax:
            return lead + " State unchanged (\(after)). An AX action can take effect outside this "
                + "element's own state, so read the answer below. If nothing moved, this control does "
                + "not react to AX: reach the same result another way (a menu item, a different control)."
        case .focus:
            return lead + " State unchanged (\(after)). Focus is not always part of an element's own "
                + "state; the picture shows a focus ring if it took."
        case .set:
            return lead + " The value reads the same afterwards (\(after)), so the field may have "
                + "refused it. Check the answer below before relying on it."
        case .type:
            return lead + " The value reads the same afterwards (\(after)). Some fields do not publish "
                + "their text through AX, so this does not prove the keys were lost: the picture below "
                + "shows what the field holds."
        case .refused(let why):
            return why
        }
    }

    /// The element is gone after the action, which for a close button or a dismissed sheet is the point.
    static func vanished(handle: Int) -> String {
        "\(HandleParser.text(handle)) no longer exists after the action — it was removed or replaced, "
            + "which is expected when the control closes something. Its number is retired."
    }

    static let unchangedPicture =
        "unchanged — identical to the picture taken just before the action, so it is not sent again. "
        + "If you expected a change, the action did not reach the screen."
}

/// A short stand-in for "this exact picture", to learn whether an action changed anything visible.
enum PictureFingerprint {

    /// SHA-256 over the pixel bytes and the geometry, or nil when the image has no readable bytes.
    /// Sensitive to a single pixel on purpose: a checkbox ticking is a few pixels.
    static func of(_ image: CGImage) -> String? {
        guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return nil }
        var hasher = SHA256()
        var geometry = [image.width, image.height, image.bytesPerRow]
        geometry.withUnsafeMutableBytes { hasher.update(bufferPointer: UnsafeRawBufferPointer($0)) }
        hasher.update(bufferPointer: UnsafeRawBufferPointer(start: bytes, count: CFDataGetLength(data)))
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
