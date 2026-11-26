# Toolchain and platform gotchas

The machine has **only Apple CommandLineTools** (no Xcode): Swift 6.4, macOS 27 SDK.

- **Build backend:** the default `swiftbuild` backend fails ("Unknown error parsing property list"). Always `swift build --build-system native`; `scripts/*.sh` and the Makefile already do.
- **Tests:** swift-testing isn't on the default search paths with CLT. Use `./scripts/test.sh` / `make test` (adds `-F` and rpath flags), not plain `swift test`.
- **`@State` is unusable:** in this SDK SwiftUI's `@State` is a macro whose plugin ships only with Xcode. Use `@ViewState` (typealias to `SwiftUI.State`, in `Theme.swift`). `@FocusState`, `@Bindable`, `@Environment`, `@Observable` work.
- **Editor errors are noise:** SourceKit shows "Cannot find X in scope" across files. Trust `swift build`.
- **One build per `.build`:** parallel builds (e.g. a sub-agent) need `--scratch-path /tmp/<name>/.build`, or they block on the lock.
- **Sandbox:** from Claude Code, run swift/make/npm/open/osascript with `dangerouslyDisableSandbox: true`.

## AppKit/SwiftUI layout traps

- **Constraint-loop crash** ("needing another Update Constraints in Window pass…"): caused by `.fixedSize(horizontal: false, vertical: true)` on wrapping text in the window. Use explicit heights instead.
- **Stretchy dividers:** a vertical `Divider()` in an `HStack` is height-flexible and stretches cards that have `layoutPriority`. Use a 1pt border overlay instead.
- **Fixed-pitch layouts:** wrap in `ViewThatFits` when the pane might be narrow; see the question card.

## Fonts and controls

- **Font settings:** never `.font(.system(size:…))`. Use `Typo.ui(size:weight:design:)` / `Typo.mono(size:)` (`Typography.swift`). They read `FontSettings.shared`, which is observable and persisted in `AppSettings.uiFontFamily/monoFontFamily/fontScale`. AppKit views use `FontSettings.shared.nsUI/nsMono`. Fixed heights multiply by `FontSettings.shared.scale`.
- **Native controls ignore `.font`:** macOS button styles, segmented pickers, checkboxes and radio groups do. Use `.buttonStyle(.dashy / .dashyProminent / .dashyBorderless)`, `SegmentedPicker`, `DashyCheckboxStyle`, `RadioList` (`Theme.swift`). Window roots apply `.dashyControls()`.
- **System-drawn text:** `Menu` items and the window title can't be restyled.
- **Window chrome:** `HiddenWindowTitle` sets a transparent title bar with full-size content, and every view hides the system toolbar (`.toolbar(.hidden, for: .windowToolbar)`) and ignores the top safe area, so its headers sit beside the traffic lights (74pt leading inset). The system lights are hidden and each header (Overview, `ExpandedTopBar` in chat and Review) draws its own (`HeaderTrafficLights`), because AppKit kept moving the real ones whenever a sheet opened or the window resized; `HiddenWindowTitle` also re-applies after resizes, full-screen changes and sheet closes. With no title bar, headers use `WindowDragRegion` as a background so the window can still be dragged. The offscreen snapshot renderer still draws the toolbar, so check chrome in the live app.

## Keyboard

- **Bare keys:** digits (answer questions), `m`, `c`, `r`, `n`, `j`, `k` (Review: mark file, mark commit, toggle file, next commit, next and previous file) and Esc (leave full window) go through `KeyRouter` (`NSEvent` local monitor). It steps aside when the first responder is an `NSText` or SwiftTerm `TerminalView`. A SwiftUI `.keyboardShortcut` with no modifiers would steal typed keys.
- **Overview grid keys:** `.onKeyPress` handlers check `KeyRouter.textInputFocused`, for the same reason.

## User machine quirks the code must survive

- **gitconfig:** `~/.gitconfig` sets `diff.mnemonicPrefix` (c/ w/ prefixes), a diff-so-fancy pager and a post-commit hook that prints text. `Git` pins `-c diff.mnemonicPrefix=false -c diff.noprefix=false … --no-ext-diff --src-prefix=a/ --dst-prefix=b/`.
- **PATH:** `~/.local/bin/jj` and `~/.local/bin/git` are directories on PATH. `ShellEnvironment.which` only accepts regular files.
- **GUI environment:** GUI launches don't inherit the nix PATH. `ShellEnvironment` resolves it once via `$SHELL -l -c 'printf %s "$PATH"'` (up to 5 s). `Entry.main` starts it on a background thread (`ShellEnvironment.warm()`), and `AgentStore.ensureHost` finds the adapter and spawns it off the main actor, so launch never waits for the shell on the main thread.

## Build speed

- **SwiftTerm is vendored** in `Vendor/SwiftTerm` (1.99.1, MIT) without its build-info plugin and docc-plugin dependency. Those recompiled three plugins on every `swift build` (~2s, even with nothing changed). The generated `SwiftTermBuildInfo.swift` and `SwiftTermTerminfo.swift` are checked in. To update SwiftTerm, copy its `Sources/SwiftTerm` over and regenerate those two files from a normal checkout's plugin output.
- **Measured (8 cores):** debug noop ~1.2s, debug edit 5-7s (one file recompiles; the rest is emit-module, link and codesign), release 55s for an app edit and ~110s for a core edit (whole-module optimization). `-no-whole-module-optimization` and `-gnone` did not help. Use `make debug-open` / `make dev` for iteration and release only for `make link`.
