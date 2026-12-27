# Intent

The decisions, preferences and direction the maintainer has given while
working on webmux. It records what was chosen and why, so any checkout
(and any agent working in it) can follow it without the conversation that
produced it. Status and how-to belong in the docs (`docs/`, `mac/README.md`);
this file only records what was decided.

Newest entries go at the top of their section. Each one says what was decided,
when, and why. Quotes are the maintainer's own words. When a later decision
reverses an earlier one, edit the earlier entry to say so rather than
deleting it.

## Working conventions

- **Decisions and input go in this file** (2026-11-07). Record the
  maintainer's decisions here, in the same change as the work they shape.
  Don't keep them in an agent's private memory. *Why:* memories "don't travel
  to other checkouts"; this file does.
- **"Commit and push"** lands work on the main line of both repos: `main`
  here, and `webmux-shell` on the fork (`gtk/ghostty`, `puntium/ghostty`).
  Push the fork first, then commit the submodule pointer. (Details in
  CLAUDE.md.)

## Native macOS client

- **The native client is the macOS webmux; Electron will be removed**
  (2026-11-07). The native app keeps the plain name: `webmux.app`, display
  name "webmux", zip `webmux-<version>-arm64-mac.zip`. Its bundle id
  (`me.puntium.webmux.mac`) and its data folder already differ from the
  Electron app's. The Electron app's naming is left alone until it is
  deleted. *Why:* "i will delete the electron version eventually so we can
  leave it."
- **Native client versions continue Electron's numbering, starting at 0.23.0**
  (2026-11-07). That puts the native app after the last Electron release
  (0.22.x). The version lives in `mac/Resources/Info.plist`
  (`CFBundleShortVersionString` and `CFBundleVersion`).
- **Sign with Apple's `codesign` on a Mac, not rcodesign** (2026-11-07).
  The same certificate (`~/.config/webmux/codesign.pem`) is imported once
  per Mac into the login keychain (`make mac-signing-setup`), and
  `make mac-dist` produces a signed zip for other Macs. *Why:* rcodesign
  was only there because the Electron app was signed on Linux. On a Mac the
  native tool is preferred, in keeping with "as native as possible".
  (docs/signing.md › Signing on a Mac)
- **The signing key moved to this Mac** (2026-11-07): the private key used
  on the previous build machine now lives at `~/.config/webmux/codesign.pem`
  here. It stays out of the repository (docs/signing.md › The private key).
- **Goal: signed binaries usable on other Macs** (2026-11-07). The mac
  client should produce an app that can be copied to and run on other
  machines with a stable identity.
- **No PARITY audit** (2026-11-07). The planned audit against
  `gtk/PARITY.md` was dropped: "good enough; I can suggest tweaks from
  here". Don't propose or start it. Improvements come from daily use.
- **Architecture: "option A"** (2026-11-06). A Swift/AppKit shell linked
  against `GhosttyKit.xcframework`, built from the webmux Ghostty fork
  (`gtk/ghostty`, branch `webmux-shell`). The Swift app talks to the host
  itself (WebSocket, Keychain, ssh via Process). The only Zig is the
  Ghostty core, the webmux termio backend and a small `termioBackend` seam
  in the embedded apprt and `ghostty.h`. The pure-Zig `src/webmux/`
  packages are not exposed to macOS; they serve as the behavioural spec,
  together with `gtk/PARITY.md`. *Why:* the client should be "as native as
  possible", sharing code with Linux only where it makes sense. Config UI,
  settings, connections and dialogs are all native AppKit, not shared Zig
  and not copies of the Electron look. Zig is accepted only as the toolchain
  that builds the xcframework. Put logic in Swift by default. Mirror the
  Linux client's structure: a contract doc, a deviations list, and the
  upstream-edits table in `gtk/ghostty/WEBMUX.md`.
