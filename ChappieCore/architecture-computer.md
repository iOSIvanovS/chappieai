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

A handle is valid until the next directory of THAT window. It carries the window id it came from,
so a handle can never silently address an element of another window.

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

The current design keeps the live frame OUT of history: `ScreenFrame` rides beside the history,
the client appends it as the last message marked `isScreenFrame`, and the cache breakpoint goes on
the last prefix block before it. That surgery exists for a measured reason — an uncached frame at the
end of every request was rewritten at 4–14k tokens per step on a gateway that only caches prefixes.

With a compressed capture that cost disappears: ten 1400-token pictures in one pass read back at 0.1×
and never dominate the request. So the picture becomes a normal tool result with a breakpoint on the
last text block before it, and `ScreenFrame`, `isScreenFrame` and `latestScreenFrame` are deleted in
step 8, together with the mouse tools that are their only remaining producer.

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

## 3. Several windows in one app

Three Xcode project windows and four simulator windows in one Device Hub belong to a single process
each. "The app" is therefore not a target; a window is.

**Identity.** `SCShareableContent.excludingDesktopWindows` gives every window an `SCWindow` with
`windowID`, `owningApplication`, `title`, `frame`, `isOnScreen`. That id is the address, and it is
also the handle the capture takes. The AX side is matched to it by (pid, title, frame), because
`AXUIElement` exposes no window number publicly.

**Resolution order** in `computer_window`: `window` (id) → `app` (name, case-insensitive, exact bundle
id accepted) → the frontmost app.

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
├── ComputerUseScreenTool.swift                  [new]    computer_screen: monitor picture, Dock
│                                                          and menu bar directory, running apps
├── ComputerUseScreenActTool.swift               [new]    computer_screen_act: handle → action → 3 s
│                                                          → same answer as computer_screen
├── ComputerUseWindowTool.swift                  [new]    computer_window: window resolution,
│                                                          skeleton directory, window list
├── ComputerUseWindowActTool.swift               [new]    computer_window_act: handle → action →
│                                                          3 s → same answer as computer_window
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
├── ComputerUseActVerdict.swift                  [new]    one action path shared by both acting
│                                                          tools: state before/after, picture hash
├── ComputerUseAXWalker.swift                    [exists] walks one AX window under budgets
├── ComputerUseAXRead.swift                      [exists] the only reader of AXUIElement
├── ComputerUseAXAction.swift                    [exists] AX action execution, on a handle
├── ComputerUseAXVerdict.swift                   [exists] state before/after, one pure function
├── ComputerUseAXTarget.swift                    [goes]   aimPoint, name resolver, #n
├── ComputerUseZoom.swift                        [goes]   magnifier crop
├── ComputerUseScrollTool.swift                  [goes]   fractional wheel scroll
├── ComputerUseTypeTool.swift                    [goes]   paste at the cursor
├── ComputerUseOverview.swift                    [goes]   old whole-monitor screenshot
└── ComputerUseScreenshot.swift                  [goes]   MonitorMapping + old capture
```

Tests: flat in `ChappieCoreTests/`, following the project convention (there is no subfolder; the flat
pile of `ComputerUse*Tests.swift` files is the existing layout) — `ComputerUseWindowsTests` [exists],
`ComputerUseHandlesTests`, `ComputerUseDirectoryTests`, `ComputerUseActTests`, plus the surviving
cases from `ComputerUseAXTargetTests` and `ComputerUseAXVerdictTests`.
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
    SC --> WALK["ComputerUseAXWalker\none AX tree, node + depth budget,\n240 s deadline"]
    WC --> WALK
    H --> ACT["ComputerUseAXAction\nAXPress / AXShowMenu / AXValue …"]

    WALK --> RD["ComputerUseAXRead\nthe only AX reader"]
    ACT --> RD
    ACT --> VD["ComputerUseAXVerdict\nstate before/after"]

    WALK --> DIR["ComputerUseDirectory\nskeleton lines: e17, role, label, state, declared actions"]
    DIR --> RES["tool result: text + picture"]
    CAP --> IMG["ImageDownscaler\n1440 px for a screen, JPEG 0.85"]
    IMG --> RES

    RES --> CACHE["request cache\nbreakpoint on the last TEXT block"]
    CACHE --> M
```

