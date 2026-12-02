# Chappie — Computer Use Architecture

Sub-architecture of `ChappieCore`. Parent: [architecture-core.md](architecture-core.md).
UI surface (the thread toggle and the permission hints): [Chappie/architecture-app.md](../Chappie/architecture-app.md).
Overall project map: [architecture-overview.md](../architecture-overview.md).

This file covers the `computer_*` tool family: what the model is allowed to see of the screen, how it
names a target, and how a target becomes an action. It is the reference the code is written against,
so the sections below describe the TARGET state and mark what already exists.

---

## 1. Scope

Four tools, two scopes, one interaction loop: each scope has a pair of one tool that looks and one
tool that acts, and the acting tool answers exactly like the looking tool.

| Scope | Look | Act |
|---|---|---|
| the whole display | `computer_screen(monitor = 0)` — picture, AX directory of the Dock and the menu bar, running apps, monitor count | `computer_screen_act(handle, action?, value?)` — one action, then the same answer as `computer_screen` |
| one window | `computer_window(window?, app?, parent?, filter?, limit?)` — picture + AX skeleton with handles | `computer_window_act(handle, action?, value?)` — one action, 3 s, then the same answer as `computer_window` |

Neither pair leaks into the other: a handle carries its scope, and sending a desktop handle to
`computer_window_act` is refused with the name of the tool that owns it, never executed against a
window that happens to be on top.

Everything the model does goes through an element it can name from a directory. It never receives a
coordinate, never places a cursor, and never needs the target window to be in front.

---

## 2. Decisions (and the measurement behind each)

### 2.1 AX only. The cursor is not a tool.

The mouse path was removed from the model's vocabulary after six days of real use. Two failures are
structural, not tuning problems:

- A fraction of the monitor read off a picture is not the point the click lands on once anything
  scrolls, resizes or re-lays out between the screenshot and the click.
- Chromium-apps track hover only from real `mouseMoved` events, while `CGWarpMouseCursorPosition`
  emits none, so a synthetic click at a freshly warped position is routed to the stale hovered element.

An AX action addresses an element by identity, so neither failure exists. Mouse code stays in the
tree behind a disabled switch for one release ("build before demolish"), and is deleted in step 8.

### 2.2 A handle addresses an element; a label only describes it.

The directory prints `e17`, a role, and a short label. Actions take the handle.

This replaces `role:name`, and it retires three pieces of code that existed only because a label had
to match exactly: the 42-character truncation in `AXText.oneLine`, the trailing-ellipsis strip in
`AXTargetResolver.stripTrailingEllipsis`, and `#n` disambiguation. They are not deleted now — they
still serve the old tools — but nothing new depends on them.

A handle is tied to the ELEMENT, not to one reading of the tree: the registry keys elements by
`CFEqual`/`CFHash`, so reading the same window again — with `filter`, or from a `parent` branch —
hands out the same numbers. `e173` from an earlier answer still means that element. A handle carries
the window id it came from, so it can never silently address an element of another window.

Reading a window MERGES into its scope instead of replacing it: dropping the earlier entries would
break every follow-up action the model plans between two replies. An entry whose element has died is
dropped when someone tries it, and the refusal distinguishes "the element is gone" from "this element
has no children" — see §2.11. A scope keeps at most 4000 entries; past that, the oldest numbers not
seen in the latest read go first.

### 2.3 The tree is a skeleton, not a dump.

Xcode's window carries thousands of nodes. Printing all of them costs more than the picture and
reads worse. `computer_window` therefore prints the window, its main areas, and their children down to a
depth budget, and exposes `parent` (expand one subtree), `filter` (substring over role and label) and
`limit`.

Budgets are hard: a node budget for the walk, a depth cap, and the existing 240 s `axWalk` deadline
(`ToolDeadlines`). Past the deadline the directory is returned marked `partial` instead of hanging —
a hung target app hangs the walk, because every attribute is a cross-process call.

### 2.4 No coordinates in the directory.

The old lines carried `c=0.1234,0.5678` and a point size, about 8–12 tokens each. With handles they
are pure noise and an invitation to recompute a number that was exact to begin with. Both are gone;
`MonitorMapping` has no remaining caller and goes with them.

### 2.5 One image path: `ImageDownscaler`.

`ImageDownscaler` is documented as the one place where an image becomes something sent to a model:
2000 px long side, JPEG 0.85, cached by file date. The current computer-use capture has its own path
(1440 px, JPEG 0.7, its own renderer) because 1440 px was chosen to keep pixel arithmetic stable —
arithmetic that no longer exists. New tools are born on `ImageDownscaler`; the 1440 cap survives only
for the whole-monitor overview, where it buys nothing to be larger.

Cost, measured 2026-12-01: providers bill roughly `width × height / 750`, and that held for a real
capture — a full-screen Xcode window is ~2260 tokens at 1440 px and ~4360 at 2000 px. So the window
cap is **1440**: a UI picture buys nothing above that, and the difference per screenshot is 2100
tokens times every picture in a pass.

### 2.6 Pictures are ordinary tool results, and go through the normal cache.

The old design kept the live frame OUT of history: `ScreenFrame` rode beside the history, the client
appended it as the last message marked `isScreenFrame`, and the cache breakpoint went on the last
prefix block before it. That surgery existed for a measured reason — a mutating frame inside the
prefix was rewritten at 4–14k tokens per step on a gateway that only caches prefixes. **Deleted in
step 8 (2026-12-02).**

With a compressed capture that cost disappears: ten 1400-token pictures in one pass read back at 0.1×
and never dominate the request. So the picture becomes a normal tool result with a breakpoint on the
last block, and `ScreenFrame`, `isScreenFrame`, `latestScreenFrame` and `screenFrameTools` are deleted
in step 8, together with the mouse tools that were their only producer.

Cost check against the old design: on RouterAI the uncached frame was a stable 2800–2812 tokens of
`fresh` input on EVERY step. A 1440 px window capture is ~2260 tokens, written once into the cached
prefix and read back at 0.1× afterwards — for a pass of five steps that is roughly a third of what the
frame cost, before counting that the frame was billed as fresh input five times.

Still unverified: the per-token multiplier the gateways actually apply to an image part. The pixel
estimate is arithmetic, not a reading of the request log.

### 2.7 An unchanged picture is worth saying out loud.

`computer_window_act` hashes the window capture before and after the action and the 3 s wait. Equal hashes
mean the screen did not change: the answer says so and returns no picture. This saves tokens and,
more importantly, makes a click that landed nowhere visible on the spot instead of leaving the model
to guess from a picture it cannot diff.

