# Mac client: improvement checklist

From the architecture review of 2026-12-21 (six area reviews of the source,
plus one 10 s profile of the installed app). This is the working list: tick
an item in the change that finishes it, with the date and how it was
verified. Rules and deliberate deviations stay in
[macos-client.md](macos-client.md); a fix that changes one updates it there.

How sure each item is:

- **checked**: the lead traced it in the source.
- **reported**: a reviewer found it; not re-checked. Re-check before fixing.

Paths: `mac/` is `mac/Sources/`, `fork/` is `gtk/ghostty/src/`.

Baseline (2026-12-21, installed app, 5 hosts, 36 terminals, on mains, in
use): 0.6 % CPU averaged over 6 d 21 h, 191 threads, 1.1 GB footprint
(1.7 GB peak), main thread asleep > 99 % of the time, 24 short-lived
CVDisplayLink threads in 10 s.

## 1. Bugs

- [x] **1.1 Terminals of a host not in front are resized to 2×2 at launch**
  (done 2026-12-21). `HostContentView` started at `.zero` and only `showHost`
  sized it, so `relayout()` made every column 0 wide and the host clamped the
  ptys to 2×2. Only hosts never yet in front were hit. Now the view gets the
  window's size before `ws.start()` (`MainWindowController.sizeForContent`)
  and `relayout()` does nothing at zero size. Verified: the new
  `WorkspaceLiveTests.testAViewWithNoSize…` failed with 2×2 before the fix;
  in the debug app with two isolated hosts, the one behind was 104×35 from
  the first look, its minimap filled, unchanged when shown.
