// ComputerUseWindowTool.swift
// ChappieCore
//
// WHY THIS FILE:
// computer_window answers for one window: a picture of it and the accessibility directory of its
// contents. A window — not an app — is the unit of work, because one Xcode process owns three project
// windows and one Device Hub several simulators, so "the app" does not name a picture. Every answer
// therefore names the window it describes and lists its siblings, and the handle scope is the window
// id: a handle from one window cannot be spent on another.
//
// Nothing here needs the window to be frontmost or uncovered. ScreenCaptureKit draws a window by its
// id whatever is on top of it, and the AX tree is read out of process, so a covered window answers
// exactly like a visible one. Acting on the handles is computer_window_act (step 5b), which answers
// with this same view.
//
// Measured on this machine (2026-12-01): a window capture takes 15-93 ms regardless of size; a
// full-screen Xcode window encodes to ~2260 tokens at 1440 px and ~4360 at 2000; a window that is not
// on screen still captures with real content; the walk of an Xcode window is 334-416 nodes in
// 132-195 ms, while Chrome's window exposes 73 nodes because Chromium keeps its content out of AX.
//
// The own-process rule applies here as everywhere: a window of THIS app must be walked on the main
// actor. Reading own windows in the background raises an uncatchable Objective-C exception about
// NSWindow geometry and takes the app down (measured 2026-12-01), so the branch is not optional.

import Foundation
import CoreGraphics
import AppKit
import ApplicationServices

extension ToolExecutionService {

    /// Long side of a window picture. 1440 keeps a full-screen window at ~2260 tokens; 2000 would be
    /// ~4360 for no extra legibility, since the directory carries the precision and the picture the
    /// layout.
    static let windowPictureLongSide = 1440

    /// Lines one window walk may print. Measured: an Xcode window holds 334-416 nodes, so this is
    /// about a third of it — and a fifth of the tokens the same window costs as a picture.
    static let windowNodeBudget = 150

    /// A walk asked to expand one branch sees the whole tree, because `parent` is resolved against
    /// what was walked: a budget that cut the branch off would report the handle as missing.
    static let windowDeepBudget = 420

    static let windowWalkSeconds: TimeInterval = 20

    /// Own window: the walk blocks the interface it is describing, so it gets a short leash.
    static let ownWindowWalkSeconds: TimeInterval = 4

    // MARK: - computer_window

    static func computerWindow(argsData: Data) async -> String {
        struct Args: Decodable {
            var window: FlexInt?
            var app: String?
            // Read as text, not as FlexInt: the directory prints "e108" and that is the form the
            // model copies. A strict number here would throw, and a failed decode drops EVERY
            // argument — including `window` — so the call would silently answer for the frontmost
            // window instead of the one asked for (measured 2026-12-02).
            var parent: FlexString?
            var filter: String?
            var limit: FlexInt?
        }
        let args = (try? JSONDecoder().decode(Args.self, from: argsData)) ?? Args()

        // An unparsable parent is refused, never ignored: falling back to the whole tree would
        // answer a question nobody asked, and the answer would look plausible.
        let parentArgument = Self.parentArgument(args.parent?.value)
        if case .invalid(let raw) = parentArgument {
            return "❌ computer_window: parent \"\(raw)\" is not a handle. Pass a handle as the "
                + "directory prints it, e.g. parent: e108 or parent: 108."
        }
        return await windowLook(
            windowID: args.window.map { CGWindowID($0.value) },
            app: args.app,
            parent: parentArgument.handle,
            filter: args.filter,
            limit: max(20, args.limit?.value ?? 200),
            verdict: nil,
            unchangedFrom: nil
        )
    }