---

## 6. Contracts

### 6.1 `computer_screen(monitor = 0)`

Text: monitor index and count (already the existing mechanic — `NSScreen.screens`), the Dock's AX
directory with handles, and every running app as `name — bundle id — pid — N windows — frontmost?`.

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

`AXValue` is set first, and it is the whole path when it works — no focus change, no window raised.
Where it does not work (measured: some web content, some custom fields), the fallback activates the
window and types through `CGEvent` keyboard events. That is not a mouse action: the cursor does not
move and no coordinate is involved. It does raise the window, and the tool says so in its answer
instead of pretending it did not happen.

Unverified: how often `AXValue` fails, and whether the focused field is accepted without a click.
Verify on a native field and a web view field before relying on it.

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
| 4 | `computer_screen` | live call, Dock and menu bar walk |
| 5 | `computer_window` | three Xcode windows, two simulator windows, covered and minimised |
| 6 | `computer_screen_act` + `computer_window_act` | press a chevron, press a disabled control, unchanged-picture case |
| 7 | text input | native field, web-view field |
| 8 | demolition: mouse off, old nine names gone, `ScreenFrame` gone | build, tests, live run |
| 9 | old code deleted (`[goes]` above) | build, tests |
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
- **Where the Dock's AX tree starts.** The Dock's windows include the full-screen transparent
  backdrop; walking it as an application must reach the item list, not the backdrop.

---

## 11. Changelog

| Date | Change |
|---|---|
| 2026-12-01 (3) | **Handles and the skeleton directory landed (step 3).** `ComputerUseHandles` issues `e1…eN` from a monotonic counter, so a handle from an older directory can never address a new element that reuses its number; entries are tagged with their scope, and asking for a desktop handle in a window is refused with the name of the tool that owns it (§2.2). `ComputerUseSkeleton` walks one subtree under a node budget, a depth cap, a deadline and the same clip rule as before, collapses outline rows into `row` + `twist`, and reports children the budget refused as `(+N)` on the container whose handle expands them. `ComputerUseDirectory` renders the lines with no coordinates and narrows by `filter` (ancestors kept) and `parent` (subtree rebased to its own root). Verified by 29 pure tests; no live walk yet, because no tool calls the walk until step 5. | instead of three: the screen pair (`computer_screen`, `computer_screen_act`) and the window pair (`computer_window`, `computer_window_act`). The screen is where the things that are not windows live — Dock, menu bar, open menu, banners — and acting on those must answer with the screen again. Renamed from `computer_overview`/`computer_app`: "window" is the honest word, since an app is not a target when it owns four windows. Both acting tools share one implementation. Step 2 measured and landed on the same day (§2.9): covered **and minimised** windows capture real content, junk 1710×34 strips must be filtered, a blank capture is possible and silent, 1440 px costs ~2260 tokens against ~4360 at 2000 px, an Xcode walk is ~400 nodes in ~200 ms, and Chromium exposes no page tree at all. `ImageDownscaler` gained a decoded-image entry point so a capture never becomes a file. |
| 2026-12-01 | Computer Use goes AX-only, on the user's conclusion from six days of real use: aiming by mouse is unreliable in principle (§2.1). Three tools replace nine: `computer_overview`, `computer_app`, `computer_act`. Elements are addressed by handle `e17` instead of `role:name`, which retires exact-label matching and its three workarounds (§2.2). The directory becomes a skeleton with `parent`/`filter`/`limit` (§2.3) and loses coordinates (§2.4). Pictures move onto `ImageDownscaler` and into the ordinary tool-result cache, which lets `ScreenFrame` be deleted one step later (§2.5, §2.6). Multi-window apps are first-class: a window id from `SCShareableContent` is the address, the whole window list is printed when an app has several, and every reply names its window (§3). Text input documented as the one place AX is incomplete (§7). Not yet verified: capture of a covered and a minimised window, real token cost of a compressed capture, walk cost on Xcode and Safari. |
