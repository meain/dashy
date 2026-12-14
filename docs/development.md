# Build and develop

Building from source, the Android app, tests, snapshot scenes and `dashy-cli`. Contributor rules live in [AGENTS.md](../AGENTS.md).

## Build from source

Needs the Swift toolchain (Xcode or just the CommandLineTools).

```sh
nix develop                 # node, jj, git
./scripts/install-adapter.sh # pinned claude-agent-acp into ~/Library/Application Support/dashy/adapter
./scripts/bundle.sh          # builds build/Dashy.app (use `release` for an optimised build)
open build/Dashy.app
```

Running from the bundle matters: notifications, the Dock badge and the menu bar item need a bundle identifier.

`make help` lists the shortcuts (`make app`, `make test`, `make debug-open` and so on). `make app` also builds the iroh sidecar (`dashy-iroh`, which lets the phone connect away from home) when `cargo` is on the PATH; without it the phone remote works on the local network only. Rust comes from `nix develop path:iroh`.

## Android app

The phone app lives in `android/`. Nothing outside the repo is needed except the Android SDK, which is not managed by nix:

- Install an Android SDK with platform 34, build-tools 34.0.0 and NDK 27.2.12479018 (for example with `sdkmanager`), at `~/Android/sdk-dashy`. To keep it elsewhere, set `DASHY_ANDROID_SDK` to its path before running the commands below.
- Build and run the unit tests: `cd android && nix develop path:. --command ./gradlew --no-daemon assembleDebug testDebugUnitTest`. The flake provides JDK 17 and Gradle. The APK lands in `android/app/build/outputs/apk/debug/app-debug.apk`; install it with `adb install -r`.
- Optional, for connecting away from home: `nix develop path:iroh --command ../scripts/build-iroh-android.sh` cross-compiles `dashy-iroh` into `android/app/src/main/jniLibs/` (needs the NDK above). It is gitignored, so each checkout builds its own.
- Optional, for mermaid diagrams in the phone's chat: `make mermaid` installs the pinned mermaid.js, which the Android build copies in. Without it the app shows mermaid blocks as code.
- The QR scanner uses Google Play Services (`play-services-code-scanner`), so scanning needs a device with Google Play. Pairing by typing the code and address works without it.

Pair the phone from Settings → Phone remote, or with `dashy-cli remote pair`.

## Development

```sh
./scripts/test.sh                                   # unit tests (swift-testing)
swift build --build-system native                   # everything
.build/debug/dashy --snapshot focus /tmp/focus.png   # render a scene with fixture data
.build/debug/dashy-cli session "Reply with ok" --cwd /tmp/scratch   # dev harness: drive a real agent headlessly
```