    /// The answer of computer_window, and of computer_window_act: same picture, same directory, with
    /// the action's verdict on top. One builder, so an action's reply cannot drift from a look's.
    ///
    /// `unchangedFrom` is the fingerprint of the picture taken before an action: when the new capture
    /// matches it, the picture is not sent again and the answer says so.
    static func windowLook(windowID: CGWindowID?, app: String?, parent: Int?,
                           filter: String?, limit: Int, verdict: String?,
                           unchangedFrom: String?) async -> String {
        let listed: [ComputerWindow]
        do {
            listed = try await ComputerWindows.listed()
        } catch {
            return "❌ computer_window: the window list needs Screen Recording permission. "
                + error.localizedDescription
        }

        let frontmost: pid_t? = await MainActor.run {
            NSWorkspace.shared.frontmostApplication?.processIdentifier
        }
        let chosen: ComputerWindow
        do {
            chosen = try ComputerWindows.pick(windowID: windowID, app: app,
                                              from: listed, frontmost: frontmost)
        } catch {
            let available = listed.map { "  " + ComputerWindows.line($0) }.joined(separator: "\n")
            // The action already happened when a verdict exists, and a closed window is its likely
            // consequence: say what was done before saying the window is gone.
            let lead = (verdict?.isEmpty == false) ? verdict! + "\n\n" : ""
            return lead + "❌ computer_window: " + error.localizedDescription
                + "\n\nWindows open right now:\n" + available
        }

        let scope = HandleScope.window(chosen.id)

        var pictureNote = ""
        var uri: String?
        var pictureSize = ""
        do {
            let captured = try await ComputerCapture.window(chosen.id)
            if captured.isBlank {
                pictureNote = "the window has no drawable surface right now — it is probably "
                    + "minimised or fully hidden. Its AX directory below is still real."
            } else if let unchangedFrom, PictureFingerprint.of(captured.image) == unchangedFrom {
                pictureNote = ActVerdict.unchangedPicture
            } else if let prepared = ImageDownscaler.prepare(captured.image,
                                                            longSide: windowPictureLongSide) {
                uri = "data:\(prepared.mimeType);base64,\(prepared.data.base64EncodedString())"
                pictureSize = Self.pixelSizeText(of: prepared.data) ?? ""
            } else {
                pictureNote = "the capture could not be encoded, so no picture is attached."
            }
        } catch {
            pictureNote = error.localizedDescription
        }

        let accessibility = AXIsProcessTrusted()
        let display = displayBounds(containing: chosen.frame)
        var outcome: SkeletonOutcome?
        var notes: [String] = []
        var branchNote = ""

        // `parent` is resolved against the registry, not against the nodes of this read: the number
        // the model is holding came from an earlier answer, and the whole point of identity-keyed
        // handles is that it still means the same element now. A number that was never issued, or
        // that belongs to another window, is refused with the tool that owns it.
        var branch: (handle: Int, element: AXUIElement)?
        if let parent {
            switch HandleRegistry.shared.resolve(parent, in: scope) {
            case .found(let entry):
                if let element = entry.element { branch = (parent, element) }
            case .noDirectory, .unknown, .otherScope:
                branchNote = HandleRefusal.message(
                    handle: parent, scope: scope,
                    lookup: HandleRegistry.shared.resolve(parent, in: scope))
            }
        }

        if accessibility, branchNote.isEmpty {
            let budget = parent == nil ? windowNodeBudget : windowDeepBudget
            let result: WindowWalk
            if chosen.pid == getpid() {
                // Own process: main actor, short leash. See the header comment — this is the branch
                // that keeps the app alive.
                result = await MainActor.run {
                    walkWindow(chosen, display: display, budget: budget,
                               seconds: ownWindowWalkSeconds, rootingAt: branch)
                }
            } else {
                // Every attribute read is a cross-process call, and a busy app answers slowly.
                result = await Task.detached(priority: .userInitiated) {
                    walkWindow(chosen, display: display, budget: budget,
                               seconds: windowWalkSeconds, rootingAt: branch)
                }.value
            }
            switch result {
            case .walked(let walked):
                outcome = walked
                if walked.partial {
                    notes.append("The walk hit its deadline and stopped early, so controls may be "
                        + "missing. Ask again, or narrow with filter.")
                }
            case .noWindow:
                notes.append("This window exposes no AX window element, so there is no directory. "
                    + "The picture is real; the contents are not readable through accessibility.")
            case .gone(let stale):
                branchNote = HandleRefusal.gone(handle: stale)
            }
        } else if !accessibility {
            notes.append("Accessibility permission is not granted, so there is no directory of this "
                + "window. Grant it in System Settings → Privacy & Security → Accessibility, then "
                + "call computer_window again. The picture below is still real.")
        }

        let nodes = outcome?.nodes ?? []
        HandleRegistry.shared.publish(scope, entries: outcome?.entries ?? [])

        // Which part of the tree to print. A branch walk is already rooted at the element, so its
        // nodes ARE the branch; filter still narrows inside it.
        var shown = nodes
        var extraNote = branchNote
        if extraNote.isEmpty, parent != nil {
            if let filter, !filter.trimmingCharacters(in: .whitespaces).isEmpty {
                shown = ComputerUseDirectory.matching(nodes, query: filter)
            }
        } else if extraNote.isEmpty, let filter, !filter.trimmingCharacters(in: .whitespaces).isEmpty {
            shown = ComputerUseDirectory.matching(nodes, query: filter)
            if shown.isEmpty {
                extraNote = "Nothing in this window matches \"\(filter)\". The whole directory is "
                    + "in the last answer for this window; call again without filter to see it."
            }
        }
        // A refusal explains itself; the empty-directory sentence underneath would say "no children",
        // which is a different thing and would be wrong.
        if !extraNote.isEmpty { shown = [] }

        let text = windowReport(
            window: chosen, siblingList: ComputerWindows.siblings(of: chosen, in: listed),
            pictureSize: pictureSize, pictureNote: pictureNote,
            accessibility: accessibility, screenRecording: CGPreflightScreenCaptureAccess(),
            nodes: shown, hidden: outcome?.hidden ?? 0, limit: limit,
            extraNote: extraNote, notes: notes, verdict: verdict
        )

        guard let uri else { return text }
        return ToolImageResult(
            text: text,
            images: [.init(label: "Window \(chosen.id) — \(chosen.appName).", dataURI: uri)]
        ).encoded()
    }

