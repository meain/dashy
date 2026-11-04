# dashy:// links

Links that open Dashy and fill something in: a bookmark that opens a pre-filled New Agent sheet, or a button in an HTML report that puts a follow-up in an agent's message box. A third way in next to the CLI and the phone remote. The link carries its whole definition; nothing is stored in Dashy, and a link never starts or sends anything by itself.

## Grammar

- **`dashy://new?prompt=…`**: opens the New Agent sheet pre-filled. Parameters: `prompt` (required), `project` (folder; `~` is expanded), `isolation` (`same`, `jj`, `git`), `mode` (`default`, `acceptEdits`, `plan`, `auto`), `model` (`default`, `opus`, `sonnet`, `haiku`), `effort` (`default`, `low`, `medium`, `high`, `xhigh`, `max`) and `title`.
  - With a `project` that exists, the sheet opens on the message step with that folder chosen. A missing folder opens the project step with the prompt kept, and the banner says the folder wasn't found.
  - The banner reads "Opened from a link. Check the prompt before starting." and adds, in red, a folder you haven't used before and any mode other than plan or default. An isolation the folder can't do (`jj` in a git repo) is dropped with a note.
  - You start it yourself (⌘↩), or edit anything first. `title` becomes the agent's title.
- **`dashy://quick?prompt=…`**: the ⇧⌘N quick agent. Only `prompt`. It adds the same placeholder card to the Agents grid (see "⇧⌘N quick agent" in architecture.md): the haiku helper picks the folder (it matches a GitHub URL in the text to a local repo by remote), model, mode, effort and isolation, then the card shows the chips for you to change. Use it when the repo isn't known in advance, such as a PR URL from any repo.
  - **Confirm first:** the card starts in the `confirm` phase (`QuickStartJob.fromLink`, titled "From a link: check the prompt"), showing the whole prompt with Run and Cancel. Nothing runs until Run: the helper doesn't see the text, so no cost and no tools. Cancel just removes the card (it doesn't put the text in the panel).
  - **After Run:** the helper picks (haiku, read-only `gh` and web tools, at most $0.25), then the usual countdown, with at least 5 seconds whatever "Quick agent waits" says (even 0) because you haven't seen the pick yet. Start now, the chips and Cancel work as on any quick card.
  - A link doesn't touch the ⇧⌘N panel or the text typed in it. Snapshot scene: `quickstart-link`.
- **`dashy://send?agent=…&text=…`**: selects the agent and appends the text to its message box (on a new line when a draft exists). A banner above the box says "From a link. Review the text, then press ↩ to send." with a Clear button; it goes away once the box is empty. An already open composer updates too.
- **`dashy://open?agent=…[&tab=thread|widgets|files]`**: selects the agent, optionally on a tab.
- **`agent`** is an id, an id prefix of 4+ characters, an exact title or a unique part of a title (`LinkRouter.match`). A missing or ambiguous agent shows the error alert and does nothing.
- **`dashy://pair?…`** stays the Android pairing link. The Mac refuses it with a message.
- **Limits:** `prompt` and `text` at most 8000 characters, every other value 500. Unknown values (a mode, model, effort, isolation or tab not listed above) and unknown actions are refused with an error alert.

## Why it only pre-fills

Any web page, email or generated report can open a `dashy://` link, and an agent runs tools on the Mac. A link that started or sent on its own would be a prompt-injection path (a PR comment rendered into a report could carry a hostile prompt). So `new` always goes through the sheet, `send` through the message box and `quick` through a card that waits for Start, with the full text visible and the risky bits flagged. Rejected alternatives: signed links, presets stored in Dashy, auto-start for plan mode, confirm cards and planned-agent cards. The mockups are in `.martifacts/url-scheme-options.html` and `url-confirm-options.html`.

## Building links: `dashy-cli link`

```sh
dashy-cli link new "prompt" [--project DIR] [--isolation same|jj|git] [--mode M] [--model M] [--effort E] [--title T]
dashy-cli link quick "prompt"
dashy-cli link send AGENT "text"
dashy-cli link open AGENT [--tab thread|widgets|files]
```

- Prints the URL. It needs no running app and changes nothing. A `-` as the prompt or text reads stdin.
- Every value is percent-encoded (everything except letters, digits and `- . _ ~`), then the URL is parsed back with `LinkRouter.parse` and must equal the action. If the app would refuse the link, the CLI prints an error (exit 1) and no URL. A bad `--isolation` is a usage error (exit 2).
- Under `DASHY_DEBUG=1` it prints `dashy-debug://` links.
- **Bookmarks that take a value:** write `%s` in the prompt and title, then `sed 's/%25s/%s/g'` the output so a launcher can substitute it. The result is not a valid URL until substituted. Substitute plain values: a PR URL with `?` or `&` would break the link.
- There is no signing.

## Code

- **Registration:** `scripts/bundle.sh` writes `CFBundleURLTypes` with `URL_SCHEME` (default `dashy`). `make debug-app` sets `URL_SCHEME=dashy-debug`, so Dashy Debug and any `build/` copy never take the release app's links. `make link` installs into /Applications, which registers the scheme with Launch Services; an older running instance has no handler until it is rebuilt and restarted.
- **Receive:** `AppDelegate.application(_:open:)` passes each URL to `AppModel.handleLink`. The store is restored in `AppDelegate.init`, so a link that cold-launches the app is safe to handle.
- **Parse and build:** `DashyCore/Control/LinkRouter.swift` (`parse`, `url(for:)`, `match`), pure and tested in `LinkRouterTests` (fields, limits, refusals, round trips with awkward characters, agent matching).
- **Quick:** `handleLink` adds a `QuickStartJob` with `fromLink = true`; `runQuickStart` starts it paused and `QuickStartCard` shows the link note.
- **New:** `AppModel.linkPrefill` (the parsed `LinkNew`), `newAgentPrefillProject` and `linkStartsAtMessage`; `NewAgentSheet` reads and clears them in `onAppear`, applies the options in `setProject` (so picking another folder keeps them), draws the banner (`linkNotes`) and passes `title` to the request.
- **Send:** `AppModel.linkDrafts` marks agents whose draft came from a link; `ComposerView` shows the banner and syncs the box when `drafts` changes from outside.
- **Snapshot:** `make snapshot SCENE=newlink`.

## Using links

- **Bookmarks:** `- [Start DP ticket](dashy://new?…DP-%s…) #dashy #work @st` in the user's bookmarks file.
- **HTML reports:** `<a href="dashy://send?agent=<own id>&text=…">`. An agent gets its own id from the `whoami` MCP tool. The html-picker skill does this for its "Send to agent" button (`agent` field in its options JSON, `scheme` for Dashy Debug), with copying as the fallback, and its text is capped well under 8000 characters.
- **Skills:** the dashy skill tells agents to build every link with `dashy-cli link` instead of hand-encoding.
- GitHub and Jira strip unknown schemes in rendered markdown. Links work in local HTML, Obsidian, Emacs and launchers.
