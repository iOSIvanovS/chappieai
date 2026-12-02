// ToolDefinitions+ComputerUseTools.swift
// ChappieCore
//
// Computer Use tool definitions — screenshot, move, click, scroll, type.
// Every position is a FRACTION of the monitor (0...1), the single unit used across all the tools:
// it survives any rescaling of the picture on its way to the model.

import Foundation

extension ToolExecutionService {

    func computerUseTools() -> [AITool] {
        [
            computerScreenTool(),
            computerScreenActTool(),
            computerWindowTool(),
            computerWindowActTool(),
            computerScreenshotTool(),
            computerMoveTool(),
            computerMoveByTool(),
            computerClickTool(),
            computerScrollTool(),
            computerTypeTool(),
            computerZoomTool(),
            computerElementsTool(),
            computerTargetAXActionTool()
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

    private func computerTargetAXActionTool() -> AITool {
        AITool(function: AIFunctionDefinition(
            name: "computer_target_ax_action",
            description: """
            Act on one element of the accessibility directory by NAME — the trusted path, and the \
            cheap one: it finds the element, aims at it exactly, and acts, without moving the cursor \
            by eye and without a magnifier call. Use it whenever computer_elements has listed the \
            target; aim by hand only when AX is unavailable (a canvas, a game, an app that exposes \
            nothing). \
            target is role:name exactly as the directory prints it, for example twist:ViewModels or \
            row:Chappie#2 (the #n picks the second of several equal matches). \
            action is one of the words in that element's [brackets]: press, menu, confirm, inc, dec, \
            pick, cancel — sent as the element's own AX action, or "mouse" to click the element's own \
            point with a real mouse event. Default: press. \
            The answer says what was found, where it aimed, and whether the element's state changed, \
            so a silently ignored action is visible rather than assumed.
            """,
            parameters: AIToolParameters(
                properties: [
                    "target": AIToolProperty(
                        type: "string",
                        description: "role:name as printed by computer_elements, optionally with #n. Example: twist:ViewModels."
                    ),
                    "action": AIToolProperty(
                        type: "string",
                        description: "press (default), menu, confirm, inc, dec, pick, cancel — or mouse to click the element's point with a real mouse event."
                    ),
                    "monitor": AIToolProperty(
                        type: "integer",
                        description: "Zero-based monitor index. 0 = main display (default)."
                    ),
                    "delay": AIToolProperty(
                        type: "number",
                        description: "Seconds to wait after the action before capturing. Default: 1.0. Use 3.0 or more when the app answers over the network or animates slowly."
                    ),
                    "zoom": AIToolProperty(
                        type: "number",
                        description: "Optional magnifier span: when present the result is a native crop around the element instead of the whole monitor. 0.02 shows a 4% wide slice."
                    )
                ],
                required: ["target"]
            )
        ))
    }

    private func computerZoomTool() -> AITool {
        AITool(function: AIFunctionDefinition(
            name: "computer_zoom",
            description: """
            Magnify around a point: returns a 1:1 native crop of the screen, small and sharp, with the \
            cursor visible. Use it when the target is too small to read in a full-screen frame — a \
            disclosure chevron, a checkbox, a one-line list row. \
            The crop's own edges come back as fractions of the MONITOR, so aim with monitor fractions \
            interpolated between those edges; a position inside the crop is not a coordinate. \
            span is half the crop's width as a fraction of the monitor: 0.01 is a 2% wide slice around \
            the point, 0.05 shows 10%. Smaller span = more magnification. \
            The cursor does not move: this only changes what you see. computer_move_to and \
            computer_move_by also accept zoom to move and magnify in one call.
            """,
            parameters: AIToolParameters(
                properties: [
                    "span": AIToolProperty(
                        type: "number",
                        description: "Half the crop width as a fraction of the monitor, 0.005...0.25. 0.02 shows a 4% wide slice. Smaller = more zoom."
                    ),
                    "x": AIToolProperty(type: "number", description: "Horizontal centre of the crop as a fraction 0...1 of the monitor. Default: the cursor."),
                    "y": AIToolProperty(type: "number", description: "Vertical centre of the crop as a fraction 0...1 of the monitor. Default: the cursor."),
                    "monitor": AIToolProperty(
                        type: "integer",
                        description: "Zero-based monitor index. 0 = main display (default)."
                    ),
                    "delay": AIToolProperty(
                        type: "number",
                        description: "Seconds to wait before capturing. Default: 0.3."
                    )
                ],
                required: ["span"]
            )
        ))
    }

    private func computerElementsTool() -> AITool {
        AITool(function: AIFunctionDefinition(
            name: "computer_elements",
            description: """
            Return the accessibility directory for the app under the cursor, together with a fresh \
            screenshot. The directory lists every aimable control — buttons, fields, tabs, menu items, \
            list rows and disclosure chevrons — one per line, each with its geometric CENTRE as a \
            fraction of the monitor. Copy c straight into computer_move_to: the digits are fractions, \
            not pixels, so no arithmetic is involved. \
            Use it when a target is too small or too crowded to place by eye — a disclosure chevron that \
            expands a folder is about 10 points wide, two pixels in the full frame. \
            Each line also lists, in [brackets], the AX actions the element declares (press, menu, \
            confirm, inc, dec, pick), or "disabled" when the control is greyed out and ignores them. \
            Once a target is listed here, act on it with computer_target_ax_action rather than aiming \
            by hand: it takes the name, aims exactly, and reports whether the state changed. \
            Nothing is drawn on the picture; the directory is a reference that rides beside it. \
            The window is chosen the same way a click chooses it: the topmost window under the cursor, \
            so move the cursor over the target window first. \
            Elements that are in the tree but off screen — scrolled away, collapsed, outside the window — \
            are dropped and counted, so the list is what can actually be hit.
            """,
            parameters: AIToolParameters(
                properties: [
                    "limit": AIToolProperty(
                        type: "integer",
                        description: "Maximum number of elements to list, in reading order. Default: 120. Lower it to save tokens on a crowded screen; raise it for long lists."
                    ),
                    "monitor": AIToolProperty(
                        type: "integer",
                        description: "Zero-based monitor index. 0 = main display (default)."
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
            computer_screen — they are not inside any window.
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
                        type: "integer",
                        description: "Handle of an element to print as a branch: the element and everything under it. Use it when the default depth cuts a subtree off."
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
            its app without raising it, for fields that refuse set (newline presses Return). Nothing here clicks or drags: a control that ignores AX is reported \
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

    private func computerScreenshotTool() -> AITool {
        AITool(function: AIFunctionDefinition(
            name: "computer_screenshot",
            description: """
            Capture one whole monitor as a clean image, exactly as it is on screen, with the real cursor visible. \
            The text result gives the cursor tip as fractions of the monitor, plus how many monitors are connected. \
            Fractions are 0...1 on each axis, (0,0) at the top-left; they are what every tool takes. \
            Use the monitor parameter to look at a different monitor.
            """,
            parameters: AIToolParameters(
                properties: [
                    "monitor": AIToolProperty(
                        type: "integer",
                        description: "Zero-based monitor index. 0 = main display (default)."
                    )
                ],
                required: []
            )
        ))
    }

    private func computerMoveTool() -> AITool {
        AITool(function: AIFunctionDefinition(
            name: "computer_move_to",
            description: """
            Move the cursor to an absolute position on the screen. \
            x and y are fractions of the monitor from 0 to 1: 0.5 is the middle of that axis, \
            and the whole range is always valid whatever the screen size or image scale. \
            After moving, returns a fresh screenshot with the cursor at the new position and its fractions. \
            Use this to reach a distant target. For small corrections near the target, use computer_move_by.
            """,
            parameters: AIToolParameters(
                properties: [
                    "x": AIToolProperty(type: "number", description: "Horizontal position as a fraction 0...1 of the monitor width."),
                    "y": AIToolProperty(type: "number", description: "Vertical position as a fraction 0...1 of the monitor height."),
                    "monitor": AIToolProperty(
                        type: "integer",
                        description: "Zero-based monitor index. 0 = main display (default)."
                    ),
                    "delay": AIToolProperty(
                        type: "number",
                        description: "Seconds to wait after moving before taking the screenshot. Default: 0.3."
                    )
                ],
                required: ["x", "y"]
            )
        ))
    }

    private func computerMoveByTool() -> AITool {
        AITool(function: AIFunctionDefinition(
            name: "computer_move_by",
            description: """
            Nudge the cursor by a relative offset, in fractions of the monitor. \
            Positive dx moves right, negative dx moves left. Positive dy moves down, negative dy moves up. \
            0.01 is one percent of the width (height for dy) — the usual size of a fine correction. \
            Returns a fresh screenshot with the cursor at the new position and its fractions.
            """,
            parameters: AIToolParameters(
                properties: [
                    "dx": AIToolProperty(type: "number", description: "Horizontal offset as a fraction 0...1 of the monitor width. Positive = right."),
                    "dy": AIToolProperty(type: "number", description: "Vertical offset as a fraction 0...1 of the monitor height. Positive = down."),
                    "monitor": AIToolProperty(
                        type: "integer",
                        description: "Zero-based monitor index. 0 = main display (default)."
                    ),
                    "delay": AIToolProperty(
                        type: "number",
                        description: "Seconds to wait after moving before taking the screenshot. Default: 0.3."
                    )
                ],
                required: []
            )
        ))
    }

    private func computerClickTool() -> AITool {
        AITool(function: AIFunctionDefinition(
            name: "computer_click",
            description: """
            Click at the current cursor position. Move the cursor to the target first with computer_move_to or \
            computer_move_by, verify it sits on the target in the returned screenshot, then call computer_click. \
            Returns a screenshot taken after the click.
            """,
            parameters: AIToolParameters(
                properties: [
                    "button": AIToolProperty(
                        type: "string",
                        description: "Mouse button to use: 'left' (default), 'right', or 'middle'."
                    ),
                    "count": AIToolProperty(
                        type: "integer",
                        description: "Number of clicks: 1 for a single click (default), 2 for a double-click."
                    ),
                    "delay": AIToolProperty(
                        type: "number",
                        description: "Seconds to wait after the click before taking the screenshot. Default: 1.0. Use 3.0 or more when clicking a link or button that triggers navigation or a slow animation."
                    ),
                    "monitor": AIToolProperty(
                        type: "integer",
                        description: "Zero-based monitor index for the result screenshot. 0 = main display (default)."
                    )
                ],
                required: []
            )
        ))
    }

    private func computerScrollTool() -> AITool {
        AITool(function: AIFunctionDefinition(
            name: "computer_scroll",
            description: "Scroll at a position on a monitor. Pass x and y as fractions from 0 to 1 of that monitor's image (0.5, 0.5 is the centre); no aim is needed. Positive dy scrolls down, positive dx scrolls right. Returns a clean screenshot of the monitor taken after the action.",
            parameters: AIToolParameters(
                properties: [
                    "x": AIToolProperty(type: "number", description: "Horizontal position of the scroll target as a fraction 0...1 of the monitor image."),
                    "y": AIToolProperty(type: "number", description: "Vertical position of the scroll target as a fraction 0...1 of the monitor image."),
                    "dx": AIToolProperty(
                        type: "number",
                        description: "Horizontal scroll amount in ticks. Negative = left, positive = right. One screen-width ≈ 15–20 ticks."
                    ),
                    "dy": AIToolProperty(
                        type: "number",
                        description: "Vertical scroll amount in ticks. Negative = up, positive = down. One screen-height ≈ 15–20 ticks."
                    ),
                    "delay": AIToolProperty(
                        type: "number",
                        description: "Seconds to wait after scrolling before taking the screenshot. Default: 1.0."
                    ),
                    "monitor": AIToolProperty(
                        type: "integer",
                        description: "Zero-based monitor index. 0 = main display (default)."
                    )
                ],
                required: ["x", "y"]
            )
        ))
    }

    private func computerTypeTool() -> AITool {
        AITool(function: AIFunctionDefinition(
            name: "computer_type",
            description: """
            Move the cursor to an input field with computer_move_to, then call this tool to click it and paste text. \
            The clipboard is saved and restored around the paste. Returns a screenshot after typing.
            """,
            parameters: AIToolParameters(
                properties: [
                    "text": AIToolProperty(type: "string", description: "The text to enter. Supports Unicode."),
                    "submit": AIToolProperty(
                        type: "boolean",
                        description: "If true — press Return after typing. Useful for search fields and single-line forms. Default: false."
                    ),
                    "delay": AIToolProperty(
                        type: "number",
                        description: "Seconds to wait after typing (and submitting, if submit=true) before taking the screenshot. Default: 1.0. Use 3.0 when submit triggers navigation."
                    ),
                    "monitor": AIToolProperty(
                        type: "integer",
                        description: "Zero-based monitor index for the result screenshot. 0 = main display (default)."
                    )
                ],
                required: ["text"]
            )
        ))
    }
}
