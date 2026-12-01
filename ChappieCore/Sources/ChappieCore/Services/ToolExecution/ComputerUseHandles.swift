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
// routine. A new directory for a scope replaces that scope's handles; the other scopes keep theirs.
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

/// Handles of every scope the model has read. A class behind a lock: the walk runs off the main
/// actor and the act tool resolves on it.
final class HandleRegistry: @unchecked Sendable {

    static let shared = HandleRegistry()

    private let lock = NSLock()
    private var entries: [HandleScope: [Int: DirectoryEntry]] = [:]
    private var order: [HandleScope] = []
    /// Numbers are monotonic for the life of the process. A handle from an older directory of the
    /// same window therefore can never accidentally address a different element that reuses its
    /// number: it simply is not in the current table any more.
    private var lastHandle = 0

    /// The next unused handle. Called once per printed line, off the main actor.
    func nextHandle() -> Int {
        lock.lock(); defer { lock.unlock() }
        lastHandle += 1
        return lastHandle
    }

    /// Replaces the scope's handles. Other scopes are untouched, so reading window B does not
    /// invalidate what the model learned about window A.
    func publish(_ scope: HandleScope, entries newEntries: [DirectoryEntry]) {
        lock.lock(); defer { lock.unlock() }
        entries[scope] = Dictionary(uniqueKeysWithValues: newEntries.map { ($0.handle, $0) })
        order.removeAll { $0 == scope }
        order.append(scope)
    }

    /// Forgets a scope — a closed window must not leave live handles behind.
    func invalidate(_ scope: HandleScope) {
        lock.lock(); defer { lock.unlock() }
        entries[scope] = nil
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
            return "\(name) was not issued in the last directory of \(scope.label) "
                + "(it printed e1…e\(highest)). Read the directory again with \(scope.owningTool) "
                + "if the window changed."
        case .otherScope(let owner):
            return "\(name) belongs to \(owner.label), not \(scope.label). Act on it with "
                + "\(owner.actingTool), or read \(scope.label) with \(scope.owningTool) for its own handles."
        }
    }
}
