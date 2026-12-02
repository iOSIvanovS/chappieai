// ComputerUseScreenTool.swift
// ChappieCore
//
// WHY THIS FILE:
// computer_screen answers for the whole desktop: one picture of a display, the accessibility
// directory of the Dock and of the frontmost app's menu bar, and every running app with its window
// count. It exists because not everything on a Mac is a window — the Dock, the menu bar, an open
// menu and a notification banner are drawn over the windows and belong to none of them, so the
// window tools cannot reach them while this one can.
//
// The picture goes through ImageDownscaler like every other picture the model sees and travels as an
// ordinary tool result, so it sits in the normal prompt cache next to the text that explains it. The
// directory addresses elements by handle and carries no coordinates: acting is addressed by identity
// (computer_screen_act), so nothing here depends on where a pixel ended up.
//
// Measured on this machine (2026-12-01): the Dock is an AXApplication whose only child is an AXList
// of AXDockItem rows, each declaring press/menu/expose and carrying AXIsApplicationRunning; the menu
// bar is reachable through kAXMenuBarAttribute of the frontmost app, and a menu that is NOT open
// still lists all its items with an empty 0×0 frame — which is why the walk drops closed menus
// instead of printing items that cannot be pressed.

import Foundation
import CoreGraphics
import ImageIO
import AppKit
import ApplicationServices

/// One desktop walk, built off the main actor and read on it.
struct DesktopWalk: @unchecked Sendable {
    var dock: SkeletonOutcome?
    var menu: SkeletonOutcome?
    var menuOwner = ""
    var notes: [String] = []
}

extension ToolExecutionService {

    /// Long side of a whole-display picture. Same encoder as view_image with a smaller cap: the
    /// overview is read for layout, and text on it is a bonus.
    static let desktopPictureLongSide = 1440

    /// Nodes the two desktop roots share. Measured: the Dock holds ~20 items and an open menu a
    /// handful more, so this is generous for the desktop and nowhere near a window's tree.
    static let desktopNodeBudget = 150

    // MARK: - computer_screen

    static func computerScreen(argsData: Data) async -> String {
        struct Args: Decodable {
            var monitor: FlexInt?
            /// Whose menu bar to read. Omitted: the frontmost app — which is Chappie while the model
            /// works, so this argument is how any other app's menus are reached at all.
            var app: String?
        }
        let args = (try? JSONDecoder().decode(Args.self, from: argsData)) ?? Args()
        return await screenLook(monitor: args.monitor?.value ?? 0, app: args.app, verdict: nil,
                                unchangedFrom: nil)
    }

