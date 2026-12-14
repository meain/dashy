# AGENTS.md

Dashy is a native macOS (SwiftUI) app for running many Claude Code agents at once. It talks to Claude Code over ACP through `@agentclientprotocol/claude-agent-acp`, with one shared adapter process and one session per agent.

## Commands

```sh
make adapter    # once: install the pinned adapter
make build      # debug build (app, dashy-cli, DashyCore)
make test       # unit tests
make open       # open build/Dashy.app (run make app first)
make debug-open # build and start Dashy Debug next to the running Dashy
make link       # release bundle, linked into /Applications and ~/.local/bin (dashy, dashy-cli)
make snapshots  # render UI scenes to build/shots/*.png (inspect with Read)
make e2e        # real-agent end-to-end check (haiku, cents)
```

From Claude Code, run swift, make, npm, open and osascript with `dangerouslyDisableSandbox: true`.

## Rules

- **Commit as you go with jj.** After each verified change, run `jj describe --stdin < /tmp/msg.txt && jj new`. Keep it to one logical change, with a short subject. No Co-Authored-By, and never push.
- **After app changes:** build, run `make test`, then commit. **Never quit or relaunch Dashy without asking first**: the user may be working inside Dashy, and quitting it kills their running agents. Ask, or tell them to run it.
- **Look at a UI change before saying it works.** Run `dashy-cli debug shot OUT.png` against the debug instance (`make debug-open` first; it screenshots and clicks from inside the app, no Screen Recording or Accessibility needed, see testing-and-debugging.md) and open the PNG with Read; if you couldn't, say "not verified visually". Don't stop at a screenshot: use the same channel to test the feature itself. `debug click X Y`, `debug type TEXT` and `debug key cmd+k` (or any chord) walk through the flow you changed (open the panel, type, press the shortcut, click the button), with a shot after each step, and `debug windows` lists what's open. Prefer this to asking the user to try it. It can't drive native menus, popovers, drags, scrolling or hover; say so when your change depends on those.
- **Test UI changes with snapshots, and look at them.** `make snapshot SCENE=<scene>` (or `make snapshots`) renders scenes offscreen and silently to `build/shots/*.png`; open them with Read to check layout, spacing and scrolling before asking the user to try the app. If no scene shows the case you changed, add one in `Snapshot.swift`/`Fixtures.swift`. Snapshots can't show window chrome or live-only state. See [docs/agents/testing-and-debugging.md](docs/agents/testing-and-debugging.md).
- **Opening a new instance:** the user often works on Dashy from inside another Dashy, so anything you launch as a child of your own process dies when the old instance is quit. Run `make app`, then start the new build detached from you (`nohup build/Dashy.app/Contents/MacOS/dashy >/dev/null 2>&1 &` inside a subshell, so it isn't in your process group), and confirm it's up with `pgrep -fl 'Dashy.app/Contents/MacOS/dashy'`. A raw launch opens behind other windows; leave it there and don't bring it forward unless the user asks (that steals focus from their work), and tell them it's running. Don't use a plain `open` (or `make open`) for this, since it ties the new app's life to yours; the user runs `make app` then `make open` themselves.
- **Debug instance:** to try a build next to the user's primary Dashy, run `make debug-open` (needs `dangerouslyDisableSandbox: true`). It builds "Dashy Debug" (`build/Dashy Debug.app`, debug config, bundle id `dev.meain.dashy.debug`), starts it detached and leaves it behind the user's windows (no focus steal); it quits nothing. It has its own data folder (`~/Library/Application Support/dashy-debug`: separate `state.json`, remote devices and control socket) and logs (`~/Library/Logs/dashy-debug`), so it starts empty, never fires the primary's schedules and can't clash with its agents; only the adapter install and Claude's session logs are shared. It differs in a faintly warm window background and a small `debug` label (`DashyPaths.isDebugInstance`: that bundle id or `DASHY_DEBUG=1`). Drive it with `DASHY_DEBUG=1 dashy-cli ...` (its socket is `control-debug.sock`; plain `dashy-cli` still targets the primary). Start agents in it to test; tell the user to quit it when done. Prefer this over "Opening a new instance" above when they say "open a debug instance".
- **Keep the docs current as you go.** When a change adds, removes or alters a user-visible feature, a shortcut, a `dashy-cli` command, a `dashy` MCP tool, a setting or a snapshot scene, update in the same commit: `docs/features.md` (features), `docs/keyboard.md` (shortcuts), `docs/development.md` (CLI and scene lists), and the README only when its short overview changes and the matching `docs/agents/*.md` page (architecture.md for code and UI model, remote-control.md for CLI, MCP and schedules). Add a line to "After M11" in `docs/plan.md` for larger features. Skip it for pure refactors and bug fixes that change no documented behaviour.
- **Never use `@State`; use `@ViewState`.** The SDK's `@State` macro needs Xcode, and only CommandLineTools is installed. Always build with `--build-system native`.
- **Never use `.font(.system…)` or native button, segmented or checkbox styles.** Use `Typo.ui/mono` and the Dashy styles in `Theme.swift`, so the user's font settings apply.
- **Icons in one row must look the same size.** SF Symbols fill their frame differently (a boxed arrow reads smaller than a cross at the same point size), so equal frames are not enough. After adding or changing icons, look at them side by side in a screenshot and tune `opticalScale` in `Icon.swift` per symbol until they match. Never fix it with a one-off `.frame` or `.font` at the call site. See the Icons note in [docs/agents/architecture.md](docs/agents/architecture.md).
- **Never put `.fixedSize(horizontal:false, vertical:true)` on wrapping text, or a vertical `Divider` in a card.** Both cause an AppKit constraint-loop crash or a stretched layout.
- **Design for the mouse as well as the trackpad.** A wheel mouse sends only vertical scroll deltas (no horizontal, no pinch), so anything that only works with a two-finger gesture is dead for it. Every horizontal-only `ScrollView` (tab bars, chip strips, thumbnails) gets `.wheelScrollsHorizontally()` (in `AgentTabs.swift`); give hover, drag and zoom a click, button or key route too.
- **Bare-key shortcuts go through `KeyRouter`**, never a modifier-less `.keyboardShortcut`.
- **Images go to the Media issue, not the repo.** Upload screenshots and other media with `gh image --repo meain/dashy <file>` (needs `dangerouslyDisableSandbox: true`), add them to the Media issue (meain/dashy#1), and put only the `user-attachments` URL in the README, release notes or docs. Never commit new image files.
- **Naming:** the product is "Dashy" (capital D). Paths and identifiers stay lowercase.
- **Layout:** Overview is the only screen. The right pane is a compact Focus that runs the full window height, double-click opens full-window, and starting an agent must not leave Overview. Agents, Schedules, Bookmarks and Archived are tabs (modes) in the Overview header, followed by State, Project and Sort filters, not screens; the runs of a schedule are ordinary agents that show everywhere, marked with a clock.
- **Inline images work in Dashy's markdown.** A line that is only `![alt](src)` renders as an image in the chat, notes preview, board and widgets; `src` is an `https://` URL, a `file://` URL or an absolute path (`~` works). Clicking one opens the image viewer; the source path or URL shows above it. User messages render them too. A ` ```mermaid ` block renders as a diagram (it opens in the viewer too) with the pele renderer bundled in the app (`Vendor/pele`, no install; the Android build still takes mermaid.js from `make mermaid`). Agents can use both in a reply instead of `show_file`. Inline `![]()` inside a sentence stays text, and the clipboard HTML keeps only remote images.
- **Only show true numbers.** The adapter's cost is cumulative per session, so there's no daily total.

## Details (read the one you need)

- [docs/agents/toolchain.md](docs/agents/toolchain.md): the CommandLineTools-only build, SwiftUI/AppKit traps, fonts and controls, keyboard handling, and quirks of the user's machine (gitconfig, PATH).
- [docs/agents/acp.md](docs/agents/acp.md): adapter install and env, the capabilities we send, sessions and config options, the update and request shapes (permissions, AskUserQuestion, subagents, Bash output).
- [docs/agents/sessions-and-vcs.md](docs/agents/sessions-and-vcs.md): Claude Code session-log previews, `state.json`, jj/git behaviour, workspaces and the async `Shell`.
- [docs/agents/links.md](docs/agents/links.md): `dashy://` links (new, send, open), `dashy-cli link`, the trust rules and the code map.
- [docs/agents/remote-control.md](docs/agents/remote-control.md): the control socket, `dashy-cli` remote commands (agents, new, send, wait, fork, delete), and scheduled agents.
- [docs/agents/remote-protocol.md](docs/agents/remote-protocol.md): the phone remote (`DashyCore/Remote/`, Settings → Remote, the Android app in `android/`): the wire protocol, commands, events and security rules. [docs/agents/remote-tailscale.md](docs/agents/remote-tailscale.md): using it away from home over Tailscale.
- [docs/agents/testing-and-debugging.md](docs/agents/testing-and-debugging.md): unit tests, snapshot scenes, `dashy-cli` commands, debugging the live app, and sub-agent test passes.
- [docs/agents/architecture.md](docs/agents/architecture.md): the code map and the UI state model (selection, expanded view, drafts).
- [docs/design-proposals/index.md](docs/design-proposals/index.md): parked, mocked-up ideas, one folder each with a `proposal.md` (YAML status frontmatter) and supporting files. **Only change this folder after the user explicitly approves**; new proposals do not land there until asked (draft in `.martifacts`).
- [docs/design/design.md](docs/design/design.md): product design and decisions. [docs/plan.md](docs/plan.md): the original milestones and what each test pass fixed.

## Known gaps

- Turns in progress stop when the app quits (no helper process). Sessions resume when you send a message.
- Turn-to-commit linking is a timestamp heuristic. git's "changed since review" has no range-diff matching.
- Menus and the window title use the system font.
- The latest UI changes (Overview tabs and filters, our own traffic lights, plan approval, attachments and drops, bookmarks, schedules UI) were checked with snapshots, tests and the live app, but not by a separate test pass. Snapshots can't show window chrome.
