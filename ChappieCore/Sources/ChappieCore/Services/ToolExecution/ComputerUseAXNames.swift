// ComputerUseAXNames.swift
// ChappieCore
//
// WHY THIS FILE:
// The small pure vocabulary the AX-only tools share: how text read from an application is reduced
// to one line, how AX action names are shortened and matched, which roles are controls, and what
// part of the display an element may occupy. No AX calls here, so every rule is pinned by tests.

import Foundation
import CoreGraphics
import ApplicationServices

/// Text read from an application, reduced to what fits one line of a directory.
enum AXText {

    /// CR, LF and tabs become spaces, runs of spaces collapse into one, and an over-long string is
    /// cut with an ellipsis so the result never exceeds `limit` characters. Xcode's toolbar buttons
    /// hand out labels and action names that carry a whole debug description with newlines in it
    /// ("name:move previous\ntarget:0x0\nselector:(null)"); printed raw those break the
    /// one-element-per-line table, shift every following row, and are charged as tokens again on
    /// every later request.
    static func oneLine(_ raw: String, limit: Int) -> String {
        let collapsed = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard collapsed.count > limit, limit > 1 else { return collapsed }
        return String(collapsed.prefix(limit - 1)) + "…"
    }
}

/// Roles a human would operate. Containers are excluded on purpose: they carry no label of their own.
enum AXControlRoles {

    static let targets: Set<String> = [
        kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole,
        kAXPopUpButtonRole, kAXMenuButtonRole, kAXMenuItemRole,
        kAXMenuBarItemRole, "AXLink", kAXTextFieldRole,
        kAXTextAreaRole, kAXComboBoxRole, "AXSearchField",
        kAXSliderRole, kAXIncrementorRole, kAXColorWellRole
    ]
}

enum AXVisibility {

    /// The part of the screen an element may occupy: the window cut to the display.
    static func visibleArea(window: CGRect?, display: CGRect) -> CGRect {
        guard let window else { return display }
        return narrow(display, to: window)
    }

    /// `clip` cut to `box`; an empty overlap yields `.zero`, which contains nothing.
    static func narrow(_ clip: CGRect, to box: CGRect) -> CGRect {
        let cut = clip.intersection(box)
        return cut.isNull || cut.isEmpty ? .zero : cut
    }

    /// Whether any part of `box` is on screen. An element off the clip cannot be acted on, so the
    /// skeleton must not print it at all.
    static func isVisible(_ box: CGRect, clip: CGRect, display: CGRect) -> Bool {
        let shown = narrow(narrow(display, to: box), to: clip)
        return shown.width > 0 && shown.height > 0
    }
}

enum AXActionName {

    private static let table: [String: String] = [
        "AXPress": "press", "AXShowMenu": "menu", "AXConfirm": "confirm",
        "AXIncrement": "inc", "AXDecrement": "dec", "AXPick": "pick", "AXCancel": "cancel",
        "AXRaise": "raise", "AXShowAlternateUI": "alt", "AXShowDefaultUI": "default"
    ]

    /// Longest short name a directory prints, ellipsis included.
    static let maxShortLength = 24

    /// The short name a directory prints. An unknown action still yields something readable.
    /// The result is one line and bounded, because Xcode declares actions whose names carry a
    /// debug description with newlines in it. Matching runs through the same function, so the name
    /// the model copies back always resolves to the action it was printed from.
    static func short(_ full: String) -> String {
        let cleaned = AXText.oneLine(full, limit: maxShortLength)
        if let known = table[cleaned] { return known }
        let trimmed = cleaned.hasPrefix("AX") ? String(cleaned.dropFirst(2)) : cleaned
        let lowered = trimmed.lowercased()
        return lowered.isEmpty ? "?" : lowered
    }

    /// Short names for display: cleaned, deduplicated in declaration order, cut with "+N" so a
    /// single noisy element cannot spend a whole paragraph on its action list.
    static func listed(_ actions: [String], limit: Int = 6) -> [String] {
        var seen = Set<String>()
        var unique: [String] = []
        for action in actions {
            let name = short(action)
            guard seen.insert(name).inserted else { continue }
            unique.append(name)
        }
        guard unique.count > limit else { return unique }
        return Array(unique.prefix(limit)) + ["+\(unique.count - limit)"]
    }

    /// The element's own action that the model's word stands for, or nil. Accepts "press",
    /// "AXPress" and "axpress" alike, so a case slip never turns into a refusal.
    static func match(_ input: String, in actions: [String]) -> String? {
        let wanted = input.trimmingCharacters(in: .whitespaces).lowercased()
        guard !wanted.isEmpty else { return nil }
        return actions.first { $0.lowercased() == wanted || short($0) == wanted }
    }
}