- [ ] **1.2 A reconnect cuts scrollback to about 800 lines** (cause checked,
  the number is the GTK engineer's, `gtk/FOLLOWUPS.md` § 2).
  `host/internal/ptyhost/session.go` sets only `WithMaxScrollbackLines`;
  libghostty's `max_scrollback_bytes` default (10,000) wins. Set the byte
  limit too, test with 6,000 lines, check the reconnect time with 30 panes
  (snapshots grow). Only sessions of a newly started pty host benefit.
- [ ] **1.3 A PDF preview stays above every later preview** (checked).
  `FilesPreviewView.clearBody()` drops `pdfView` without
  `removeFromSuperview`. Holds up to 50 MB each.
- [ ] **1.4 In a busy directory an image or PDF never appears and its
  downloads pile up** (checked; 228 at once in 15 s in a probe). `load()`
  bumps `generation` on every call and never cancels the fetch it replaces.
  `mac/WebmuxFiles/FilesPreviewView.swift`. Keep the task, cancel it when
  superseded, do not restart a load whose path, size and mtime match.
- [ ] **1.5 A directory that lists but cannot be watched loops** (checked).
  `gone` → `changed` → rerender → watch again, with no delay
  (`FilesPaneView.startWatch`). Back off per directory; also the fixed 1 s
  stream reconnect.
- [ ] **1.6 A failed front host reopens the Connections window on every
  other host's event** (checked). `HostHub.reconcile` (X-20): act on the
  transition into `failed` only.
- [ ] **1.7 `SocketConnection` leaks a waiter per timed wait** (checked;
  about 15 MB per GB in a probe). `Waiter.timer`'s closure holds the
  waiter: clear `w.timer` in `wake()`.
- [ ] **1.8 `ConnectionEngine.events` buffers for ever with no reader**
  (checked). Delete it; `onEvent` is the real path.
- [ ] **1.9 A disconnected host's `WorkspaceView` leaks with its 2 Hz timer**
  (reported). The `CADisplayLink` retains its target and is only
  invalidated in `deinit`. Explicit teardown from `detach()`.
- [ ] **1.10 A pending Keychain prompt blocks quit** (checked; deviation 30
  bounds it at 3 s). `lookupPassword` runs on the supervisor thread, where
  the wake pipe cannot interrupt it. Run it on a helper thread and wait on
  the pipe. Same for `RestartWorker` and `getaddrinfo` in
  `warmLocalNetwork`.
- [ ] **1.11 A large upload can get its own tunnel killed** (reported).
  Only reads stamp `HostActivity`; stamp successful writes too. The 600 s
  limit is for the whole file: make it an idle limit.
- [ ] **1.12 The Connections window's countdown** (checked) runs while the
  window is closed, and rewrites the diagnostics text each second, which
  drops a selection (reported).
- [ ] **1.13 A file change can be lost while a listing is in flight**
  (reported). Needs a "changed meanwhile" flag per directory.

## 2. Reconnect

2.1–2.3 are deviation 39 in [macos-client.md](macos-client.md).

- [x] **2.1 Waking cuts a pending retry short** (done 2026-12-21), and
  restarts a deploy step from before the sleep. Verified by `EngineTests`
  (`testResume…`) with a simulated sleep, not by a real one.
- [x] **2.2 The network is watched** (done 2026-12-21; `NetworkWatcher`).
  Verified by `EngineTests` (`…Network…`) and `NetworkWatcherTests`; the real
  monitor gave one report and no false change in 15 s. Not tried: a real
  Wi-Fi switch.
- [x] **2.3 Terminals reconnect as soon as the tunnel is back** (done
  2026-12-21; `Client.retryNow` in the fork). Verified by the fork's
  `webmux: retryNow ends the backoff`, by `WorkspaceLiveTests`
  (`testTerminalsAndTheSessionList…`), and in the debug app: after a cut of
  7.7 s the terminals were back within 10 ms of the tunnel.
- [ ] **2.4 Every reconnect makes three ssh logins** (reported; deploy, then
  tunnel; X-21 documents it as deliberate). Try the tunnel first when this
  run already deployed this payload to the host.

## 3. Battery

- [ ] **3.1 A hidden window keeps rendering** (checked). No occlusion or key
  state reaches the terminals: `setShown` is `isFront && !arriving`. Feed
  `windowDidChangeOcclusionState` in (a terminal-only signal:
  `setShown(false)` closes a files pane's watches) and give the core focus
  only while the window is key. Upstream does both in
  `BaseTerminalController`.
- [ ] **3.2 A paused pane can leave its display link running** (checked; none
  was running in the profile). `redrawWhilePaused` unpauses and pauses; the
  link the frame started is never stopped, because `syncDisplayLink` does
  not know about `paused`. `fork/renderer/{Thread,generic}.zig`.
- [ ] **3.3 The 0.5 s cell-width poll per workspace** (checked).
  `WorkspaceView.cellPoll`; the core already reports `cell_size`.
- [ ] **3.4 `session-title` wakes the main thread once per open terminal for
  nothing** (checked). Drop it in `WebmuxSurfaceView.eventCallback` before
  copying; also the 75 ms `SET_TITLE` timer nobody reads.
- [ ] **3.5 A file change refetches and redraws everything** (checked;
  27–41 % of a core at 8 changes/s in a probe). `FilesPaneView.rerender`
  always calls `pv.load`. At most one refresh a second, preview only when
  its own directory changed; measure column widths only when entries change.
- [ ] **3.6 File panes do not pause out of view or occluded** (checked).
  `FilesPane` has no `setInView`.
- [ ] **3.7 Hidden terminals stream at full rate** (checked; saving not
  measured). A `visibility` client frame; `serve` merges output for hidden
  sessions for up to about 1 s. Batch, do not stop: the client answers
  terminal queries. Host, fork and Swift; old hosts ignore the frame.
- [ ] **3.8 The 5 s probe runs even while data flows** (checked). Skip it when
  data arrived within the interval, align the hosts, slow down in the
  background. After 2.2.
- [ ] **3.9 Host events pull the scroll position back in a file pane**
  (reported; F-63/F-64 say so, so a change is a deviation).

## 4. Performance

- [ ] **4.1 Live resize reflows every terminal, seen or not** (reported), at
  up to 40 Hz. Hold off-screen panes until the end; skip equal grids.
- [ ] **4.2 Where do 1.1 GB go?** Profile a dev build with many panes before
  changing anything.
- [ ] **4.3 Link detection on every mouse move** (reported): cache per cell.
- [ ] **4.4 Unfocused panes: group opacity plus an overlay** (reported, cost
  not measured). One overlay gives the same pixels.

## 5. Maintainability

- [ ] **5.1 CI**: none found. At least the pure targets on macOS.
- [ ] **5.2 GhosttyKit staleness** (checked): `make mac-client` rebuilds it
  only if it is missing. Stamp and check the fork commit.
- [ ] **5.3 Split `FilesPaneView`** (1248 lines): `DirectoryStore`,
  `DirectoryWatcher`, `FilesTransfers`, `PreviewLoader`. Let 1.4, 1.5 and
  3.5 drive it.
- [ ] **5.4 Split `WorkspaceView`** (1036 lines): `StripScroller`,
  `StripAnimator`, items, input. `StripGeometry.revealTarget` is tested but
  the view has its own copy (reported).
- [ ] **5.5 Tests for the untested rules** (reported): `HostHub`'s reveal and
  fallback, resume during a retry or a deploy, zero-size views.
- [ ] **5.6 Dead code**: `WebSocketClient.swift` (tests only), unused
  notifications in the wrapper, the root Node host (decide first).
- [ ] **5.7 `WebmuxFiles` depends on `WebmuxWorkspace` without importing it**
  (checked). Drop it from `Package.swift`.
- [ ] **5.8 The wrapper's origin commit in the file headers is unreachable**
  (reported), and upstream fix `4edde79c0` is missing.
- [ ] **5.9 Docs that disagree with the code** (reported): Network.framework
  in `macos-client.md` and `Package.swift`, deviation 26 "no pills", "three
  edits" to Ghostty, `GET /api/health`, test counts. Move the phases and
  the Status table out of the contract.

## Decisions for Ken

- [ ] Is Electron still the behaviour spec, or can it be frozen? Rule 3 of
  `macos-client.md` says spec; recent Mac work follows the GTK client.
- [ ] Delete the root Node host (`server.js`, `ptyhost.js`)?
- [ ] 3.7 changes the host protocol (additive).

## Not worth doing

Looked at and rejected: sharing the Zig logic with Swift through GhosttyKit,
URLSession for the host client (no unix sockets), per-message compression,
merging the connection threads, dropping all-panes-attached (deviation 6).
