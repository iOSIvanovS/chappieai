// ComputerUseHandles.swift
// ChappieCore
//
// WHY THIS FILE:
// A handle ("e17") is the address of one element in the directory the model last read. It replaces
// "role:name", which had to match a label exactly and needed three workarounds for it (truncation,
// a stripped ellipsis, "#n"). A handle is allocated by the directory and resolved by the act tool,
// and the registry is the only thing that knows which live AXUIElement a number stands for.
//
// A handle belongs to a SCOPE: one window (by its window id) or the whole desktop. Asking for a
// handle from another scope is refused by name, so a number read in one window can never fire in a
// different window of the same app — the failure that four open Xcode projects would otherwise make
// routine.
//
// A handle is tied to the ELEMENT, not to one reading of the tree. Two reads of the same place return
// AXUIElements that CFEqual and CFHash alike (measured 2026-12-01 on Xcode, Chrome, Finder and a
// SwiftUI window), so the registry keys elements by that identity: reading a window again, with a
// filter or with a `parent`, hands out the same numbers, and e173 stays e173. Entries are merged, not
// replaced; one whose element has died is dropped when somebody tries it, and the refusal says the
// element is gone rather than that it is empty.
//
// The allocation and scoping rules are pure and tested without a live app. The AXUIElement is only
// stored, never touched here.

import Foundation
import CoreGraphics
import ApplicationServices

/// Where a directory was read. A handle is only valid inside the scope that issued it.
enum HandleScope: Hashable, Sendable {
    case desktop
    case window(CGWindowID)

    var label: String {
        switch self {
        case .desktop: return "the desktop"
        case .window(let id): return "window \(id)"
        }
    }

    /// The tool that reads this scope, for the refusal that sends the model to the right one.
    var owningTool: String {
        switch self {
        case .desktop: return "computer_screen"
        case .window: return "computer_window"
        }
    }

    var actingTool: String {
        switch self {
        case .desktop: return "computer_screen_act"
        case .window: return "computer_window_act"
        }
    }
}

/// One entry of the directory: what the model reads, plus the live element behind it.
struct DirectoryEntry: @unchecked Sendable {
    let handle: Int
    let role: String
    let label: String
    /// "expanded" / "collapsed" for a chevron, "selected", "disabled" … empty when there is nothing to say.
    let state: String
    /// Short action names the element declares (`press`, `menu`). Nil when the walk could not ask.
    let actions: [String]?
    let enabled: Bool
    /// False when the app never reported AXEnabled: `enabled` is then a default, not a reading.
    var enabledKnown: Bool = true
    /// Ancestor depth below the scope root, for indentation.
    let depth: Int
    let element: AXUIElement?
}

/// The outcome of asking the registry for a handle.
enum HandleLookup {
    case found(DirectoryEntry)
    /// The handle was issued by another scope. `owner` says which one, so the refusal can name it.
    case otherScope(owner: HandleScope)
    /// No directory has been read for this scope yet.
    case noDirectory
    /// A directory exists but never issued this number.
    case unknown(highest: Int)
}

/// An AXUIElement as a dictionary key. CFEqual/CFHash are the system's own notion of "same element",
/// which survives re-reading the tree; AXIdentifier does not (it is missing on most nodes and
/// repeats on the rest).
struct ElementKey: Hashable, @unchecked Sendable {
    let element: AXUIElement

    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
    static func == (lhs: ElementKey, rhs: ElementKey) -> Bool { CFEqual(lhs.element, rhs.element) }
}

/// Handles of every scope the model has read. A class behind a lock: the walk runs off the main
/// actor and the act tool resolves on it.
final class HandleRegistry: @unchecked Sendable {

    static let shared = HandleRegistry()

    /// Most entries one scope keeps. Proxies are cheap, but a long session over a big outline should
    /// not grow without bound; the oldest numbers not seen in the latest read go first.
    static let capacityPerScope = 4000

    private let lock = NSLock()
    private var entries: [HandleScope: [Int: DirectoryEntry]] = [:]
    private var indexes: [HandleScope: [ElementKey: Int]] = [:]
    private var order: [HandleScope] = []
    /// Numbers are monotonic for the life of the process, so a number that was dropped can never be
    /// reissued to a different element: a stale handle finds nothing instead of the wrong thing.
    private var lastHandle = 0

    /// A fresh number, not tied to any element. Kept for tests of the counter itself.
    func nextHandle() -> Int {
        lock.lock(); defer { lock.unlock() }
        lastHandle += 1
        return lastHandle
    }

    /// The handle of `element` in `scope`: the one it already has, or a new number. Called once per
    /// printed line, off the main actor.
    func handle(for element: AXUIElement, in scope: HandleScope) -> Int {
        lock.lock(); defer { lock.unlock() }
        let key = ElementKey(element: element)
        if let known = indexes[scope]?[key] { return known }
        lastHandle += 1
        indexes[scope, default: [:]][key] = lastHandle
        return lastHandle
    }

    /// Merges a read into the scope. Entries from earlier reads stay, so a handle the model learned
    /// is still good after a narrower read (a filter, one branch); the entries of this read refresh
    /// the label and state. Other scopes are untouched.
    func publish(_ scope: HandleScope, entries newEntries: [DirectoryEntry]) {
        lock.lock(); defer { lock.unlock() }
        var table = entries[scope] ?? [:]
        for entry in newEntries { table[entry.handle] = entry }
        if table.count > Self.capacityPerScope {
            let fresh = Set(newEntries.map(\.handle))
            let overflow = table.count - Self.capacityPerScope
            let victims = table.keys.filter { !fresh.contains($0) }.sorted().prefix(overflow)
            for victim in victims { table[victim] = nil }
            indexes[scope] = indexes[scope]?.filter { table[$0.value] != nil }
        }
        entries[scope] = table
        order.removeAll { $0 == scope }
        order.append(scope)
    }

