// ComputerUseSkeleton.swift
// ChappieCore
//
// WHY THIS FILE:
// Turns one accessibility subtree into the skeleton leaves of a directory: containers, rows,
// twisties and labelled controls, each with a handle, printed to a depth and a node budget instead
// of dumped whole. Xcode's window carries thousands of nodes and a full dump costs more than the
// picture and reads worse, so the model is given the shape of the window plus a way to expand one
// branch (`parent: e12`) or search it (`filter`).
//
// Handles come from the registry by ELEMENT IDENTITY (CFEqual), not by position, so walking the same
// window again — with a filter, or from a branch — prints the same numbers the model already has.
//
// A walk stays inside one window. A window element is a child of its APPLICATION in this tree, and
// Xcode has three windows, so a walk that wandered would print two other projects as noise under a
// header naming one. Sibling windows are stepped over; they are listed in the reply by id instead.
//
// Three rules keep a walk from becoming a hang:
//   ON SCREEN ONLY. Every child is visited with a clip rectangle narrowed by its parents; what
//   falls outside is dropped and counted, never printed as an un-hittable target.
//   HARD BUDGETS. A node budget, a depth cap and a deadline. Past the deadline the directory comes
//   back marked partial instead of blocking, because every attribute read is a cross-process call
//   and a hung app hangs the walk.
//   CONTAINERS ARE CHEAP. Actions are probed only on controls, not on groups: one cross-process
//   call per element is the expensive part of a walk.
//
// Pure arithmetic lives in ComputerUseDirectory.swift and ComputerUseAXTarget.swift.

import Foundation
import CoreGraphics
import AppKit
import ApplicationServices

/// Hard limits on one skeleton walk. Defaults come from the measurement of 2026-12-01: an Xcode
/// window held 334–416 nodes at depth 9–10 in 132–195 ms, so a budget of 150 lines is about a third
/// of what is there and still costs a fifth of the tokens a picture of it does.
struct SkeletonLimits {
    var nodeBudget: Int = 150
    var depthCap: Int = 12
    var rowsPerOutline: Int = 200
    var deadline: Date = Date().addingTimeInterval(20)

    static let `default` = SkeletonLimits()

    static func within(seconds: TimeInterval, budget: Int = 150) -> SkeletonLimits {
        SkeletonLimits(nodeBudget: budget, deadline: Date().addingTimeInterval(seconds))
    }
}

/// What one walk produced.
struct SkeletonOutcome: @unchecked Sendable {
    var nodes: [DirectoryNode] = []
    var entries: [DirectoryEntry] = []
    /// Elements the tree had but the screen (or the budget) did not allow: scrolled away, collapsed,
    /// anonymous, or past a limit.
    var hidden: Int = 0
    /// True when the deadline cut the walk short, so the directory may be missing controls.
    var partial = false
}

enum SkeletonRole {

    /// Roles that give the tree its shape. They are printed even without a label, and their actions
    /// are not probed: a group declares nothing worth a cross-process call.
    static let structural: Set<String> = [
        kAXWindowRole, kAXSheetRole, kAXGroupRole, kAXSplitGroupRole, kAXScrollAreaRole,
        kAXOutlineRole, kAXTableRole, kAXListRole, kAXColumnRole, kAXToolbarRole,
        kAXTabGroupRole, kAXLayoutAreaRole, "AXWebArea", kAXMenuRole, kAXMenuBarRole,
        "AXPopover", "AXDrawer", "AXBrowser", "AXGrid", "AXApplication"
    ]

    static func isStructural(_ role: String) -> Bool { structural.contains(role) }

    /// Roles where "enabled or greyed out" is a real question. Used to decide whether a missing
    /// AXEnabled is worth saying out loud.
    static let enableable: Set<String> = [
        kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole,
        kAXSliderRole, kAXTextFieldRole, kAXMenuItemRole, "AXLink"
    ]

    static func reportsEnabled(_ role: String) -> Bool { enableable.contains(role) }

    /// The one true word about an element's state, or empty. A chevron says expanded/collapsed, a
    /// Dock icon says whether its app is running (pressing a running one raises it, a stopped one
    /// launches it), and a menu bar title says it is open — that is the only sign a menu is showing.
    static func state(of element: AXUIElement, role: String) -> String {
        switch role {
        case "AXDisclosureTriangle":
            return AXRead.expansion(element) ?? ""
        case "AXDockItem":
            guard let running = AXRead.bool(element, "AXIsApplicationRunning") else { return "" }
            return running ? "running" : "not running"
        case kAXMenuBarItemRole:
            return AXRead.bool(element, kAXSelectedAttribute) == true ? "open" : ""
        default:
            return ""
        }
    }

