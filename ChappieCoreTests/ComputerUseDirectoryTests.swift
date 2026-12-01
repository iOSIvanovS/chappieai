// ComputerUseDirectoryTests.swift
// ChappieCoreTests
//
// Tests for the skeleton directory and for the handle registry: the two things that decide what the
// model reads and which element a number fires at. All pure — a handle entry holds an AXUIElement,
// but nothing here talks to another process.

import Testing
import Foundation
import CoreGraphics
import ApplicationServices
@testable import ChappieCore

private func node(
    _ handle: Int,
    _ role: String = "button",
    _ label: String = "Run",
    depth: Int = 0,
    state: String = "",
    actions: [String]? = ["AXPress"],
    enabled: Bool = true,
    cut: Int = 0
) -> DirectoryNode {
    DirectoryNode(handle: handle, role: role, label: label, state: state,
                  actions: actions, enabled: enabled, depth: depth, cut: cut)
}

// MARK: - One line

@Suite("Directory line")
struct ComputerUseDirectoryLineTests {

    @Test("Indentation is the depth, two spaces per level")
    func indentation() {
        let text = ComputerUseDirectory.line(for: node(4, "row", "Sources", depth: 2))
        #expect(text.hasPrefix("    e4"))
    }

    @Test("Depth beyond the cap stops indenting instead of running off the line")
    func depthCapped() {
        let text = ComputerUseDirectory.line(for: node(1, "row", "x", depth: 40))
        let indent = text.prefix { $0 == " " }.count
        #expect(indent == ComputerUseDirectory.depthLimit * 2)
    }

    @Test("A handle keeps a fixed column so lines line up")
    func handleColumn() {
        let one = ComputerUseDirectory.line(for: node(7, "button", "A"))
        let many = ComputerUseDirectory.line(for: node(1234, "button", "A"))
        // The handle column is five characters wide: "e7" arrives with three spaces, "e1234" with none.
        // The role column that follows is ten wide, so "button" is padded and then a space separates.
        #expect(one.contains("e7   button"))
        #expect(many.contains("e1234button"))
    }

    @Test("The widest role keeps its full name and a space before the label")
    func widestRoleIsNotCutOrGlued() {
        // Seen live: "dockitem" filled its 8-wide column exactly and printed as dockitem"Finder",
        // and "menubaritem" printed as "menubari". Both read as noise to a model.
        let dock = ComputerUseDirectory.line(for: node(2, "dockitem", "Finder"))
        #expect(dock.contains("dockitem   \"Finder\""))
        let bar = ComputerUseDirectory.line(for: node(3, "menubaritem", "File"))
        #expect(bar.contains("menubaritem \"File\""), "a role longer than the column is not truncated")
        #expect(!bar.contains("menubari \""))
    }

    @Test("A role wider than the column still gets one space")
    func overlongRole() {
        let text = ComputerUseDirectory.line(for: node(1, "averyverylongrolename", "x"))
        #expect(text.contains("averyverylongrolename \"x\""))
    }

    @Test("State and cut are printed only when they say something")
    func stateAndCut() {
        #expect(ComputerUseDirectory.line(for: node(1, "twist", "VM", state: "expanded")).contains("expanded"))
        #expect(ComputerUseDirectory.line(for: node(1, "group", "g", cut: 12)).contains("(+12)"))
        #expect(!ComputerUseDirectory.line(for: node(1, "group", "g")).contains("(+"))
    }

    @Test("A container without a label prints a dash, not an empty quote")
    func emptyLabel() {
        let text = ComputerUseDirectory.line(for: node(3, "group", ""))
        #expect(text.contains(" - "))
        #expect(!text.contains("\"\""))
    }

    @Test("A long label is cut, because it only describes the element")
    func longLabel() {
        let text = ComputerUseDirectory.line(for: node(1, "text", String(repeating: "a", count: 200)))
        #expect(text.contains("…"))
        #expect(text.count < 120)
    }
}

// MARK: - Action hint

@Suite("Directory action hint")
struct ComputerUseDirectoryActionTests {

    @Test("Declared actions are printed short, in declaration order")
    func listed() {
        #expect(ComputerUseDirectory.actionHint(node(1, actions: ["AXPress", "AXShowMenu"])) == "[press menu]")
    }

    @Test("A disabled control says so, whatever it declares")
    func disabledWins() {
        #expect(ComputerUseDirectory.actionHint(node(1, actions: ["AXPress"], enabled: false)) == "disabled")
    }

    @Test("Actions that could not be read are a question, not a promise")
    func unknown() {
        #expect(ComputerUseDirectory.actionHint(node(1, actions: nil)) == "[?]")
    }

    @Test("Nothing declared means AX cannot act on it — printed for context")
    func noActions() {
        #expect(ComputerUseDirectory.actionHint(node(1, actions: [])) == "no-actions")
    }

