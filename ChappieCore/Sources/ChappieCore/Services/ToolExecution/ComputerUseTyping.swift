// ComputerUseTyping.swift
// ChappieCore
//
// WHY THIS FILE:
// The fallback for text that AXValue will not take: keyboard events posted straight to the target's
// process. Measured on Xcode's navigator filter: the text arrives, the app is NOT brought to the front,
// and no cursor or coordinate is involved — so this stays inside the "no mouse" rule. The caller must
// have focused the element first; events go to whatever holds focus in that process.
//
// Text goes out as unicode strings (layout independent, any script); a newline is the Return key,
// because a unicode "\n" is not a key press and most fields ignore it.

import Foundation
import CoreGraphics

enum AXTyping {

    enum Piece: Equatable {
        case text(String)
        case returnKey
    }

    /// Longest run of UTF-16 units sent in one event; apps drop very long unicode payloads.
    static let maxUnitsPerEvent = 16
    private static let returnKeyCode: CGKeyCode = 36

    /// Splits at line breaks: text runs stay text, every break becomes a Return press.
    static func pieces(_ text: String) -> [Piece] {
        var result: [Piece] = []
        var run = ""
        for character in text {
            if character.isNewline {
                if !run.isEmpty { result.append(.text(run)); run = "" }
                result.append(.returnKey)
            } else {
                run.append(character)
            }
        }
        if !run.isEmpty { result.append(.text(run)) }
        return result
    }

    /// Cuts a run into events of at most `maxUnitsPerEvent` UTF-16 units without splitting a character
    /// (an emoji is two units and a half of it types nothing).
    static func chunks(_ text: String, maxUnits: Int = maxUnitsPerEvent) -> [String] {
        var result: [String] = []
        var current = ""
        var units = 0
        for character in text {
            let width = character.utf16.count
            if units + width > maxUnits, !current.isEmpty {
                result.append(current)
                current = ""
                units = 0
            }
            current.append(character)
            units += width
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// Sends the text to the process. False when an event could not be created.
    @discardableResult
    static func post(_ text: String, toPid pid: pid_t) -> Bool {
        var ok = true
        for piece in pieces(text) {
            switch piece {
            case .returnKey:
                ok = send(units: nil, key: returnKeyCode, pid: pid) && ok
            case .text(let run):
                for chunk in chunks(run) {
                    ok = send(units: Array(chunk.utf16), key: 0, pid: pid) && ok
                }
            }
        }
        return ok
    }

    private static func send(units: [UniChar]?, key: CGKeyCode, pid: pid_t) -> Bool {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else {
                return false
            }
            // A modifier the user happens to hold must not turn typing into a shortcut.
            event.flags = []
            if let units {
                units.withUnsafeBufferPointer {
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: $0.baseAddress)
                }
            }
            event.postToPid(pid)
        }
        return true
    }
}