    /// Short, stable name for the directory column. Unknown roles lose their "AX" prefix.
    static func short(_ role: String) -> String {
        switch role {
        case kAXWindowRole:              return "window"
        case kAXSheetRole:               return "sheet"
        case kAXGroupRole:               return "group"
        case kAXSplitGroupRole:          return "split"
        case kAXScrollAreaRole:          return "scroll"
        case kAXOutlineRole:             return "outline"
        case kAXTableRole:               return "table"
        case kAXListRole:                return "list"
        case kAXRowRole, "AXOutlineRow": return "row"
        case kAXColumnRole:              return "column"
        case kAXToolbarRole:             return "toolbar"
        case kAXTabGroupRole:            return "tabs"
        case kAXLayoutAreaRole:          return "layout"
        case "AXWebArea":                return "web"
        case kAXMenuRole:                return "menu"
        case kAXMenuBarRole:             return "menubar"
        case kAXMenuBarItemRole:         return "menubaritem"
        case kAXMenuItemRole:            return "item"
        case "AXPopover":                return "popover"
        case "AXDrawer":                 return "drawer"
        case "AXApplication":            return "app"
        case "AXDisclosureTriangle":     return "twist"
        case kAXStaticTextRole:          return "text"
        case kAXTextFieldRole:           return "field"
        case kAXTextAreaRole:            return "area"
        case kAXCheckBoxRole:            return "check"
        case kAXRadioButtonRole:         return "radio"
        case kAXPopUpButtonRole:         return "popup"
        case kAXMenuButtonRole:          return "menubutton"
        case kAXImageRole:               return "image"
        case kAXSliderRole:              return "slider"
        case "AXLink":                   return "link"
        default:
            return role.hasPrefix("AX") ? role.dropFirst(2).lowercased() : role.lowercased()
        }
    }
}

extension ToolExecutionService {

    /// Walks `root` (a window element, an element inside it, or the Dock list) and publishes the
    /// handles it hands out under `scope`. Call OFF the main actor: every read is a cross-process
    /// call. The own-process exception is the caller's to handle (see ComputerUseWindowTool).
    static func skeleton(root: AXUIElement,
                         scope: HandleScope,
                         clip: CGRect,
                         display: CGRect,
                         limits: SkeletonLimits = .default,
                         crossWindow: Bool = false) -> SkeletonOutcome {
        let builder = SkeletonBuilder(scope: scope, clip: clip, display: display,
                                      limits: limits, crossWindow: crossWindow)
        builder.visit(root, depth: 0, clip: clip)
        return builder.outcome
    }

    /// The element to start a branch walk at, or nil when it is gone. Walking from the element
    /// itself is what makes `parent` work: the branch cannot be cut off by the budget that cut it
    /// off before, because the walk no longer starts above it. The clip stays the window's, so a
    /// descendant's visibility is still judged against the window, not against its ancestors.
    static func branchRoot(for target: AXUIElement) -> AXUIElement? {
        AXRead.isAlive(target) ? target : nil
    }
}

// MARK: - Builder

/// One mutable walk. A class so the recursion carries state without inout chains, and it never
/// leaves the thread that created it.
private final class SkeletonBuilder {

    private let scope: HandleScope
    private let display: CGRect
    private let limits: SkeletonLimits
    private let crossWindow: Bool
    private var budget: Int
    fileprivate var outcome = SkeletonOutcome()

    init(scope: HandleScope, clip: CGRect, display: CGRect, limits: SkeletonLimits,
         crossWindow: Bool) {
        self.scope = scope
        self.display = display
        self.limits = limits
        self.crossWindow = crossWindow
        self.budget = limits.nodeBudget
    }

    func visit(_ element: AXUIElement, depth: Int, clip: CGRect) {
        guard depth <= limits.depthCap, budget > 0 else { return }
        if Date() > limits.deadline { outcome.partial = true; return }

        let role = AXRead.string(element, kAXRoleAttribute) ?? ""

        // Another window of the same app is not part of this one. Xcode reaches its project windows
        // through the application element: walking into them would print two other projects under a
        // header that names one, and drop their controls into the wrong handle scope.
        if !crossWindow, depth > 0, role == kAXWindowRole { return }

        let structural = SkeletonRole.isStructural(role)

        // A menu that is not open still lists its items, all with an empty 0×0 frame (measured on the
        // menu bar). Printed, they would look like live targets and every press would miss.
        if role == kAXMenuRole, AXRead.frame(element) == nil { return }
        // The Dock's separator is titled with a number ("0.4285714"): noise, and nothing to press.
        if role == "AXDockItem", AXRead.string(element, kAXSubroleAttribute) == "AXSeparatorDockItem" { return }

        // Clip first: an element off the screen cannot be acted on and must not be printed.
        var childClip = clip
        if let box = AXRead.frame(element) {
            guard AXVisibility.isVisible(box, clip: clip, display: display) else {
                outcome.hidden += 1
                return
            }
            if role == kAXScrollAreaRole || role == kAXOutlineRole {
                childClip = AXVisibility.narrow(clip, to: box)
            }
        }

        // An outline owns its rows: their chevrons and labels live in the row's cells, and walking
        // it generically would print the same content as anonymous noise.
        if role == kAXOutlineRole {
            let handle = emit(element, role: role, label: label(of: element), state: "",
                              actions: nil, probe: false, depth: depth)
            appendRows(element, parentDepth: depth + 1, handle: handle, clip: childClip)
            return
        }

        let name = label(of: element)
        let printed = structural || !name.isEmpty
            || AXElementInfo.targetRoles.contains(role) || role == "AXDisclosureTriangle"

        var nodeHandle: Int?
        if printed {
            let state = SkeletonRole.state(of: element, role: role)
            nodeHandle = emit(element, role: role, label: name, state: state,
                              actions: nil, probe: !structural, depth: depth)
        } else {
            outcome.hidden += 1
        }

        let children = AXRead.elements(element, kAXChildrenAttribute) ?? []
        var visited = 0
        for child in children {
            if budget <= 0 || Date() > limits.deadline { break }
            visit(child, depth: depth + 1, clip: childClip)
            visited += 1
        }
        // Children the budget refused are reported on the container itself, so its handle is the
        // obvious thing to pass as `parent`.
        let unvisited = children.count - visited
        if unvisited > 0, let nodeHandle, let index = outcome.nodes.firstIndex(where: { $0.handle == nodeHandle }) {
            outcome.nodes[index].cut += unvisited
        }
    }

