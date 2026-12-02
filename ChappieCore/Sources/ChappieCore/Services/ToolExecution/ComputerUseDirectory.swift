// ComputerUseDirectory.swift
// ChappieCore
//
// WHY THIS FILE:
// What the model reads for one window or for the desktop: a skeleton of the accessibility tree,
// one line per element, addressed by handle. It replaces the old flat directory that printed
// `c=0.1234,0.5678` and aimed by geometry — coordinates are gone now that an action is addressed by
// identity, and the tree's own indentation is what ties a line to a place on the picture. A row of
// five toolbar buttons is five consecutive handles in one group, which is how the picture is read.
//
// The rendering is pure: same nodes, same text, no AX access. That is what the tests pin down.
// Reading the tree itself lives in ComputerUseSkeleton.swift, addresses in ComputerUseHandles.swift.

import Foundation

/// One line of the skeleton. Built by the walk, printed here, and stored in the registry so the act
/// tool can resolve it back to a live element.
struct DirectoryNode: Equatable {
    var handle: Int
    /// Short role: window, group, split, scroll, outline, row, twist, button, field, menubar, dock…
    var role: String
    /// Visible label. Descriptive only — it is never used to find the element again.
    var label: String
    /// "expanded" / "collapsed", "selected", "checked", "busy" — empty when there is nothing true.
    var state: String
    /// Full AX action names the element declares; nil when the walk could not ask.
    var actions: [String]?
    var enabled: Bool
    /// False when the app does not report AXEnabled at all (Xcode's debug bar does not), so `enabled`
    /// is a default and not a reading. The line says so instead of presenting a guess as a fact.
    var enabledKnown: Bool = true
    /// Nesting below the scope root: the indentation.
    var depth: Int
    /// Children that exist but were not printed (budget, depth cap). Expansion reaches them.
    var cut: Int = 0
}

/// Parsed shape of one line, so a renderer and its tests agree on the columns without a live element.
enum ComputerUseDirectory {

    /// Label length in the line. Descriptive text, not an address, so cutting it costs nothing —
    /// unlike the old 42-character truncation, which broke matching.
    static let labelLimit = 60

    /// Indentation stops growing here; deeper nodes stay readable instead of running off the line.
    static let depthLimit = 16

    // MARK: - Rendering

    /// The whole reply text. `header` is the caller's window/app description, printed first.
    static func format(_ nodes: [DirectoryNode], header: String, limit: Int) -> String {
        guard !nodes.isEmpty else {
            return header + "\n\nThe directory is empty: this element exposes no children that are "
                + "on screen. Of a browser window this is expected (its page tree is not exposed); "
                + "of anything else, read the picture and try a different parent."
        }
        let shown = Array(nodes.prefix(max(1, limit)))
        let dropped = nodes.count - shown.count
        var lines = [header, guidance]
        lines.append(contentsOf: shown.map(line))
        if dropped > 0 {
            lines.append("… \(dropped) more line(s) past the limit of \(limit). Raise limit, or "
                + "narrow the reply with filter — the tree is not lost.")
        }
        return lines.joined(separator: "\n")
    }

    /// Pads to `width`, and never truncates: a role longer than the column keeps its name and simply
    /// pushes the label right. Losing the tail of a role is worse than a ragged column.
    static func column(_ text: String, width: Int) -> String {
        text.count >= width ? text : text.padding(toLength: width, withPad: " ", startingAt: 0)
    }

    /// One line. Columns are fixed so the tree reads as a tree.
    static func line(for node: DirectoryNode) -> String {
        let indent = String(repeating: "  ", count: min(max(node.depth, 0), depthLimit))
        var line = indent + column(HandleParser.text(node.handle), width: 5)
        // One space after the column, always: the padding alone glued role to label whenever the
        // role was exactly as wide as the column ("dockitem"Finder"). The widest role must not be
        // cut either — "menubaritem" became "menubari", which is not a role anyone can recognise.
        line += column(node.role, width: 10) + " "
        let label = AXText.oneLine(node.label, limit: labelLimit)
        line += label.isEmpty ? "-" : "\"\(label)\""
        if !node.state.isEmpty { line += "  " + node.state }
        if node.cut > 0 { line += "  (+\(node.cut))" }
        line += "  " + actionHint(node)
        return line
    }

    /// How the element can be acted on, as far as it says.
    static func actionHint(_ node: DirectoryNode) -> String {
        guard node.enabled else { return "disabled" }
        guard let actions = node.actions else { return "[?]" }
        let listed = AXActionName.listed(actions)
        // No declared action is a real answer: AX cannot press what exposes nothing, and the line is
        // printed for context (a group, a label) rather than as something to act on.
        if listed.isEmpty { return "no-actions" }
        let hint = "[" + listed.joined(separator: " ") + "]"
        return node.enabledKnown ? hint : hint + " enabled?"
    }

    /// The paragraph under the header. Short on purpose: it rides in every reply, and every reply
    /// is charged again on each later request.
    static let guidance = """
        Each line: handle, role, "label", state, then the AX actions it declares. Indentation is the
        nesting — consecutive handles in one group are neighbours on the picture, which is how the
        two are matched. Act by handle; a line ending in (+N) has N children not shown, and its
        handle as `parent` expands them. `filter` matches role or label. `[?]` means the walk could
        not read the actions; `no-actions` means AX cannot act on it at all (printed for context).
        `enabled?` means the app does not report whether the control is enabled: the picture shows
        a greyed one, AX cannot.
        """

    // MARK: - Narrowing

    /// Nodes whose role or label contains `query`, plus the ancestor chain that explains where each
    /// one sits. An empty query keeps everything: filtering is narrowing, never a different tree.
    static func matching(_ nodes: [DirectoryNode], query: String) -> [DirectoryNode] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return nodes }
        var keep = [Bool](repeating: false, count: nodes.count)
        for (index, node) in nodes.enumerated() {
            guard node.role.lowercased().contains(needle) || node.label.lowercased().contains(needle)
            else { continue }
            keep[index] = true
            var depth = node.depth
            var walk = index - 1
            while walk >= 0 && depth > 0 {
                if nodes[walk].depth < depth {
                    keep[walk] = true
                    depth = nodes[walk].depth
                }
                walk -= 1
            }
        }
        return zip(nodes, keep).filter { $0.1 }.map { $0.0 }
    }

    /// The subtree of one handle: the node itself and everything nested under it. Nil when the
    /// handle is not in this directory — the caller turns that into the usual refusal.
    static func subtree(of handle: Int, in nodes: [DirectoryNode]) -> [DirectoryNode]? {
        guard let start = nodes.firstIndex(where: { $0.handle == handle }) else { return nil }
        // The whole branch is rebased, root included: a subtree prints from its own root at depth 0,
        // or its first line would arrive indented by however deep it sits in the full tree.
        let rootDepth = nodes[start].depth
        var collected = [nodes[start]]
        for node in nodes[(start + 1)...] {
            guard node.depth > rootDepth else { break }
            var copy = node
            copy.depth = node.depth - rootDepth
            collected.append(copy)
        }
        collected[0].depth = 0
        return collected
    }

    /// Counts for the header, so a reply says how big the tree really was.
    static func shape(_ nodes: [DirectoryNode]) -> (lines: Int, deepest: Int) {
        (nodes.count, nodes.map(\.depth).max() ?? 0)
    }
}