Separately, the element's own state (`value`, `AXExpanded`, `AXSelected`) is compared before and
after, as today: a declared AX action is not a promise. `AXActionVerdict` keeps that logic, one pure
function, now keyed on the handle's element.

---

### 2.8 Four tools, not two — and why the pairs share one implementation.

Two tools would do (`computer_look(scope)` and `computer_act(handle)`), and the handle already knows
its scope, so the machinery could be shared. They stay separate for the model's sake: a name that
states the scope and whether it looks or acts is one decision instead of two, and a schema per tool
catches a wrong argument before the call is made. `_act` as a suffix is the whole contract.

The duplication the user pays for this is textual only. Both acting tools sit on one shared path —
resolve the handle, run the AX action, wait 3 s, compare state, compare picture hash, answer through
the same directory renderer — so a fix to the verdict logic lands in both pairs at once.

Both pairs exist because the screen is where the things that are not a window live: the Dock, the menu
bar of the frontmost app, a notification banner, the menu a `menu` action just opened. Acting on those
needs an answer that shows the screen again, not one window.

### 2.8b Identity, not a system id, is what makes a handle stable.

The system does not offer a usable element id. `AXIdentifier` is set by the app's developer, is short
and meaningful (`"project navigator"`, `"Xcode.WorkspaceWindow"`), and is not an address: it covers a
quarter of the tree in the best case and repeats on the rest. There is no `AXWindowNumber` at all.

| App | Nodes walked | With `AXIdentifier` | Distinct values | Length |
|---|---|---|---|---|
| Xcode | 354 | 94 (26%) | **20** | 5–32 chars |
| Chrome | 72 | 0 | 0 | — |
| Finder | 6 | 0 | 0 | — |
| Chappie (SwiftUI) | 12 | 2 (16%) | 2 | 13 chars |

Identity does work. Two reads of one place return objects the system itself calls equal, so the
registry key is the element:

| Probe (2026-12-01) | Result |
|---|---|
| Two consecutive walks of one unchanged window | **100 of 100** positions `CFEqual` |
| 80 elements held, then an independent later walk | **79 of 80** still found; the lost one was an untitled radio button in a group that re-laid out |
| `CFHash` agreement among the found ones | **79 of 79** — the dictionary key is sound |
| `AXIdentifier` as a fallback label | used where a node has no title, value or description: `splitgroup "Workspace window tab content"` instead of a bare role |

`AXIdentifier` therefore labels and never addresses. The measurement that settled it: 94 Xcode nodes
carrying an id share just 20 distinct values, so even inside one window it cannot point at one node.

### 2.9 Measured on this machine, 2026-12-01 (macOS 27.0.1, M4 Air).

| Question | Answer |
|---|---|
| Window capture cost | 15–93 ms per window, independent of size |
| Window capture token cost | 1440 px long side: ~2260 tokens for a full-screen Xcode window (1440×1178); 2000 px: ~4360. Formula `w×h/750` confirmed |
| Covered window (`isOnScreen=false`) | captures real content, 26 ms |
| **Minimised window** | **stays in `SCShareableContent` and captures real, non-blank content** |
| Windows in one app | real: Xcode 3 windows (2 in the AX list), Device Hub 2 simulator windows |
| Junk windows | 4–5 per app, 1710×34, untitled, layer 0 — filtered by `ComputerWindows.isListable` |
| Blank capture | possible and silent: an untitled backdrop strip captures fully transparent → `ComputerCapture.isBlank` guards it |
| Full AX walk of an Xcode window | 334–416 nodes, 132–195 ms, depth 9–10 |
| Full AX walk of a Chrome window | **73 nodes — Chromium refuses to expand its tree** (`AXEnhancedUserInterface` set returns `-25208`, `AXManualAccessibility` is not a declared attribute at all) |

Two consequences. The skeleton default can be generous, because a real walk is a few hundred nodes and
a fifth of a second, not thousands and seconds. And a browser window has no usable page directory:
`computer_window` must say so in words instead of returning a directory that looks complete.

### 2.9b A dead element and an empty one are told apart by the error code.

A held element that has been removed answers `kAXErrorInvalidUIElement` (-25202) immediately; one
that still exists but cannot answer right now answers `kAXErrorCannotComplete` (-25204). The registry
maps only the first to "gone" — claiming a control was removed when the app was merely busy would be
a lie, and the model would stop looking for a branch that is still there.

Measured: a Finder window I opened myself, held, then closed → -25202 on the next read. A closed
menu's items, by contrast, stay valid proxies (error 0) — a closed menu is not a dead one, which is
why the walk drops a menu with no frame (§2.9) instead of waiting for it to die.

### 2.10 A process reads its own accessibility tree on the main thread.

Measured 2026-12-01, three ways. `kAXMenuBarAttribute` of one's own pid returns the bar element on
any thread, but `AXChildren` on that bar answers `kAXErrorFailure` (-25200) from a background thread
and the items themselves on the main thread: 3 of 3 on a minimal AppKit app, repeated on Chappie,
while another app's bar answers on both threads (13 items). The failure wears the face of an app
with no menus — no error reaches the caller, only a bar with nothing under it.

Consequence: `walkDesktop` stays off the main actor, because every other root is another process and
a busy app answers slowly, and the self case alone is handed to `walkOwnMenuBar` through
`MainActor.run`. A self bar that still comes back empty is described in words
(`emptyOwnMenuNote`) rather than printed as an empty menu.

Own **windows** are affected too, and worse. `kAXWindowsAttribute` and the window's children do
answer off the main thread — 5 children measured on a minimal app — so a probe passes and looks
conclusive. But a walk keeps reading past the probe, and the attributes deep in the window reach
AppKit's own accessibility implementation, which raises
`NSInternalInconsistencyException: NSWindow geometry should only be modified on the main thread!`.
It is an Objective-C exception: no Swift `do/catch` sees it and the app dies. Measured 2026-12-01,
the first live run with the cursor over Chappie's own window. The probe was true and the conclusion
drawn from it was wrong, which is the shape of most of the mistakes in this file.

**The rule is about the process, not the attribute:** every root belonging to `getpid()` is walked
on the main actor, every other root off it. `computer_window` inherits it — an own window is walked
on the main thread under a short deadline (`walkSeconds(isOwnProcess:)`, 4 s against 180 s),
because that walk blocks the UI it is describing.

### 2.11 A refused body is shrunk and re-sent — nothing is capped in advance.