    /// Drops one handle whose element no longer exists.
    func forget(_ handle: Int, in scope: HandleScope) {
        lock.lock(); defer { lock.unlock() }
        entries[scope]?[handle] = nil
        indexes[scope] = indexes[scope]?.filter { $0.value != handle }
    }

    /// Drops a handle from whichever scope holds it. The act tools use it when an element is found
    /// dead: they know the number, and the number is unique across scopes.
    func forgetEverywhere(_ handle: Int) {
        lock.lock(); defer { lock.unlock() }
        for scope in Array(entries.keys) where entries[scope]?[handle] != nil {
            entries[scope]?[handle] = nil
            indexes[scope] = indexes[scope]?.filter { $0.value != handle }
        }
    }

    /// Forgets a scope — a closed window must not leave live handles behind.
    func invalidate(_ scope: HandleScope) {
        lock.lock(); defer { lock.unlock() }
        entries[scope] = nil
        indexes[scope] = nil
        order.removeAll { $0 == scope }
    }

    func resolve(_ handle: Int, in scope: HandleScope) -> HandleLookup {
        lock.lock(); defer { lock.unlock() }
        if let table = entries[scope] {
            if let entry = table[handle] { return .found(entry) }
            // The number may belong to a different scope's directory: name it instead of "unknown".
            if let owner = ownerOf(handle, excluding: scope) { return .otherScope(owner: owner) }
            return .unknown(highest: table.keys.max() ?? 0)
        }
        if let owner = ownerOf(handle, excluding: scope) { return .otherScope(owner: owner) }
        return .noDirectory
    }

    /// The scope that issued this number, whichever it is. Numbers are monotonic across the whole
    /// process, so at most one scope holds a given one: the act tools use this to tell "this handle
    /// belongs to the other pair of tools" from "nobody ever issued it".
    func scope(of handle: Int) -> HandleScope? {
        lock.lock(); defer { lock.unlock() }
        for candidate in order.reversed() where entries[candidate]?[handle] != nil { return candidate }
        return nil
    }

    /// The most recently read OTHER scope that issued this number.
    private func ownerOf(_ handle: Int, excluding scope: HandleScope) -> HandleScope? {
        for candidate in order.reversed() where candidate != scope {
            if entries[candidate]?[handle] != nil { return candidate }
        }
        return nil
    }

    /// Test hook: a clean registry per test, so tests do not see each other's handles and can
    /// predict the numbers. Never called by the app — the monotonic counter is the whole point.
    func reset() {
        lock.lock(); defer { lock.unlock() }
        entries = [:]
        indexes = [:]
        order = []
        lastHandle = 0
    }
}

// MARK: - Parsing

enum HandleParser {

    /// "e17" → 17. Accepts a bare number and any case, because the model copies what it read.
    static func number(_ raw: String) -> Int? {
        let text = raw.trimmingCharacters(in: .whitespaces).lowercased()
        let digits = text.hasPrefix("e") ? String(text.dropFirst()) : text
        guard let value = Int(digits), value > 0 else { return nil }
        return value
    }

    static func text(_ number: Int) -> String { "e\(number)" }
}

// MARK: - Refusals

enum HandleRefusal {

    /// The sentence the model reads when a handle cannot be used.
    static func message(handle: Int, scope: HandleScope, lookup: HandleLookup) -> String {
        let name = HandleParser.text(handle)
        switch lookup {
        case .found:
            return ""
        case .noDirectory:
            return "No directory has been read for \(scope.label), so \(name) addresses nothing. "
                + "Call \(scope.owningTool) first, then act on a handle it prints."
        case .unknown(let highest):
            return "\(name) was never issued for \(scope.label) (the highest number there is "
                + "e\(highest)), or its element has since gone. Read the directory again with "
                + "\(scope.owningTool) for the current handles."
        case .otherScope(let owner):
            return "\(name) belongs to \(owner.label), not \(scope.label). Act on it with "
                + "\(owner.actingTool), or read \(scope.label) with \(scope.owningTool) for its own handles."
        }
    }
}

extension HandleRefusal {

    /// An element that was valid when it was read and no longer is. Distinct from "no children":
    /// the model must not take a vanished branch for an empty one.
    static func gone(handle: Int) -> String {
        "\(HandleParser.text(handle)) no longer exists: the element was removed or replaced since it "
            + "was read (a folder collapsed, a tab changed, a list reloaded). This is not an empty "
            + "branch. Read the window again for its current handles."
    }

    /// A handle given to computer_window_act that the desktop pair issued.
    static func desktopHandleInWindowAct(handle: Int) -> String {
        "\(HandleParser.text(handle)) belongs to the desktop (the Dock or the menu bar), not to a window. "
            + "Act on it with computer_screen_act."
    }

    /// A handle given to computer_window_act that no read ever issued, or that has been dropped.
    static func unissuedForWindowAct(handle: Int) -> String {
        "\(HandleParser.text(handle)) is not a handle of any window that has been read (never issued, or "
            + "dropped since). Call computer_window first, then act on a handle it prints."
    }

    /// The element did not answer at all, which is neither alive nor proven gone.
    static func unreachable(handle: Int) -> String {
        "\(HandleParser.text(handle)) did not answer: the app is busy or has quit. Try once more; "
            + "if it keeps failing, read the window again."
    }
}
