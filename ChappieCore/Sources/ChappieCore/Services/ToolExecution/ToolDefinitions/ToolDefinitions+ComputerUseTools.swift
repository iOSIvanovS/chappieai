// ToolDefinitions+ComputerUseTools.swift
// ChappieCore
//
// Computer Use tool definitions — the four tools of the accessibility design, in two pairs:
// computer_screen and computer_window look (a picture plus an accessibility directory of handles),
// and their _act twins act on one handle and answer with the same view. There is no cursor tool:
// nothing is aimed by coordinate, so a picture never carries a pointer the model must aim.
// Handles, state and actions are the whole vocabulary; the current chart of it is in
// architecture-computer.md.

import Foundation

extension ToolExecutionService {

    func computerUseTools() -> [AITool] {
        [
            computerScreenTool(),
            computerScreenActTool(),
            computerWindowTool(),
            computerWindowActTool(),
        ]
    }

    private func computerScreenTool() -> AITool {
        AITool(function: AIFunctionDefinition(
            name: "computer_screen",
            description: """
            Look at the whole desktop. Returns a picture of one monitor, the number of connected monitors, \
            every running app with its window count, and an accessibility directory of the Dock and of the \
            menu bar of the frontmost app. Each directory line has a handle such as e17; handles from this \
            tool address Dock icons and menu bar items, and are used with computer_screen_act. \
            Use it to see what is running, to find an app before looking inside it, or to launch an app \
            from the Dock. No coordinates are involved anywhere.
            """,
            parameters: AIToolParameters(
                properties: [
                    "monitor": AIToolProperty(
                        type: "integer",
                        description: "Zero-based monitor index. 0 = main display (default)."
                    ),
                    "app": AIToolProperty(
                        type: "string",
                        description: "Whose menu bar to read: an app name or bundle id from the running list, e.g. \"Xcode\". Default: the frontmost app, which is Chappie itself while you work — so name the app whose menus you need."
                    )
                ],
                required: []
            )
        ))
    }

    private func computerWindowTool() -> AITool {
        AITool(function: AIFunctionDefinition(
            name: "computer_window",
            description: """
            Look inside one window. Returns a picture of that window and an accessibility directory of \
            its contents, where each line carries a handle such as e17. The window does not have to be \
            frontmost or uncovered: it is captured by id, so a window behind others answers too. \
            Choose the window with window: <id from the list> or app: "<app name>". With neither, the \
            frontmost app's front window is used. When an app has several windows the answer names the \
            one it captured and lists its siblings, so you can ask for another by id. \
            parent: <handle> prints one branch of the tree in more depth; filter: <text> narrows the \
            directory to matching lines and their ancestors; limit sets how many lines are printed. \
            Act on the handles with computer_window_act. For the Dock and the menu bar use \
            computer_screen — they are not inside any window. \
            iOS Simulator apps are read through the Simulator window (Device Hub), and only what the app \
            draws as its own content is listed. UIKit bars, the navigation bar and the tab bar, are \
            usually absent from the directory, so a screen can be entered but not left unless its back \
            control is drawn as content.
            """,
            parameters: AIToolParameters(
                properties: [
                    "window": AIToolProperty(
                        type: "integer",
                        description: "Window id as printed by an earlier answer, e.g. 837. Ask computer_screen to see what is open."
                    ),
                    "app": AIToolProperty(
                        type: "string",
                        description: "An app name or bundle id, e.g. \"Xcode\" or com.apple.dt.Xcode. Its front window is used."
                    ),
                    "parent": AIToolProperty(
                        type: "string",
                        description: "Handle of an element to print as a branch: the element and everything under it, written as the directory prints it (e.g. \"e108\"; a bare \"108\" works too). Use it when the default depth cuts a subtree off."
                    ),
                    "filter": AIToolProperty(
                        type: "string",
                        description: "Keep only directory lines whose role or label contains this text, plus the ancestors that explain where they sit. Case-insensitive."
                    ),
                    "limit": AIToolProperty(
                        type: "integer",
                        description: "Maximum number of directory lines to print. Default: 200."
                    )
                ],
                required: []
            )
        ))
    }