Measured 2026-12-02: a turn of ten `computer_*` calls died with
`Provider error: Request Entity Too Large / FUNCTION_PAYLOAD_TOO_LARGE` — a gateway limit on the
request body (4.5 MB at Vercel, quoted by the user), reached long before any token limit.

What fills the body is pictures, not text. A 1440 px capture costs about 2400 tokens (§2.9) and
300–500 KB of base64 in the body; a directory of 150 lines is 6–8 KB. Ten captures are the entire
limit; a hundred directories would not be.

**Decision: react, do not prepare.** A preventive cap would throw away pictures that still fit on
every turn to protect against a limit most turns never reach. The first attempt is therefore sent
untouched, and `PayloadRecovery` acts only on the refusal — three levels, cheapest first:

1. every picture but the newest two becomes a one-line note naming the tool that returned it;
2. the text of tool results older than the newest three is shortened to head and tail;
3. the oldest complete tool exchanges are replaced by one note.

Two rules make it safe. **The shrink is kept**, not applied to one request: a degraded copy inside
the request alone would meet the same refusal on the next step and pay for a cache rewrite each
time, so the orchestrator replaces its own `sessionHistory` and re-sets the sent-prefix fingerprint.
**Pairing survives every level**: a `tool` result is dropped only together with the `assistant`
message that called it, and the picture message a tool result brings along belongs to the same
exchange — a provider rejects an orphaned result as readily as an oversized body.

The level that found nothing to remove stops the retry instead of re-sending an identical request.
The user sees it in the action bar as `retry.reason.payload_too_large`, so a shrink is never silent.

Not solved here: the degradation lives for one turn only. The saved thread keeps its pictures, so
the next turn is refused again and shrunk again. The real answer is the one already written in §2.6
— pictures out of the history and into the request tail — and this is the safety net until then.

### 2.12 The acting tools: one path, no mouse, a verdict that does not overclaim.

`computer_screen_act` and `computer_window_act` differ only in the scope a handle must belong to and in
the view they answer with. Between those two ends everything is `ActRunner`: read the element once
(alive, enabled, declared actions, state), choose the action, fire it, wait 3 s, read the state again.

**What an action word means** (`ActChooser`, pure). A declared action by short or full name, any case;
no word takes `press` when declared and otherwise the first declared one; an unreadable action list
tries only `press`, blind, and refuses any other word instead of guessing it. Three words need no
declaration because they are not actions of the element's own: `focus` (sets `AXFocused`), `reveal`
(`AXScrollToVisible`, the AX answer to scrolling, per the open question in §10) and `set` with `value`
(writes `AXValue`; a numeric value is written as a number when the current one is a number, since a
slider refuses text). `click` is read as `press`, the habit word, never as a mouse click. A value with
no word means `set`.

**What the sentence may claim** (`ActVerdict`, pure). A changed state is stated as a change. An unchanged
state is never called a failure for `menu` — opening a menu leaves the button alone — and for every other
action says the element's own state is not the only place an effect can land, then points at the view
below. The old verdict ended with "retry with action: mouse"; there is no mouse now, so a control that
ignores AX is reported as such and the model is sent to another route to the same result (a menu item,
a different control). A write that reads back unchanged is flagged as possibly refused.

**Refusals are specific.** A handle is checked against its scope before anything is sent, and the
refusal names the tool that owns it. A dead element is `gone`, never "empty" (§2.9b). A disabled one is
not poked: it declares actions and ignores them. An unsupported action, a non-writable value, an app that implements no accessibility, and a revoked
permission each have their own sentence. `-25204` (cannot complete) is NOT an error after a press: an action that opens a modal
dialog blocks the app's answer, so the sentence flags it and the view below says which it was.

**The unchanged-picture rule** (§2.7) is now live. The view is fingerprinted — SHA-256 over the pixels
and geometry, so one ticking checkbox changes it — before the action; if the capture after it matches,
the picture is not re-sent and the text says so. Only when something was actually sent: a refused
action compares nothing.

**The menu bar needs a memory.** After pressing a menu bar title the answer must list THAT app's open
menu, but the default for `computer_screen` is the frontmost app — Chappie. `DesktopContext` remembers
the monitor and `app` of the last `computer_screen` call, and `computer_screen_act` reuses them unless
told otherwise.

**A vanished element is not a failure.** A close button or a dismissed sheet kills its own element;
after the wait the runner finds it dead, retires the number everywhere, and says that this is expected
when the control closes something.

## 3. Several windows in one app

Three Xcode project windows and four simulator windows in one Device Hub belong to a single process
each. "The app" is therefore not a target; a window is.

**Identity.** `SCShareableContent.excludingDesktopWindows` gives every window an `SCWindow` with
`windowID`, `owningApplication`, `title`, `frame`, `isOnScreen`. That id is the address, and it is
also the handle the capture takes. The AX side is matched to it by (pid, title, frame), because
`AXUIElement` exposes no window number publicly.

**Resolution order** in `computer_window`: `window` (id) → `app` (name, case-insensitive, exact bundle
id accepted) → the frontmost app.

**A walk stays inside one window.** In this tree a window element is a child of its APPLICATION, and
Xcode reaches its three project windows through it, so a walk that wandered would print two other
projects under a header naming one — and drop their controls into the wrong handle scope. The walk
therefore steps over any `AXWindow` it meets below its own root (`crossWindow: false`); sibling
windows are listed in the reply by id instead. A sheet, a popover and a drawer belong to their window
and are still printed.

**When an app has several windows**, the frontmost one is captured AND the full window list is
printed: id, title, size, on-screen flag, and a marker on the captured one. The model sees something
immediately and picks another by id if it wants it. No guessing, no silent choice of "the first".

**Every reply names its window.** The header prints app, pid, window id, window title, and how many
windows that app has. This is the anti-confusion measure: with four simulator windows open, a
directory without an id is unattributable, and an action on the wrong window is indistinguishable
from a bug.

**Handles belong to a window.** The registry keys `e17` to (window id, element). If the model asks
for another window, the handles of the first stay valid for that window and are refused for the
second, with a message naming the window they came from.

**Closed windows.** A window that disappears invalidates its handles; the act tool reports the window
is gone and asks for a fresh `computer_window` rather than resolving a dead element.

---

## 4. Files

Target layout, all under `ChappieCore/Sources/ChappieCore/Services/ToolExecution/`. `[new]` is to be
written, `[exists]` is in the tree today, `[goes]` is deleted in step 8.