    @Test("A noisy action list is cut with +N")
    func noisyList() {
        let actions = ["AXPress", "AXShowMenu", "AXConfirm", "AXIncrement", "AXDecrement",
                       "AXPick", "AXCancel", "AXRaise"]
        let hint = ComputerUseDirectory.actionHint(node(1, actions: actions))
        #expect(hint.contains("+2"))
    }
}

// MARK: - Narrowing

@Suite("Directory narrowing")
struct ComputerUseDirectoryNarrowingTests {

    private var tree: [DirectoryNode] {
        [
            node(1, "window", "Chappie — main", depth: 0, actions: nil),
            node(2, "split", "", depth: 1, actions: nil),
            node(3, "outline", "Project navigator", depth: 2, actions: nil),
            node(4, "row", "Sources", depth: 3),
            node(5, "row", "Tests", depth: 3),
            node(6, "toolbar", "", depth: 1, actions: nil),
            node(7, "button", "Run", depth: 2),
            node(8, "button", "Stop", depth: 2, enabled: false)
        ]
    }

    @Test("A filter keeps the match and the ancestor chain that explains where it sits")
    func keepsAncestors() {
        // "Run" sits under window → toolbar; the split and its outline are siblings, not ancestors.
        let kept = ComputerUseDirectory.matching(tree, query: "run")
        #expect(kept.map(\.handle) == [1, 6, 7])
    }

    @Test("A filter matches the role as well as the label")
    func matchesRole() {
        let kept = ComputerUseDirectory.matching(tree, query: "toolbar")
        #expect(kept.map(\.handle) == [1, 6])
    }

    @Test("An empty filter is not a different tree")
    func emptyQuery() {
        #expect(ComputerUseDirectory.matching(tree, query: "  ").count == tree.count)
    }

    @Test("A filter that matches nothing yields nothing, not the whole tree")
    func noMatch() {
        #expect(ComputerUseDirectory.matching(tree, query: "zzz").isEmpty)
    }

    @Test("A subtree is rebased to its own root and stops at the next sibling")
    func subtree() {
        let branch = ComputerUseDirectory.subtree(of: 3, in: tree)
        #expect(branch?.map(\.handle) == [3, 4, 5])
        #expect(branch?.first?.depth == 0)
        #expect(branch?.last?.depth == 1)
    }

    @Test("A subtree of a handle that is not in the directory is nil, not an empty list")
    func subtreeMissing() {
        #expect(ComputerUseDirectory.subtree(of: 99, in: tree) == nil)
    }
}

// MARK: - Whole reply

@Suite("Directory reply")
struct ComputerUseDirectoryFormatTests {

    @Test("An empty walk says so instead of printing a header alone")
    func empty() {
        let text = ComputerUseDirectory.format([], header: "Chappie — window 12", limit: 50)
        #expect(text.contains("empty"))
        #expect(text.contains("Chappie — window 12"))
    }

    @Test("Past the limit the tail is dropped and counted")
    func limit() {
        let nodes = (1...10).map { node($0, "row", "row \($0)") }
        let text = ComputerUseDirectory.format(nodes, header: "h", limit: 4)
        #expect(text.contains("e4 "))
        #expect(!text.contains("e5 "))
        #expect(text.contains("6 more line(s)"))
    }

    @Test("The guidance explains indentation, handles and (+N)")
    func guidance() {
        let text = ComputerUseDirectory.format([node(1)], header: "h", limit: 10)
        #expect(text.contains("handle"))
        #expect(text.contains("parent"))
        #expect(text.contains("filter"))
    }
}

// MARK: - Handles

@Suite("Handle registry")
struct HandleRegistryTests {

    private let element = AXUIElementCreateSystemWide()

    private func entry(_ handle: Int, label: String = "x") -> DirectoryEntry {
        DirectoryEntry(handle: handle, role: "button", label: label, state: "",
                       actions: ["AXPress"], enabled: true, depth: 0, element: element)
    }

    @Test("Numbers never repeat, so an old handle cannot address a new element")
    func monotonic() {
        let registry = HandleRegistry()
        let first = registry.nextHandle()
        let second = registry.nextHandle()
        #expect(second == first + 1)
        #expect(first > 0)
    }

    @Test("A re-read merges: a handle the model is holding still resolves")
    func merge() {
        // Handles are keyed by element identity, so a second read of the same window hands out the
        // same numbers for the elements that are still there. Dropping them would break `parent`
        // and every follow-up action the model plans between two replies.
        let registry = HandleRegistry()
        registry.publish(.window(12), entries: [entry(1), entry(2)])
        registry.publish(.window(12), entries: [entry(3)])

        guard case .found(let found) = registry.resolve(3, in: .window(12)) else {
            Issue.record("e3 should resolve in its own window")
            return
        }
        #expect(found.handle == 3)
        guard case .found = registry.resolve(1, in: .window(12)) else {
            Issue.record("e1 was read in this window and must survive a later read")
            return
        }
    }