    // MARK: Rows

    private func appendRows(_ outline: AXUIElement, parentDepth: Int, handle: Int?, clip: CGRect) {
        let rows = (AXRead.elements(outline, kAXRowsAttribute) ?? []).prefix(limits.rowsPerOutline)
        var skipped = 0
        for row in rows {
            guard budget > 0, Date() <= limits.deadline else { skipped += 1; continue }
            var name = ""
            var twist: (element: AXUIElement, state: String)?
            scan(row, depth: 0) { element, role in
                switch role {
                case kAXTextFieldRole, kAXStaticTextRole:
                    if name.isEmpty { name = AXRead.string(element, kAXValueAttribute) ?? "" }
                case "AXDisclosureTriangle":
                    if twist == nil { twist = (element, AXRead.expansion(element) ?? "") }
                default: break
                }
            }
            guard let box = AXRead.frame(row), !name.isEmpty,
                  AXVisibility.isVisible(box, clip: clip, display: display) else {
                outcome.hidden += 1
                continue
            }
            let rowHandle = emit(row, role: kAXRowRole, label: name, state: "",
                                 actions: nil, probe: true, depth: parentDepth)
            if let twist {
                _ = emit(twist.element, role: "AXDisclosureTriangle", label: name,
                         state: twist.state, actions: nil, probe: true, depth: parentDepth + 1)
            }
            _ = rowHandle
        }
        if skipped > 0, let handle, let index = outcome.nodes.firstIndex(where: { $0.handle == handle }) {
            outcome.nodes[index].cut += skipped
        }
    }

    private func scan(_ element: AXUIElement, depth: Int, visit: (AXUIElement, String) -> Void) {
        guard depth <= 5 else { return }
        let role = AXRead.string(element, kAXRoleAttribute) ?? ""
        visit(element, role)
        for child in AXRead.elements(element, kAXChildrenAttribute) ?? [] {
            scan(child, depth: depth + 1, visit: visit)
        }
    }

    // MARK: Emit

    @discardableResult
    private func emit(_ element: AXUIElement, role: String, label: String, state: String,
                      actions: [String]?, probe: Bool, depth: Int) -> Int? {
        guard budget > 0 else { return nil }
        budget -= 1
        let handle = HandleRegistry.shared.handle(for: element, in: scope)

        var enabled = true
        var known = true
        var declared = actions
        if probe {
            if Date() > limits.deadline { outcome.partial = true }
            else {
                let read = AXRead.enabledState(element)
                enabled = read.value
                // Only a control can be greyed out; rows and Dock items never report the flag, and
                // flagging each of them would bury the controls where it matters.
                known = read.known || !SkeletonRole.reportsEnabled(role)
                // A greyed-out control declares the same actions and ignores all of them.
                declared = enabled ? AXRead.actionNames(element) : nil
            }
        } else {
            enabled = AXRead.enabledState(element).value
        }

        let short = SkeletonRole.short(role)
        var note = state
        if !enabled, note.isEmpty { note = "disabled" }

        outcome.nodes.append(DirectoryNode(
            handle: handle, role: short, label: label, state: note,
            actions: declared, enabled: enabled, enabledKnown: known, depth: depth
        ))
        outcome.entries.append(DirectoryEntry(
            handle: handle, role: short, label: label, state: note,
            actions: declared, enabled: enabled, enabledKnown: known, depth: depth, element: element
        ))
        return handle
    }

    /// What the element is called. The developer-set AXIdentifier is the last resort: it is not a
    /// name anyone wrote for a reader ("NSOutlineViewDisclosureButtonKey"), but on an unlabelled
    /// container it still says more than a dash, and unlike a title it does not change with state.
    private func label(of element: AXUIElement) -> String {
        AXRead.string(element, kAXTitleAttribute)
            ?? AXRead.string(element, kAXValueAttribute)
            ?? AXRead.string(element, "AXDescription")
            ?? AXRead.identifier(element)
            ?? ""
    }
}