    /// The answer of computer_screen, and of computer_screen_act: same picture, same directory, with
    /// the action's verdict on top. Built in one place so an action's reply cannot drift from a look's.
    static func screenLook(monitor: Int, app: String? = nil, verdict: String?,
                           unchangedFrom: String?) async -> String {
        let displays: [(id: CGDirectDisplayID, bounds: CGRect)] = await MainActor.run {
            NSScreen.screens.map { screen in
                let id = Self.displayID(of: screen)
                return (id, CGDisplayBounds(id))
            }
        }
        guard monitor >= 0, monitor < displays.count else {
            return "❌ computer_screen: monitor \(monitor) is not connected. Connected monitors: "
                + "\(displays.count), indexes 0...\(max(0, displays.count - 1))."
        }
        let display = displays[monitor]
        DesktopContext.shared.remember(monitor: monitor, app: app)
        let dockPID: pid_t? = await MainActor.run {
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
                .first?.processIdentifier
        }

        // Capture, the window list and the two AX walks do not depend on each other but are serialised
        // here: a screen answer is one coherent moment, not four shots taken at different times.
        var pictureNote = ""
        var uri: String?
        var pictureSize = ""
        do {
            let captured = try await ComputerCapture.display(display.id, includeCursor: true)
            if captured.isBlank {
                pictureNote = "the capture came back empty: this display has no drawable surface right now."
            } else if let unchangedFrom, PictureFingerprint.of(captured.image) == unchangedFrom {
                pictureNote = ActVerdict.unchangedPicture
            } else if let prepared = ImageDownscaler.prepare(captured.image,
                                                             longSide: desktopPictureLongSide) {
                uri = "data:\(prepared.mimeType);base64,\(prepared.data.base64EncodedString())"
                pictureSize = Self.pixelSizeText(of: prepared.data) ?? ""
            } else {
                pictureNote = "the capture could not be encoded, so no picture is attached."
            }
        } catch {
            pictureNote = error.localizedDescription
        }

        let windows = try? await ComputerWindows.listed()
        let apps = await ComputerRunningApps.current(windows: windows)

        // Whose menu bar. A named app beats the frontmost one, because the frontmost app is Chappie
        // itself for as long as the model is the one working. A name that matches nothing is said out
        // loud instead of quietly falling back: a reply about the wrong app reads like a fact.
        var menuTarget: (pid: pid_t, name: String)?
        var menuEmpty = "nothing readable — the app may draw its own menu bar."
        if let app {
            if let match = ComputerRunningApps.pick(app, from: apps) {
                menuTarget = (match.pid, match.name)
            } else {
                menuEmpty = "no running app matches \"\(app)\", so no menu bar was read. "
                    + "Pass app: with one of the names from the app list above."
            }
        } else if let front = apps.first(where: { $0.isFrontmost }) {
            menuTarget = (front.pid, front.name)
        }

        let accessibility = AXIsProcessTrusted()
        // A process cannot read its OWN menu bar off the main thread: the bar element comes back
        // happily, but asking it for children answers kAXErrorFailure (-25200) — which reads exactly
        // like an app with no menu items. Measured 2026-12-01: same bar, main thread 3 of 3 items,
        // background thread -25200. Every other root is another process and is unaffected, so only
        // the self case moves to the main actor, where it works.
        let menuPID = menuTarget.map(\.pid)
        let menuName = menuTarget?.name
        let bounds = display.bounds
        let menuIsSelf = menuPID == getpid()
        let walk = await Task.detached(priority: .userInitiated) {
            let menuApp: (pid: pid_t, name: String)? = menuIsSelf
                ? nil
                : menuPID.flatMap { pid in menuName.map { (pid, $0) } }
            return Self.walkDesktop(dockPID: dockPID, menuApp: menuApp, display: bounds,
                                    accessibility: accessibility)
        }.value
        var desktop = walk
        // True when the own bar came back as a root with no items. That is a refused query or an
        // exhausted budget, not an app without menus, and the reply must say so.
        var ownWalkFailed = false
        if menuIsSelf, accessibility, let menuName {
            let looked = await MainActor.run {
                Self.walkOwnMenuBar(onto: walk, name: menuName, display: bounds)
            }
            desktop = looked
            ownWalkFailed = looked.menu != nil && looked.menuOwner.isEmpty
        }

        let text = desktopReport(
            monitor: monitor, monitorCount: displays.count, display: display.bounds,
            pictureSize: pictureSize, pictureNote: pictureNote,
            accessibility: accessibility, screenRecording: CGPreflightScreenCaptureAccess(),
            apps: apps, windowsReadable: windows != nil, menuEmpty: menuEmpty,
            ownWalkFailed: ownWalkFailed,
            walk: desktop, verdict: verdict
        )

        guard let uri else { return text }
        return ToolImageResult(
            text: text,
            images: [.init(label: "Monitor \(monitor) of \(displays.count).", dataURI: uri)]
        ).encoded()
    }

    // MARK: - The AX walk