Snapshot scenes: `settings` (Settings at rest), `settings-search` ("cache" typed), `settings-defaults`, `settings-env`, `settings-ai`, `settings-links`, `settings-appearance`, `settings-providers` (the Providers page), `model-picker` and `model-picker-search` (the searchable model list at rest and with "gpt 5 fast" typed), `providers-overview` and `providers-sheet` (cards, Agent filter and the ⌥P token with OpenCode on), `settings-voice` (pages with every More and Show me open), `settings-health` and `settings-health-problem` (Settings → Health), `overview`, `versions` (the versions outline, from a card and from a fork of it), `hoverbar` (Copy, Listen and From here side by side), `header` (the pane header at 360, 560 and 900 px, calm and busy), `widgets` (`widgets-open`, `widgets-gallery`), `inline-widget` (a `widget_show` call in the thread, plus the fallback row), `widget-table` (a wrapping table at chat width and stacked at pane width, plus a short state table), `btw` (the /btw card with tool rows and a refused call) and `btw-past` (its Past list), `btw-ask` (the card with an approval for a command), `notes` (`notes-strip`, `notes-search`, `notes-go`, `notes-preview`), `narrow`, `markdown` (rules, numbered and task lists, quotes, tilde fences), `chatcode` (a highlighted code block with its language label and inline-code file links), `pinned`, `budget` (`budget-edit`), `context` (the context breakdown popover), `plannededit`, `quickstart-later` (the quick card with a start time), `later` / `later-open` (planned agents with start times: one inside the last 5 minutes, one waiting in the folded or opened Later section), `bookmarks`, `board` (`board-away`), `snoozed`, `snooze-sheet` (`snooze-month`: the custom snooze picker), `schedules`, `newschedule`, `scheduleedit`, `chatrail` (the chat rail), `focus`, `imageviewer` (`imageviewer-single`, `imageviewer-diagram`), `tabs` (`tabs-background`, `tabs-subagents`, `tabs-links`, `tabs-files`, `tabs-wakeups`), `summary`, `shell` (`!command` cards: one sent as a turn with scrolling output, one added to the context), `chatcards` (a sent review and an agent message as chat cards), `queued` (quiet pill and dimmed queued messages), `afterfree` (a message and a planned agent queued behind a working agent in the same repo), `retry` (Retry banner and the Continue chip), `compaction`, `question`, `plan`, `pendingedit`, `longcommand`, `urlrequest`, `reading`, `voice`, `settings-debugging` (Settings → Debugging with a recorded freeze), `settings-remote` (Settings → Phone remote with iroh only on, two paired phones with and without Shell commands, and the Project roots list), `settings-shortcuts` (Settings → Shortcuts with a conflict, an unassigned key and a rebind), `settings-chat` (the preview the ⓘ beside Chat rail opens), `newagent`, `newagent-message`, `newlink`, `review`, `review-multi`, `review-fold`, `review-find`, `review-cursor` (the keyboard cursor on a hunk, with word-level marks), `review-status`, `files`, `files-peek`, `filepopup` (the file popup, with its Expand button; `filepopup-expanded` after Expand, about 90% of the Dashy window; `filepopup-share` with the Share popover and its QR), `terminal`, `switcher` (`switcher-message`, `switcher-notes`, `switcher-note`, `switcher-question`, `switcher-setting`, `switcher-setting-choice`, `switcher-start`), `palette` (`palette-query`, `palette-confirm`, `palette-filter`), `quickstart`, `quickstart-card`, `quickstart-link`, `menubar`, `menubar-compose`, `menubar-search`, `menubar-more` (the "+N more" row), `nomatch` (Nothing matches with Clear filters), `grouped-project` (`grouped-status`, `grouped-folded`: a grouped sort, the last with a folded section), `archived-empty`, `archived` (archived cards with one highlighted and its transcript), `empty`, `icons` (every icon size and colour role), `effort-capsule` and `effort-capsule-off` (the pane header with a high effort, the setting on and off).
`dashy-cli` has two kinds of commands. Remote control of the running app: `agents`, `show`, `new` (`--resume SESSION_ID` continues a Claude Code session), `send` (both take `--attach`; an archived agent says to `unarchive` it), `wait`, `approve`, `deny`, `stop`, `begin`, `set` (`--model`, `--mode`, `--effort` on a live agent), `rename` (archived agents too), `rewind` (`--entry ID` or `--turn N`, default the last message), `summarize` (`--entry ID` or `--turn N`), `unarchive`, `note` (`list`, `read`, `create`, `edit`, `delete`, `pin`, `archive`), `fork`, `compact`, `btw`, `bookmark`, `pin`, `board`, `tag`, `env`, `archive`, `delete`, `schedule`, `link` (`new`, `quick`, `send`, `open`), `ping`, `remote`, `debug` (`shot`, `click`, `type`, `key`, `windows`: the debug instance only). Dev harness: `handshake`, `prompt`, `session`, `quickask`, `list`, `resume`, `store`, `control`, `shared`, `compactcheck`, and `rewind` and `summarize` without an agent. Run `dashy-cli help` (a bare `dashy-cli` prints it too). An unknown command or a flag the command doesn't take is an error (exit 2), not ignored. Errors go to stderr, also with `--json`, and the exit codes (0 done, 1 failed, 2 usage, 3 needs you, 4 timed out) are the same with `--json`. `--wait` on `new`, `send` and `fork` takes `--timeout SECONDS` like `wait` (default 600). An unknown `--model`, `--mode` or `--effort` is refused instead of quietly running on the default.
Performance: `.build/release/dashy --bench` times the main interactions against your real state (see docs/agents/testing-and-debugging.md).

Notes for this toolchain:

- The default `swiftbuild` backend fails with only CommandLineTools installed, so scripts pass `--build-system native`.
- The macOS 27 SDK implements SwiftUI's `@State` as a macro whose plugin ships only with Xcode. Views use the `@ViewState` alias for the property-wrapper type instead.
- Avoid `.fixedSize(horizontal: false, vertical: true)` on wrapping text inside the split view; it sends AppKit into a constraint-update loop.