    // MARK: - The AX walk

    /// What one window walk produced. The three outcomes are told apart because the model must not
    /// confuse "this app has no AX window", "this element is gone" and "the tree is empty".
    enum WindowWalk {
        case walked(SkeletonOutcome)
        case noWindow
        case gone(Int)
    }

    /// The AX window element that belongs to `window`, walked — or the branch under `rootingAt` when
    /// the model asked for one.
    ///
    /// Accessibility has no window number, so an SCWindow is matched to an AX window by title. The
    /// answer still names the SCWindow it captured, so a mismatch shows up in the reply instead of
    /// hiding: the directory would describe a sibling and the header would not agree with it.
    static func walkWindow(_ window: ComputerWindow, display: CGRect,
                           budget: Int, seconds: TimeInterval,
                           rootingAt: (handle: Int, element: AXUIElement)?) -> WindowWalk {
        let app = AXUIElementCreateApplication(window.pid)
        AXRead.limitMessaging(of: app)
        let axWindows = AXRead.elements(app, kAXWindowsAttribute) ?? []
        let titles = axWindows.map { AXRead.string($0, kAXTitleAttribute) ?? "" }
        guard let index = matchWindowIndex(title: window.title, among: titles) else { return .noWindow }
        let limits = SkeletonLimits.within(seconds: seconds, budget: budget)

        if let rootingAt {
            guard let root = branchRoot(for: rootingAt.element) else {
                return .gone(rootingAt.handle)
            }
            return .walked(skeleton(root: root, scope: .window(window.id), clip: window.frame,
                                    display: display, limits: limits))
        }
        return .walked(skeleton(root: axWindows[index], scope: .window(window.id),
                                clip: window.frame, display: display, limits: limits))
    }

    /// What the `parent` argument asked for.
    ///
    /// The distinction matters twice over: a handle printed as "e108" must resolve (the model copies
    /// what it read), and text that is not a handle must be refused rather than read as "no parent",
    /// which would quietly answer for the whole window.
    enum ParentArgument: Equatable {
        case none
        case branch(Int)
        case invalid(String)

        var handle: Int? {
            if case .branch(let number) = self { return number }
            return nil
        }
    }

    /// Parses `parent` as the model writes it: "e108", "E108", "108", 108, or absent. 0 means the
    /// whole tree, which is the same as absent.
    static func parentArgument(_ raw: String?) -> ParentArgument {
        guard let raw, !raw.trimmingCharacters(in: .whitespaces).isEmpty else { return .none }
        // The number parser rejects 0 (handles start at 1), so the "whole tree" spelling is caught
        // here, before it could be reported as nonsense.
        if raw.trimmingCharacters(in: .whitespaces).lowercased() == "e0" { return .none }
        if Int(raw.trimmingCharacters(in: .whitespaces)) == 0 { return .none }
        guard let number = HandleParser.number(raw) else { return .invalid(raw) }
        return .branch(number)
    }