    /// Walks the Dock and the menu bar of the frontmost app. Off the main actor: every attribute read
    /// is a cross-process call, and a busy app answers one slowly.
    static func walkDesktop(dockPID: pid_t?, menuApp: (pid: pid_t, name: String)?,
                            display: CGRect, accessibility: Bool) -> DesktopWalk {
        var result = DesktopWalk()
        guard accessibility else {
            result.notes.append(
                "Accessibility permission is not granted, so there is no directory of the Dock or the "
                + "menu bar. Grant it in System Settings → Privacy & Security → Accessibility, then call "
                + "computer_screen again. The picture and the app list below are still real."
            )
            return result
        }
        let perRoot = max(20, desktopNodeBudget / 2)
        let limits = SkeletonLimits.within(seconds: 12, budget: perRoot)

        if let dockPID {
            let app = AXUIElementCreateApplication(dockPID)
            AXRead.limitMessaging(of: app)
            // The Dock's application element is not laid out (0×0); its item list is the child AXList.
            // Walking the application itself reaches a full-screen transparent backdrop instead.
            let list = (AXRead.elements(app, kAXChildrenAttribute) ?? [])
                .first { AXRead.string($0, kAXRoleAttribute) == kAXListRole }
            result.dock = skeleton(root: list ?? app, scope: .desktop, clip: display,
                                   display: display, limits: limits)
        } else {
            result.notes.append("The Dock is not running, so there are no Dock handles.")
        }

        if let menuApp {
            let app = AXUIElementCreateApplication(menuApp.pid)
            AXRead.limitMessaging(of: app)
            if let bar = AXRead.element(app, kAXMenuBarAttribute) {
                result.menu = skeleton(root: bar, scope: .desktop, clip: display,
                                       display: display, limits: limits)
                result.menuOwner = menuApp.name
            } else {
                result.notes.append("\(menuApp.name) exposes no menu bar — it may draw its own.")
            }
        }

        let entries = (result.dock?.entries ?? []) + (result.menu?.entries ?? [])
        HandleRegistry.shared.publish(.desktop, entries: entries)
        return result
    }

    /// The app's own menu bar, walked where macOS allows it: the main thread.
    ///
    /// Not a preference: the AX server refuses its own client's background query with
    /// kAXErrorFailure, and the bar element is returned either way, so a caller that ignores which
    /// thread it is on gets a bar with no items and no error to report. The same rule covers every
    /// own-process root — reading one's own WINDOWS in the background does not fail quietly, it
    /// raises NSWindow geometry off the main thread and takes the app down (2026-12-01).
    ///
    /// Returns the walk untouched when the bar yields only its root: `menuOwner` stays empty, which
    /// is how the reply knows the bar was refused rather than missing.
    static func walkOwnMenuBar(onto walked: DesktopWalk, name: String, display: CGRect) -> DesktopWalk {
        var result = walked
        let app = AXUIElementCreateApplication(getpid())
        AXRead.limitMessaging(of: app)
        guard let bar = AXRead.element(app, kAXMenuBarAttribute) else {
            result.notes.append("\(name) exposes no menu bar — it may draw its own.")
            return result
        }
        let limits = SkeletonLimits.within(seconds: 12, budget: max(20, desktopNodeBudget / 2))
        let outcome = skeleton(root: bar, scope: .desktop, clip: display,
                               display: display, limits: limits)
        if outcome.nodes.count <= 1 {
            // Root only. Printing a bare "menubar" line would read as a menu with no items, which is
            // a lie about a bar that plainly has seven; the note is the honest version.
            result.notes.append(emptyOwnMenuNote(name))
            return result
        }
        result.menu = outcome
        result.menuOwner = name
        let entries = (result.dock?.entries ?? []) + (result.menu?.entries ?? [])
        HandleRegistry.shared.publish(.desktop, entries: entries)
        return result
    }

    /// What the reply says when the app's own bar yields only its root.
    static func emptyOwnMenuNote(_ name: String) -> String {
        "The menu bar of \(name) returned no items, so no handles for it are printed. Pass "
            + "app: with another application's name to read that app's menus, or use the picture."
    }

    // MARK: - The text