```
ToolExecution/
├── ToolDefinitions/
│   └── ToolDefinitions+ComputerUseTools.swift   [exists] descriptions of the four tools
├── ComputerUseExecution.swift                   [exists] dispatch, permission checks, keyboard
│                                                          fallback for text input
├── ComputerUseScreenTool.swift                  [exists] computer_screen: monitor picture, Dock
│                                                          and menu bar directory, running apps
├── ComputerUseRunningApps.swift                 [exists] the app list under it, and its wording
├── ComputerUseWindowTool.swift                  [exists] computer_window: window resolution,
│                                                          skeleton directory, window list
├── ComputerUseWindows.swift                     [exists] SCShareableContent enumeration, window
│                                                          descriptor, junk filter, picking a window
├── ComputerUseHandles.swift                     [exists] e1..eN registry, scope-tagged (display or
│                                                          window), monotonic numbers, refusals
├── ComputerUseCapture.swift                     [exists] SCK capture of a display or a window,
│                                                          blank detection
├── ComputerUseDirectory.swift                   [exists] skeleton formatting: indentation,
│                                                          handles, roles, labels, state notes,
│                                                          filter and subtree narrowing
├── ComputerUseSkeleton.swift                    [exists] the walk that builds a skeleton: node
│                                                          and depth budgets, deadline, clipping,
│                                                          outline rows collapsed to row + twist
├── ComputerUseActTools.swift                    [exists] computer_screen_act + computer_window_act:
│                                                          scope check, then the shared runner, then
│                                                          the same view as the looking tool
├── ComputerUseActRunner.swift                   [exists] ONE action path for both: alive? enabled?
│                                                          fire, 3 s, alive? state after. Own process
│                                                          on the main actor (§2.10)
├── ComputerUseActVerdict.swift                  [exists] pure: word → action, value coercion, the
│                                                          verdict sentences, picture fingerprint
├── ComputerUseAXRead.swift                      [exists] the only reader of AXUIElement
├── ComputerUseAXNames.swift                     [exists] pure vocabulary: AXText.oneLine, AXControlRoles,
│                                                          AXVisibility, AXActionName (short, listed, match)
├── ComputerUseDisplays.swift                    [exists] NSScreen -> CGDirectDisplayID
└── ComputerUseExecution.swift                   [exists] the four-name dispatcher, nothing else
```

Outside `ToolExecution/`, one file belongs to this design because computer use is what makes the
request heavy:

```
Services/ImagePipeline/
├── ImageDownscaler.swift                        [exists] THE encoder (§2.5)
├── ImageValve.swift                             [exists] preventive cap, 40 pictures
└── PayloadRecovery.swift                        [exists] reactive shrink after a 413 (§2.11)
```

`AIOrchestrator.swift` carries the recovery loop around `streamWithRetry`; `RetryReason` gained
`.payloadTooLarge` so the shrink shows in the action bar.

Tests: flat in `ChappieCoreTests/`, following the project convention (there is no subfolder; the flat
pile of `ComputerUse*Tests.swift` files is the existing layout) — `ComputerUseWindowsTests` [exists],
`ComputerUseHandlesTests`, `ComputerUseDirectoryTests`, `ComputerUseActTests`, plus the surviving
cases of the old target tests, kept as `ComputerUseAXNamesTests` (visibility, control roles, action names, expansion state).
Everything pure is tested without a live app: skeleton rendering, handle allocation and scoping,
window picking and the junk filter from a synthetic window list, blank detection on a synthetic
image, argument parsing (`Flex*` types only, see below).

Tests never call ScreenCaptureKit. Capture needs a window-server connection and TCC grants that a test
bundle does not have: from a plain command-line process `SCContentFilter(desktopIndependentWindow:)`
aborts with `CGS_REQUIRE_INIT`. Live capture is verified by hand instead.

> **RULE.** Executor-side argument structs use `FlexBool`/`FlexInt`/`FlexDouble`, never `Bool`/`Int`/
> `Double`. `ToolAuthorization.authorize` flattens every argument to `[String: String]`, so a strict
> type fails to decode and `try? ?? default` silently drops ALL arguments.

---

## 5. Diagram

```mermaid
graph TD
    M["Model"] -->|"computer_screen(monitor)"| SC["ComputerUseScreenTool"]
    M -->|"computer_screen_act(e4, press)"| SA["ComputerUseScreenActTool"]
    M -->|"computer_window(app, window)"| WC["ComputerUseWindowTool"]
    M -->|"computer_window_act(e17, press)"| WA["ComputerUseWindowActTool"]

    SC --> WIN["ComputerUseWindows\nSCShareableContent → window descriptors"]
    WC --> WIN
    SA --> H["ComputerUseHandles\ne17 → (scope, AXUIElement)"]
    WA --> H
    SA --> AV["ComputerUseActVerdict\nstate + picture hash, one path"]
    WA --> AV

    WIN --> CAP["ComputerUseCapture\nSCK: display | desktopIndependentWindow,\nblank detection"]
    SC --> SKEL["ComputerUseSkeleton\none AX tree, node + depth budget,\ndeadline"]
    WC --> SKEL
    H --> ACT["ComputerUseActRunner\nAXPress / AXShowMenu / AXValue …"]

    SKEL --> RD["ComputerUseAXRead\nthe only AX reader"]
    ACT --> RD
    ACT --> VD["ComputerUseActVerdict\nstate before/after"]

    SKEL --> DIR["ComputerUseDirectory\nskeleton lines: e17, role, label, state, declared actions"]
    DIR --> RES["tool result: text + picture"]
    CAP --> IMG["ImageDownscaler\n1440 px for a screen, JPEG 0.85"]
    IMG --> RES

    RES --> CACHE["request cache\nbreakpoint on the last TEXT block"]
    CACHE --> M
```

---

## 6. Contracts

### 6.1 `computer_screen(monitor = 0, app?)`

Text: monitor index and count (already the existing mechanic — `NSScreen.screens`), the Dock's AX
directory with handles, and every running app as `name — bundle id — pid — N windows — frontmost?`.