    /// Which AX window is the captured one, by title. Pure, so the rule is testable without windows.
    ///
    /// Order: exact title, then a prefix in either direction (web content and documents report
    /// suffixed titles such as "Intro — 12/12"), then the first window. A window with no title falls
    /// to the first one too — there is nothing to match on, and saying so is the caller's job.
    static func matchWindowIndex(title: String, among titles: [String]) -> Int? {
        guard !titles.isEmpty else { return nil }
        let wanted = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return 0 }
        if let exact = titles.firstIndex(of: wanted) { return exact }
        if let prefixed = titles.firstIndex(where: { candidate in
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            return trimmed.hasPrefix(wanted) || wanted.hasPrefix(trimmed)
        }) {
            return prefixed
        }
        return 0
    }

    /// Bounds of the display that holds most of `frame`, in the top-left origin space that
    /// ScreenCaptureKit and the AX tree both use. `NSScreen.frame` is flipped, so it is not used here.
    static func displayBounds(containing frame: CGRect) -> CGRect {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let screens = ids.map { (id: $0, bounds: CGDisplayBounds($0)) }
        return screens.max { overlapArea($0.bounds, frame) < overlapArea($1.bounds, frame) }?.bounds
            ?? CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    /// Area two rectangles share. A rectangle with no area shares nothing, which is what keeps a
    /// window that straddles two displays attached to the one holding most of it.
    static func overlapArea(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let width = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        let height = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        guard width > 0, height > 0 else { return 0 }
        return width * height
    }

    // MARK: - The text

    /// Whole answer text. Pure: same inputs, same words, which is what the tests pin down.
    static func windowReport(window: ComputerWindow, siblingList: String,
                             pictureSize: String, pictureNote: String,
                             accessibility: Bool, screenRecording: Bool,
                             nodes: [DirectoryNode], hidden: Int, limit: Int,
                             extraNote: String, notes: [String],
                             verdict: String?) -> String {
        var blocks: [String] = []
        if let verdict, !verdict.isEmpty { blocks.append(verdict) }
        blocks.append(windowHeader(window: window, pictureSize: pictureSize,
                                   accessibility: accessibility, screenRecording: screenRecording))
        if !siblingList.isEmpty { blocks.append(siblingList) }
        if !pictureNote.isEmpty { blocks.append("Picture: " + pictureNote) }

        // The header is already a block of its own above, so format() gets an empty one and only its
        // body is kept — trimmed rather than sliced, so a change in how it joins cannot break this.
        // An empty directory is only printed when nothing else explains it: "no children" and "that
        // handle is gone" are different answers and must not share a sentence.
        if !nodes.isEmpty || extraNote.isEmpty {
            let directory = ComputerUseDirectory.format(nodes, header: "", limit: limit)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !directory.isEmpty { blocks.append(directory) }
        }
        let shape = ComputerUseDirectory.shape(nodes)
        if !extraNote.isEmpty { blocks.append(extraNote) }
        if hidden > 0 {
            blocks.append("\(hidden) more element(s) are in the tree but not printed: scrolled away, "
                + "collapsed, outside the window, or past the node budget. Ask for a branch with "
                + "parent: <handle> to see one.")
        }
        if shape.deepest > 0 {
            blocks.append("The directory runs \(shape.lines) line(s), \(shape.deepest) level(s) deep.")
        }
        blocks.append(contentsOf: notes)
        blocks.append(guidance)
        return blocks.joined(separator: "\n\n")
    }

    static func windowHeader(window: ComputerWindow, pictureSize: String,
                             accessibility: Bool, screenRecording: Bool) -> String {
        let title = window.title.isEmpty ? "(untitled)" : "\"\(AXText.oneLine(window.title, limit: 70))\""
        var line = "Window id=\(window.id) — \(window.appName) — \(title) — \(window.sizeText) pt"
        if !pictureSize.isEmpty { line += ", picture \(pictureSize) px" }
        line += window.isOnScreen ? "." : ", not on screen (still captured)."
        line += "\nAccessibility: " + (accessibility ? "granted" : "NOT granted")
        line += ". Screen Recording: " + (screenRecording ? "granted" : "NOT granted") + "."
        return line
    }

    static let windowGuidance = """
        Each line: handle, role, "label", state, then the AX actions the element declares. Act by \
        handle with computer_window_act(handle, action, value), which answers with this same view. \
        A handle names the element itself, so it keeps its number when the window is read again: \
        e173 from an earlier answer still means the same element. `parent` walks one branch from \
        that element, `filter` narrows by text; neither is needed for the ordinary case. Handles \
        belong to this window: one from another window is refused by name. For the Dock and the \
        menu bar use computer_screen — they are not inside any window.
        """
}