    /// Whole answer text. Pure: same inputs, same words — which is what the tests pin down.
    static func desktopReport(
        monitor: Int, monitorCount: Int, display: CGRect,
        pictureSize: String, pictureNote: String,
        accessibility: Bool, screenRecording: Bool,
        apps: [RunningApp], windowsReadable: Bool,
        menuEmpty: String = "nothing readable — the app may draw its own menu bar.",
        ownWalkFailed: Bool = false,
        walk: DesktopWalk, verdict: String?
    ) -> String {
        var blocks: [String] = []
        if let verdict, !verdict.isEmpty { blocks.append(verdict) }
        blocks.append(header(monitor: monitor, monitorCount: monitorCount, display: display,
                             pictureSize: pictureSize, accessibility: accessibility,
                             screenRecording: screenRecording))
        if !pictureNote.isEmpty { blocks.append("Picture: " + pictureNote) }
        blocks.append(ComputerRunningApps.format(apps)
            + (windowsReadable ? ""
                : "\n  (window counts unavailable: Screen Recording permission is not granted)"))
        blocks.append(section(
            "Dock", walk.dock?.nodes ?? [],
            empty: "no Dock items are on screen — the Dock is probably set to hide itself, and an AX "
                + "press cannot reveal it, because only a real pointer move does that."
        ))
        blocks.append(section(
            "Menu bar of " + (walk.menuOwner.isEmpty ? "the frontmost app" : walk.menuOwner),
            walk.menu?.nodes ?? [],
            empty: ownWalkFailed ? emptyOwnMenuNote("this app") : menuEmpty
        ))
        if ownWalkFailed {
            blocks.append(
                "The app's own menu bar can only be read on the main thread, and this walk came "
                + "back with no items — so the bar could not be read from inside the app. Its items "
                + "do exist: pass app: with another running app's name to read that app's menus."
            )
        }
        blocks.append(contentsOf: walk.notes)
        blocks.append(guidance)
        return blocks.joined(separator: "\n\n")
    }

    static func header(monitor: Int, monitorCount: Int, display: CGRect,
                       pictureSize: String, accessibility: Bool, screenRecording: Bool) -> String {
        var line = "Monitor \(monitor) of \(monitorCount) (indexes 0...\(max(0, monitorCount - 1))). "
            + "Screen \(Int(display.width.rounded()))×\(Int(display.height.rounded())) pt"
        if !pictureSize.isEmpty { line += ", picture \(pictureSize) px" }
        line += "."
        line += "\nAccessibility: " + (accessibility ? "granted" : "NOT granted")
        line += ". Screen Recording: " + (screenRecording ? "granted" : "NOT granted") + "."
        return line
    }

    /// One directory section under its own title. An empty section says why it is empty rather than
    /// leaving a heading with nothing under it.
    static func section(_ title: String, _ nodes: [DirectoryNode], empty: String) -> String {
        guard !nodes.isEmpty else { return "\(title): \(empty)" }
        let body = nodes.map { "  " + ComputerUseDirectory.line(for: $0) }
        return "\(title) — \(nodes.count) line" + (nodes.count == 1 ? "" : "s") + ":\n"
            + body.joined(separator: "\n")
    }

    static let guidance = """
        Each line: handle, role, "label", state, then the AX actions the element declares. Act by \
        handle with computer_screen_act(handle, action), which answers with this same view. \
        `dock` is one Dock icon per line: "running" means the app is up and a press raises its \
        window, "not running" means a press launches it. `menubaritem` opens its menu when pressed; \
        the items of a closed menu are not printed at all, so press the menubar item and look again. \
        For the inside of one window use computer_window — its handles are a separate set.
        """

    // MARK: - Pixel size of the encoded picture

    /// `1440×941` for the JPEG in `data`, or nil. Reads the header only: the image is not decoded.
    static func pixelSizeText(of data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return "\(width)×\(height)"
    }
}