`app` names the application whose menu bar is read, and it is not a convenience: the frontmost app
is Chappie itself for as long as the model is working, so without it the menu bar section would
always describe Chappie. Measured 2026-12-01: `kAXMenuBarAttribute` of any running app answers
whether or not it is frontmost (Xcode's bar read fine while Chappie was in front), so the argument
is a matter of naming the app, not of raising it. A name that matches nothing is refused with the
list of names to choose from — never a silent fallback to the frontmost app, because a reply about
the wrong app reads exactly like a fact.

The Dock is walked as an ordinary application (`com.apple.dock`). Note that
`appUnderCursor` deliberately rejects the Dock for hit-testing — its transparent backdrop answers for
points that belong to other apps — but that is a different question from walking it on purpose.

The menu bar of the frontmost app belongs here too, and for a stated reason: it is drawn over
everything, it is the cheapest way to drive any macOS app, and it is not part of any window. When a
menu is open, its items are printed as well — a menu is text, so a text directory is enough even
though the popup may not appear in the picture.

### 6.2 `computer_screen_act(handle, action?, value?)`

Acts on a handle that came from `computer_screen` — a Dock item, a menu bar item, an open menu entry —
then waits 3 s and answers like `computer_screen` for the same monitor. Pressing a Dock icon of a
running app is the supported way to bring a minimised or covered window forward, and the answer shows
it, so no separate "raise the window" verb is needed.

A handle from `computer_window` is refused here by name, and the refusal says which tool owns it.

### 6.3 `computer_window(window?, app?, parent?, filter?, limit?)`

`parent: e17` walks the branch from that element itself, not from the window: the branch cannot be
cut off by the budget that cut it off before, and the number may come from an answer several reads
ago (§2.2). `parent: 0` means the whole tree. A number that was never issued, or that belongs to
another window, is refused by name; one whose element has died is refused as gone, never as empty.

Text: the window header from §3, then the skeleton. Each line:

```
  e17  twist   "ViewModels"  expanded  [press]
  e18  button  "Add"         disabled
```

No coordinates, no sizes. Indentation is the ancestor chain, so a row of five toolbar buttons is five
consecutive handles in one group — that is how the tree is matched to the picture, which is the only
thing the picture is for.

### 6.4 `computer_window_act(handle, action?, value?)`

`action` is one of the AX actions the element declares (`press`, `menu`, `confirm`, `inc`, `dec`,
`pick`, `cancel`), or `focus`, or `set` with `value`. Default: the element's first declared action.
Waits 3 s, then answers exactly like `computer_window` for the same window — plus the state verdict and,
when the picture is unchanged, without the picture.

Not available by design: drag, hover without a click, canvas painting, games. Text input is the one
place pure AX is incomplete (§7).

A browser window is the other honest limitation: Chromium does not expose its page tree (§2.9), so the
directory holds the browser's own controls and nothing inside the page. The answer says that in
words — a short directory that looks complete is worse than no directory.

### 6.5 Failure text

Every refusal names the thing that is missing, in the words that fix it: permission not granted (with
the exact System Settings path), window gone, handle expired and which window it belonged to, action
not declared by this element (with the declared list), element disabled.

---

## 7. Text input

`set` writes `AXValue` and is the whole path when it works: no focus change, no window raised. Where the
value is not settable, `type` is the fallback: the element is focused through `AXFocused`, then the text
goes out as unicode keyboard events posted to the element's PROCESS (`CGEvent.postToPid`). A newline
is the Return key. Typed at the caret: nothing is selected or replaced.

Measured 2026-12-02 on Xcode's project navigator filter, while Chappie stayed frontmost: focus returned
success, the field then read `Zq`, and the frontmost app did not change. So the fallback needs no raised
window, no click and no coordinate — the earlier assumption that it would raise the window was wrong.

Unverified: a web view field (Chromium hides its page from AX, so there may be nothing to focus), a
secure field, and apps that read the keyboard through the HID tap instead of their own event queue.
The verdict for `type` never claims the keys were lost when the value reads the same, because a field
that does not publish its text looks identical to a refusal.

---

## 8. Permissions

Accessibility is required for the walk and for every action; Screen Recording is required for capture.
Both are held by `Chappie.app`, checked at call time (`AXIsProcessTrusted`,
`CGPreflightScreenCaptureAccess`), and reported as text with the System Settings path.

Design consequence worth stating: an AX-only design needs Accessibility for everything, but capture is
needed for the picture only, so a user who grants Accessibility and not Screen Recording still gets a
working text directory.

---

## 9. Migration

| Step | Work | Verified by |
|---|---|---|
| 1 | this file | review — accepted 2026-12-01 |
| 2 | capture + window enumeration + `ImageDownscaler` path | **done 2026-12-01, measured outside the app** (§2.9): covered, minimised and junk windows, token cost, `ImageDownscaler.prepare(cgImage:)`. Build green, 22 new tests |
| 3 | handles + skeleton directory | **done 2026-12-01**, pure tests only: 29 new tests (line columns, action hints, filter keeps ancestors, subtree rebasing, registry scoping, refusals). Build green. A live Xcode walk waits for step 5, when a tool can reach it |
| 4 | `computer_screen` | **written 2026-12-01**, verified outside the app and by 12 pure tests: the Dock is `AXApplication` → `AXList` of `AXDockItem` (each carrying `AXIsApplicationRunning`), the menu bar is `kAXMenuBarAttribute` of the frontmost app, and a menu that is not open lists its items with an empty 0×0 frame. Live call from the app still owed — the running build predates the tool |
| 5 | `computer_window` | **written 2026-12-01**, build green, 13 new pure tests (AX window matched by title, display by overlap, header, verdict first, hidden count, siblings). Live call owed: the running build predates the tool |
| 5b | payload recovery (§2.11) | **done 2026-12-02**, 16 pure tests: refusal shapes, picture drop keeps the newest two and names the source, head+tail shortening, whole exchanges dropped with pairing intact, a ladder that ends at two pictures. Live: the next long computer-use turn that used to die at 413 |
| 6 | `computer_screen_act` + `computer_window_act` | **written 2026-12-02**, build green, 31 new pure tests (§2.12). Live run owed: the running build predates both tools — press a chevron, press a disabled control, the unchanged-picture case, a menu bar press with the open menu in the answer, a Dock press that raises a window |
| 7 | text input (`set`, then `type`) | **written 2026-12-02**, build green, 8 pure tests; native field measured live (§7). Web-view field and the tool path from inside the app still owed |
| 8 | demolition: mouse off, old nine names gone, `ScreenFrame` gone | **first half done 2026-12-02**: the nine names left `ToolPolicy`, `dangerOrder`, the two image sets and the dispatcher, and their definitions are gone from the tool list, so four tools are offered. The legacy executor code stays, unreachable, for step 9. Build green, 1237 tests in 162 suites (3 new, 1 rewritten). **Second half done 2026-12-02**: `ScreenFrame`, `isScreenFrame`, `latestScreenFrame`, `screenFrameTools` and the OpenAI role mapping are gone; the breakpoint goes on the last block of the last message |
| 9 | old code deleted (`[goes]` above) | **done 2026-12-02**: ten files and six test files gone, 1140 tests in 144 suites, 51 in 6, build 0/0 |
| 10 | landing page, README, CHANGELOG | review |

Order is not negotiable on two points: `ScreenFrame` goes only in step 8, because the mouse tools are
its only remaining producer, and old tools are deleted only after the new ones are green on a live run.

---

## 10. Open questions

- **Scrolling without a mouse.** `kAXScrollToVisibleAction` brings one element into view, which covers
  navigation. Continuous scrolling of arbitrary content has no AX equivalent; the alternatives are
  `AXIncrement` on a scrollbar element or a wheel event at a fixed point, which is not a cursor move
  but is still not AX. Undecided.
- ~~**Minimised windows.**~~ Answered 2026-12-01: a minimised window stays in `SCShareableContent`
  and captures real, non-blank content. Nothing has to be un-minimised to look at it.
- ~~**Walk cost on Xcode and Safari.**~~ Answered for Xcode: 334–416 nodes in 132–195 ms, so a full
  skeleton is affordable and `parent` stays a targeted tool rather than the normal path. Safari was
  not running and is still unmeasured; Chrome turned out to be cheap only because it exposes nothing
  (§2.9).
- **The AX list and the capture list disagree.** Measured: Xcode reports 3 capturable windows and 2
  AX windows — the third is a window that is not in `AXWindows` (a preview panel). So the match must
  tolerate one side missing, and a window with no AX match is still capturable with a note that its
  directory is unavailable.
- **Does the picture show an open menu?** A menu is a separate window, so `computer_window`'s capture
  of the app window probably will not. Mitigation is already in the design — menus are printed as
  text — but whether the `menu` action's answer needs the screen picture instead is unverified.
- ~~**Where the Dock's AX tree starts.**~~ Answered 2026-12-01: the Dock is an `AXApplication`
  laid out at 0×0 whose only child is an `AXList` holding one `AXDockItem` per icon. Walking the
  application element instead of that list reaches the transparent backdrop, so `computer_screen`
  takes the `AXList` when it exists. Each `AXDockItem` declares `AXPress`, `AXShowMenu`,
  `AXShowExpose` and carries `AXIsApplicationRunning`, which is printed as running/not running: the
  two need opposite advice, since a press raises a running app and launches a stopped one.
- ~~**Does a closed menu leak its items?**~~ Answered 2026-12-01: yes, and it is a trap. A menu that
  was never opened still lists every item, each with position `0,1107` and size `0×0` — they pass a
  frame check because a zero size reads as "no frame", not as "off screen". The discriminator is the
  menu's own frame: `0,1107 0×0` closed, `111,35 155×69` open (measured on «Файл»). So the walk
  drops an `AXMenu` with no frame, and an open menu is recognised by the menubar item's
  `AXSelected=1`, printed as `open`. `AXPress` on a menubar item opens it and `AXCancel` on the bar
  closes it — both measured, which is what step 6 needs.

---

## 11. Changelog

| Date | Change |
|---|---|
| 2026-12-02 (10) | **The acting tools landed (step 6).** `computer_screen_act` and `computer_window_act` share `ActRunner` (alive → enabled → fire → 3 s → alive again → state compared) and differ in scope check and view only. No mouse path exists: `click` is the habit word for `press`, a control that ignores AX is reported as ignoring it, and the verdict no longer ends with "retry with action: mouse". `focus`, `reveal` (`AXScrollToVisible`) and `set` (with number-vs-text coercion) are accepted without being declared. `-25204` after a press is treated as "probably a modal dialog" rather than failure. The unchanged-picture rule of §2.7 is live: SHA-256 over pixels and geometry before and after, picture not re-sent when equal. `DesktopContext` remembers the last `computer_screen` monitor and app so a menu bar press answers with that app's open menu, not Chappie's. Handles accept `17`, `"17"` and `"e17"`. Verified: build green, 0 errors, 1218 tests in 160 suites (31 new), 51 in 6. Not verified: any live action — the running build predates both tools; the 3 s wait; that pressing an Xcode menu bar item works while Chappie is frontmost; what a modal dialog does to the answer. |
| 2026-12-02 (12) | **Text input landed (step 7): `type` is the fallback when `set` is refused.** The plan assumed the keyboard fallback would have to raise the target window. Measured instead, with a separate process against Xcode's project navigator filter while Chappie stayed frontmost: `AXFocused=true` succeeded, unicode `CGEvent`s sent with `postToPid` arrived (`Zq` read back from `AXValue`), and the frontmost app never changed. So the fallback raises nothing, clicks nothing and uses no coordinate, and §7 was rewritten. `ActChoice.type` focuses the element and posts the text as unicode events cut at 16 UTF-16 units without splitting a character; a newline is the Return key; flags are cleared so a held modifier cannot turn typing into a shortcut. The verdict for an unchanged value says it does not prove the keys were lost, since a field that hides its text from AX looks the same as a refusal. A refused `set` now points at `type`. Also checked live at the start of this step: `set` through `computer_window_act` wrote `Tool` into the navigator filter and the outline narrowed to matching rows, and `set` with an empty value cleared it. Verified: build green, 0 errors, 0 warnings, 1235 tests in 162 suites (8 new), 51 in 6. Not verified: the `type` tool path from inside the app (the running build predates it), a web-view field, a secure field. |
| 2026-12-02 (11) | **A missing `AXEnabled` is now said, not guessed.** Measured on Xcode's debug bar: `pause` and `step over/in/out` have no `AXEnabled`, `AXDisabled` or subrole at all (error -25205 on each; 14 attributes, none about enablement), so the grey the picture shows is invisible to AX. The reader defaulted such controls to enabled and printed `[press]`, which contradicted the picture. `AXRead.enabledState` now returns `(value, known)`; a control role whose app reports nothing prints `[press] enabled?`, the guidance paragraph explains the marker, and an unchanged press on such a control says it may have been greyed out and that the picture, not AX, tells which. Rows, Dock items and groups are not flagged (they never carry the attribute). Nothing is invented: the marker means "unknown", not "disabled". Verified: build green, 0 errors, 1227 tests in 161 suites (9 new), 51 in 6. Not verified: live output of the marker on the Xcode debug bar; other apps' coverage of AXEnabled. |
| 2026-12-02 (14) | **Step 8, second half: the live-frame tail is deleted.** `ScreenFrame.swift`, the `screenFrame` parameter of `streamWithRetry`, `latestScreenFrame` in the orchestrator and `executeToolCalls`, `screenFrameTools`, `AnthropicContentBlock.isScreenFrame`, the `screen_frame` branch of `buildAnthropicMessages` and `asUserTurnIfScreenFrame` in `AIClient+HTTP` are removed. `applyingCacheBreakpoints` and `OpenAICacheBreakpoints.marking` now mark the last block of the last message with no exception, so a window picture is cached with the text that explains it. `ScreenFrameTests` became `AnthropicBreakpointPlacementTests` (2 tests, was 5); the OpenAI breakpoint tests lost their frame cases. Verified: `swift build` clean, app build 0 errors 0 warnings, 1234 tests in 162 suites, 51 in 6. Not verified: live cache read ratio with window pictures in history (expected to stay ~93%). |
| 2026-12-02 (13) | **Step 8, first half: the mouse-era names are no longer offered.** Nine names — `computer_screenshot`, `_move_to`, `_move_by`, `_click`, `_scroll`, `_type`, `_zoom`, `_elements`, `_target_ax_action` — left the capability table, `dangerOrder`, `imageResultTools`, `textAndImageTools` and the dispatcher, and their nine definitions left the tool list, so the model is offered exactly the four of §2.8. The executor code stays in place, unreachable, because deleting files is step 9. `screenFrameTools` still lists the nine: it dies with the `ScreenFrame` path in the second half of this step. One test was rewritten rather than deleted — `ComputerUseRoutingTests` used to demand that every computer tool sit in BOTH image sets, which was true only while the mouse tools existed; it now pins the four offered names, the four policy classifications, and the absence of the nine from the policy, which is what stops a removed tool from quietly coming back. Checked: no reachable guidance still names a removed tool — the stale sentences live in `AXElementInfo.format`, `buildOverviewResult` and `ComputerUseAXAction`, all of which only the unregistered tools reach. Verified: `swift build` clean, app build green, 0 errors, 0 warnings, 1237 tests in 162 suites, 51 in 6. Not verified: a live run of the four-name list — the running build predates it. |
| 2026-12-02 (15) | **Step 9: the unreachable mouse-era executor is deleted.** Gone: `ComputerUseAXTarget` (aimPoint, name resolver, `role:name#n`), `ComputerUseAXAction`, `ComputerUseAXVerdict`, `ComputerUseAXWalker` (flat directory with monitor fractions), `ComputerUseAccessibility` (`AXElementInfo`), `ComputerUseZoom`, `ComputerUseScrollTool`, `ComputerUseTypeTool`, `ComputerUseOverview`, `ComputerUseScreenshot` (`MonitorMapping`), the nine-case dispatcher, `ComputerScreenshotArguments`, the CGEvent mouse helpers, the two stale `computer_elements` / `computer_target_ax_action` deadline names. What the live tools still used moved into two small files: `ComputerUseAXNames` (`AXText`, `AXControlRoles`, `AXVisibility`, `AXActionName`) and `ComputerUseDisplays`. `AXVisibility.fraction`, `aimPoint` and every monitor-fraction function died with the last reader. Tests: six whole files deleted (zoom, scroll, type, overview, screenshot mapping, old directory format, old verdict), the target-resolution suites and the own-process walk-deadline suite dropped, the surviving cases regrouped into `ComputerUseAXNamesTests`; visibility tests were rewritten from `fraction(of:)` to `isVisible`. Verified: `swift build` clean, app build 0 errors 0 warnings, 1140 tests in 144 suites, 51 in 6. Not verified: a live run of the four tools after the deletion (the running build predates it). |
| 2026-12-02 (9) | **A refused body is shrunk and re-sent (§2.11).** A live turn of ten `computer_*` calls died with `FUNCTION_PAYLOAD_TOO_LARGE`: the gateway refused the request body (4.5 MB), not the token count. The body is filled by pictures — ~2400 tokens and 300–500 KB each, against 6–8 KB for a 150-line directory — so ten captures are the whole limit. Chosen on the user's proposal: react to the refusal instead of capping in advance, because a preventive cap would throw away pictures that still fit on every turn. `PayloadRecovery` shrinks in three levels (oldest pictures → long old tool results → oldest whole exchanges) and the orchestrator **keeps** the shrunk history rather than applying it to one request, re-sets the sent-prefix fingerprint, and stops after a level that removed nothing instead of resending an identical body. Pairing is preserved at every level: a result goes only with its call, and a picture message goes with the exchange that produced it. `RetryReason.payloadTooLarge` shows the shrink in the action bar, 10 locales. Verified: build green, 0 errors, 0 warnings, 1187 tests in 155 suites (16 new), 51 in 6. Not verified: recovery from inside a real turn — the running build predates it. |
| 2026-12-01 (8) | **Handles became stable: identity keying, dead vs empty, and a branch walk that cannot be cut off.** The live run of step 5 failed `parent: 180` with "this element was not in this window's directory" and answered a stale number with "this element exposes no children" — the two halves of one design error: handles were re-issued on every read, so a number the model was holding pointed nowhere. The fix is the element itself as the key. Measured first (§2.8b): `AXIdentifier` covers 26% of an Xcode tree and 0% of Chrome's, and its 94 nodes share just 20 values, so it cannot address anything; there is no `AXWindowNumber` attribute at all. `CFEqual`/`CFHash` do work — 100 of 100 positions across two consecutive walks of an unchanged window, and 79 of 80 held elements found by a later independent walk, which is what a dictionary key needs. The registry now merges instead of replacing (4000 entries per scope, oldest unseen dropped first), `AXRead.isAlive` separates `kAXErrorInvalidUIElement` (-25202, gone) from `kAXErrorCannotComplete` (busy, still alive) — measured by opening and closing a Finder window of my own, while a closed menu's items stay valid — and `parent` walks the branch FROM the element, which removes the budget cap that made the branch unreachable, at the cost of losing the ancestor chain above it. An `AXIdentifier` now labels an otherwise anonymous container when no title, value or description exists. Verified: build green, 0 errors, 0 warnings, 1171 tests in 151 suites (8 new), 51 in 6. Not verified: the tool paths from inside the app — the running build predates this; the identity probes ran as separate processes. |
| 2026-12-01 (7) | **`computer_window` written (step 5).** Resolution is `window` id → `app` → frontmost, and the AX window that belongs to the captured one is matched by title: exact, then a prefix in either direction (documents and web content report suffixed titles such as `Intro — 12/12`), then the first window — because `AXUIElement` has no window number and refusing a window whose title changed would be worse than naming the one it did walk. The display that owns the window is chosen by maximum overlap over `CGGetActiveDisplayList`/`CGDisplayBounds` rather than `NSScreen`, whose frames are flipped while `SCWindow` and AX both use a top-left origin. `parent` deepens the walk (node budget 150 → 420) instead of resolving the element out of the registry, because the branch it names may be exactly what the budget cut off, so a re-walk is the honest way to see it. The own-process branch is inherited from (6): an own window is walked on the main actor under 4 s. Step 5 also produced the first real token measurement of the redesign, from the request log rather than arithmetic: one `computer_screen` answer costs **3252 tokens** and the next one **3413** (6 more menu-bar lines), of which the 1440×932 picture is about 2400 — so my `w×h/750` estimate of 1789 was low by a third, and the picture, not the directory, is what an answer spends. Under the ordinary cache at 93–94% read a step cost 2.66–2.88 RUB against 28.96 for the cold first step. Verified: build green, 0 errors, 0 warnings, 1163 tests in 150 suites (13 new), 51 in 6. Not verified: any live call — the running build predates the tool, so no window has been walked through it. |
| 2026-12-01 (6) | **Crash in the live run: a process reading its OWN window off the main thread takes the app down.** The first live call after (5) died with `NSInternalInconsistencyException: NSWindow geometry should only be modified on the main thread!`, raised inside `AXUIElementCopyAttributeValue` in the mouse-era walker, which ran in `Task.detached` because the cursor sat over Chappie's own window and `appUnderCursor` returned its own pid. An Objective-C exception is not caught by Swift, so the walk killed the app — and §2.10 as written before today said own windows were safe, because `kAXWindowsAttribute` really does answer off-thread in a probe. The probe was true; the conclusion was not. Fixed at two levels: `axSnapshot` keeps the own tree on the main actor under `walkSeconds(isOwnProcess:)` (4 s against 180 s, since that walk blocks the UI), and `computer_screen` now reports when the own menu bar came back as a root with no items (`ownWalkFailed`) instead of printing a bar with nothing under it. Verified: build green, 0 errors, 0 warnings, 1150 tests in 148 suites (1 new). Not verified: the corrected own read from inside the app — the running build predates the fix. |
| 2026-12-01 (5) | **`computer_screen` verified live from inside the app; two defects it exposed are fixed.** The first live call printed a menu bar of one line — the bar and none of its items — for Chappie itself, while the same call for Xcode printed all 13, and the Dock printed all 22 in both. Three probes isolated the cause, and it is not the walk: the bar element comes back normally on any thread, but asking it for children answers `kAXErrorFailure` (-25200) off the main thread and 0 on it. So a process cannot read its own menu bar from a background thread, and the failure wears the face of an app with no menus. `walkOwnMenuBar` now takes the self case on the main actor and says so in words when even that yields nothing (§2.10). The second defect was cosmetic and real: the role column padded without a separator, so a role exactly as wide as its column glued itself to the label (`dockitem"Finder"`) and `menubaritem` was cut to `menubari`; the column now pads without truncating and always follows with one space. Verified: build green, 0 errors, 0 warnings, 1149 tests in 147 suites (3 new). Not verified: the fixed self read from inside the app — the running build predates it. |
| 2026-12-01 (4) | **`computer_screen` landed (step 4).** One picture of a display at 1440 px through `ImageDownscaler` (the same encoder as `view_image`), the Dock's and the frontmost app's menu bar directory under one `.desktop` handle scope, and every running app as `name — bundle — pid — N windows — frontmost`. Three findings from live probes shaped it: the Dock must be walked through its `AXList` child, not its `AXApplication` (otherwise the transparent backdrop is all you reach); a closed menu still lists its items with a 0×0 frame, so a menu with no frame is dropped rather than printed as unpressed-able targets; and `AXIsApplicationRunning` on a Dock item separates "press raises" from "press launches", printed as running/not running. The window list is read as `nil`-able, so "windows unknown" never prints as "0 windows" when Screen Recording is denied. `computer_screen` is the first tool whose picture rides in the ordinary tool result: `screenFrameTools` now pins the `ScreenFrame` detour to the nine mouse-era names, and `imageIntro` stopped claiming a screen picture has `[image N]` markers. Build green, 1141 tests in 147 suites; live call from the app still owed. |
| 2026-12-01 (3) | **Handles and the skeleton directory landed (step 3).** `ComputerUseHandles` issues `e1…eN` from a monotonic counter, so a handle from an older directory can never address a new element that reuses its number; entries are tagged with their scope, and asking for a desktop handle in a window is refused with the name of the tool that owns it (§2.2). `ComputerUseSkeleton` walks one subtree under a node budget, a depth cap, a deadline and the same clip rule as before, collapses outline rows into `row` + `twist`, and reports children the budget refused as `(+N)` on the container whose handle expands them. `ComputerUseDirectory` renders the lines with no coordinates and narrows by `filter` (ancestors kept) and `parent` (subtree rebased to its own root). Verified by 29 pure tests; no live walk yet, because no tool calls the walk until step 5.
| 2026-12-01 (2) | **Four tools instead of three:** the screen pair (`computer_screen`, `computer_screen_act`) and the window pair (`computer_window`, `computer_window_act`). The screen is where the things that are not windows live — Dock, menu bar, open menu, banners — and acting on those must answer with the screen again. Renamed from `computer_overview`/`computer_app`: "window" is the honest word, since an app is not a target when it owns four windows. Both acting tools share one implementation. Step 2 measured and landed on the same day (§2.9): covered **and minimised** windows capture real content, junk 1710×34 strips must be filtered, a blank capture is possible and silent, 1440 px costs ~2260 tokens against ~4360 at 2000 px, an Xcode walk is ~400 nodes in ~200 ms, and Chromium exposes no page tree at all. `ImageDownscaler` gained a decoded-image entry point so a capture never becomes a file. |
| 2026-12-01 | Computer Use goes AX-only, on the user's conclusion from six days of real use: aiming by mouse is unreliable in principle (§2.1). Three tools replace nine: `computer_overview`, `computer_app`, `computer_act`. Elements are addressed by handle `e17` instead of `role:name`, which retires exact-label matching and its three workarounds (§2.2). The directory becomes a skeleton with `parent`/`filter`/`limit` (§2.3) and loses coordinates (§2.4). Pictures move onto `ImageDownscaler` and into the ordinary tool-result cache, which lets `ScreenFrame` be deleted one step later (§2.5, §2.6). Multi-window apps are first-class: a window id from `SCShareableContent` is the address, the whole window list is printed when an app has several, and every reply names its window (§3). Text input documented as the one place AX is incomplete (§7). Not yet verified: capture of a covered and a minimised window, real token cost of a compressed capture, walk cost on Xcode and Safari. |