    private func computerScreenActTool() -> AITool {
        AITool(function: AIFunctionDefinition(
            name: "computer_screen_act",
            description: """
            Act on one element from computer_screen — a Dock icon, a menu bar title, an item of an open \
            menu — then wait 3 seconds and answer with the same view as computer_screen, so you see what \
            the action did. Pressing a Dock icon of a running app raises its window (this is how a \
            minimised or covered window is brought forward); pressing one that is not running launches it. \
            Pressing a menu bar title opens its menu, and the answer lists the menu's items as new \
            handles: press one of them next. The answer starts with a verdict: what was sent, and \
            whether the element's own state changed. No cursor is moved, no coordinate is used. \
            A handle from computer_window is refused here by name; use computer_window_act for it.
            """,
            parameters: AIToolParameters(
                properties: [
                    "handle": AIToolProperty(
                        type: "string",
                        description: "The element, as printed by computer_screen: e17 (or just 17)."
                    ),
                    "action": AIToolProperty(
                        type: "string",
                        description: "One of the actions the line declares in [brackets] — press, menu, … Default: the element's first declared action. Also accepted: focus, reveal (bring into view), set (with value), type (with value)."
                    ),
                    "value": AIToolProperty(
                        type: "string",
                        description: "The text or number to write, with action: set (needs an element whose value AX lets us change) or type (typed with the keyboard at the caret of the focused element)."
                    ),
                    "monitor": AIToolProperty(
                        type: "integer",
                        description: "Which monitor the answer shows. Default: the one computer_screen last looked at."
                    ),
                    "app": AIToolProperty(
                        type: "string",
                        description: "Whose menu bar the answer lists. Default: the app computer_screen last read. Pass it when you press a menu bar title of another app."
                    )
                ],
                required: ["handle"]
            )
        ))
    }

    private func computerWindowActTool() -> AITool {
        AITool(function: AIFunctionDefinition(
            name: "computer_window_act",
            description: """
            Act on one element inside a window — a button, a disclosure triangle, a row, a field — by its \
            handle from computer_window, then wait 3 seconds and answer with the same view of that same \
            window: a fresh picture (not repeated if nothing on screen changed) and the directory. The \
            window does not have to be frontmost; the action goes to the element itself, wherever it is. \
            The answer starts with a verdict: what was sent and whether the element's own state changed. \
            Handles keep their number when the window is read again, so a handle you hold stays good. \
            Actions: any the line declares in [brackets] (press, menu, confirm, inc, dec, pick, cancel); \
            focus; reveal, which scrolls the element into view; set with value, which writes a field's \
            text or a slider's number; type with value, which focuses the element and presses the keys in \
            its app without raising it, for fields that refuse set (newline presses Return). \
            In iOS Simulator apps type does not reach the app: use set there. \
            Nothing here clicks or drags: a control that ignores AX is reported \
            as ignoring it, and you reach the result another way, such as a menu item via computer_screen. \
            A handle from computer_screen is refused here by name; use computer_screen_act for it.
            """,
            parameters: AIToolParameters(
                properties: [
                    "handle": AIToolProperty(
                        type: "string",
                        description: "The element, as printed by computer_window: e173 (or just 173). The window is the one that issued it."
                    ),
                    "action": AIToolProperty(
                        type: "string",
                        description: "press, menu, confirm, inc, dec, pick, cancel — whatever the line declares — or focus, reveal, set, type. Default: the first declared action."
                    ),
                    "value": AIToolProperty(
                        type: "string",
                        description: "The text or number to write, with action: set."
                    )
                ],
                required: ["handle"]
            )
        ))
    }

    // MARK: - Individual definitions

}