    @Test("The same element keeps its number across reads; another element gets a new one")
    func identity() {
        let registry = HandleRegistry()
        let first = AXUIElementCreateSystemWide()
        let second = AXUIElementCreateSystemWide()
        let a = registry.handle(for: first, in: .window(12))
        let b = registry.handle(for: second, in: .window(12))
        #expect(a == b, "two reads of one place are the same element")

        let other = registry.handle(for: AXUIElementCreateApplication(42), in: .window(12))
        #expect(other != a)
    }

    @Test("Forgetting a dead element drops only that handle")
    func forget() {
        let registry = HandleRegistry()
        registry.publish(.window(12), entries: [entry(4), entry(5)])
        registry.forget(4, in: .window(12))
        guard case .unknown = registry.resolve(4, in: .window(12)) else {
            Issue.record("a forgotten element must not resolve")
            return
        }
        guard case .found = registry.resolve(5, in: .window(12)) else {
            Issue.record("forgetting one element dropped its neighbour")
            return
        }
    }

    @Test("Reading one window does not invalidate another")
    func scopesAreIndependent() {
        let registry = HandleRegistry()
        registry.publish(.window(12), entries: [entry(1, label: "first")])
        registry.publish(.window(13), entries: [entry(2, label: "second")])

        guard case .found(let a) = registry.resolve(1, in: .window(12)) else {
            Issue.record("window 12 lost its handle when window 13 was read")
            return
        }
        #expect(a.label == "first")
    }

    @Test("A handle from another scope is refused by name, not reported as unknown")
    func wrongScope() {
        let registry = HandleRegistry()
        registry.publish(.desktop, entries: [entry(5)])
        guard case .otherScope(let owner) = registry.resolve(5, in: .window(12)) else {
            Issue.record("a desktop handle asked for in a window must name its owner")
            return
        }
        #expect(owner == .desktop)
    }

    @Test("Before any directory is read the answer is 'no directory', not 'unknown handle'")
    func noDirectory() {
        let registry = HandleRegistry()
        guard case .noDirectory = registry.resolve(1, in: .window(12)) else {
            Issue.record("an unread scope must say so")
            return
        }
    }

    @Test("An invalidated scope is gone: a closed window leaves no live handles")
    func invalidate() {
        let registry = HandleRegistry()
        registry.publish(.window(12), entries: [entry(1)])
        registry.invalidate(.window(12))
        guard case .noDirectory = registry.resolve(1, in: .window(12)) else {
            Issue.record("invalidated scope must not resolve")
            return
        }
    }
}

// MARK: - Parsing and refusals

@Suite("Handle parsing")
struct HandleParserTests {

    @Test("e17, E17 and 17 are the same handle")
    func forms() {
        #expect(HandleParser.number("e17") == 17)
        #expect(HandleParser.number(" E17 ") == 17)
        #expect(HandleParser.number("17") == 17)
    }

    @Test("Zero, negatives and words are not handles")
    func rejects() {
        #expect(HandleParser.number("e0") == nil)
        #expect(HandleParser.number("e-3") == nil)
        #expect(HandleParser.number("button") == nil)
        #expect(HandleParser.number("") == nil)
    }

    @Test("Refusals name the tool that owns the handle")
    func refusalText() {
        let wrong = HandleRefusal.message(handle: 5, scope: .window(12), lookup: .otherScope(owner: .desktop))
        #expect(wrong.contains("e5"))
        #expect(wrong.contains("computer_screen_act"))
        #expect(wrong.contains("computer_window"))

        let unknown = HandleRefusal.message(handle: 9, scope: .window(12), lookup: .unknown(highest: 4))
        #expect(unknown.contains("e4"))
        #expect(unknown.contains("never issued"))
    }

    @Test("A vanished element is not an empty one")
    func gone() {
        let text = HandleRefusal.gone(handle: 7)
        #expect(text.contains("e7"))
        #expect(text.contains("no longer exists"))
        #expect(text.contains("not an empty branch"))
    }

    @Test("Liveness: only the invalid-element error means gone")
    func liveness() {
        #expect(AXRead.alive(.success))
        #expect(!AXRead.alive(.invalidUIElement))
        // Busy is not gone: the app may answer a moment later.
        #expect(AXRead.alive(.cannotComplete))
    }

    @Test("An element with only an AXIdentifier is still named")
    func identifierLabel() {
        let text = ComputerUseDirectory.line(for: node(3, "split", "Workspace window tab content"))
        #expect(text.contains("Workspace window tab content"))
    }
}
