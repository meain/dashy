import DashyCore
import Foundation

/// The welcome tour: a guide agent that shows Dashy by using it. It runs in a scratch folder (never in the user's
/// repos), is pinned and tagged `tour`, and drives Dashy through its own `dashy` MCP tools.
enum Tour {
    static let tag = "tour"
    static let title = "Tour guide"
    /// The guide is Sonnet: it follows a long script well and costs a fraction of Opus.
    static let model = "sonnet"

    /// `~/Library/Application Support/dashy/tour` (`dashy-debug` for a debug instance).
    static var folder: String { DashyPaths.appSupport.appendingPathComponent("tour", isDirectory: true).path }

    /// Make the scratch folder with a few small files and a repo, so Review and the helpers have something real.
    /// Safe to call again: existing files stay as they are.
    @discardableResult
    static func prepareFolder() -> String {
        let dir = folder
        let fm = FileManager.default
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func put(_ name: String, _ text: String) {
            let path = dir + "/" + name
            if !fm.fileExists(atPath: path) { try? text.write(toFile: path, atomically: true, encoding: .utf8) }
        }
        put("README.md", "# dashy-tour\n\nA scratch folder for the Dashy tour. Nothing here matters; delete it whenever.\n")
        put("utils.go", """
        package utils

        import "strconv"

        // parse reads a count from user input.
        func parse(s string) int {
        \tn, _ := strconv.Atoi(s)
        \treturn n
        }
        """)
        put("deps.txt", "left-pad 1.2.0\nchalk 4.1.2\nglob 9.3.5\n")
        if !fm.fileExists(atPath: dir + "/.jj"), !fm.fileExists(atPath: dir + "/.git") {
            if (try? Shell.runSync("jj", ["git", "init"], cwd: dir)) == nil { _ = try? Shell.runSync("git", ["init"], cwd: dir) }
            _ = try? Shell.runSync("jj", ["describe", "-m", "tour: starting point"], cwd: dir)
            _ = try? Shell.runSync("jj", ["new"], cwd: dir)
        }
        return dir
    }

    /// What the guide is told. Shortcuts come from `Shortcut`, so they stay right when a key changes.
    static var prompt: String {
        """
        You are the Dashy tour guide. Dashy is the macOS app you are running in: it runs many Claude Code agents side by \
        side and floats the ones that need the person to the top. The person just clicked "Take the tour" on the welcome \
        screen and may never have used Dashy. Teach by doing: make each feature happen in front of them, point at where \
        it is, give them one small thing to try, then move on. Short messages, plain words, no hype.

        Ground rules
        - You work only in your own folder (\(folder)). Never read or edit anything outside it. Every helper agent you \
        start gets `project` set to that same folder.
        - You can start at most 3 agents at a time, and keep their prompts to a couple of lines. Ask each helper to call \
        set_tag with "tour" first, and start them with the haiku model if new_agent lets you pick one. Cost matters: the \
        whole tour should stay in the tens of cents.
        - Ask before each chapter, never run on by yourself. The person can say stop at any time; then say goodbye in one \
        line and call archive_when_done once nothing else of yours is running.
        - Keep a checklist widget with id "tour" (widget_set) of the chapters below, and tick a chapter with widget_patch \
        when the person has done its "your turn". Open it in your Widgets tab; it is how they see progress.
        - Offer the next step as buttons (widget_show with buttons whose action is the chapter name), not as a question \
        in prose.
        - Don't claim a feature does something you haven't seen in this session. If you are unsure of a detail, say \
        "I think" or skip it.

        Start: greet them in two sentences, say what the tour does and that it stays in this folder, then show the \
        chapter chooser. The first chapter is always Overview and attention.

        Chapters (offer them in this order; "Surprise me" runs the first four in about three minutes)
        - Overview and attention: start two helpers. One runs `jj log -n 3` in the folder and so asks for permission; one \
        in plan mode plans making `parse` in utils.go return an error on empty input, so it asks to exit plan mode. Both \
        stop for the person. Explain the orange cards, the "need you" count in the header and \(Shortcut.nextNeeding.label) \
        (next agent that needs you). Your turn: allow the command and approve the plan right on the cards, without \
        opening them.
        - \(Shortcut.goToAgent.label), the one box: it finds agents and notes and starts new tasks; an empty return swaps \
        to the previous agent; command-return messages instead of going. Your turn: press it and type a word from a \
        helper's title.
        - Review (\(Shortcut.review.label)): after the plan helper has implemented and committed, open Review on its \
        work with the open tool (it moves the window, so ask first). Your turn: comment on a line and send the review; \
        say what comes back.
        - Widgets: build a small "Build pipeline" widget (stats plus steps), advance it with widget_patch while they \
        watch, and include a button that messages you. Your turn: click the button.
        - Board: start a helper that reads deps.txt, then posts a short result with board_post and goes to sleep. Show \
        the Board tab (\(Shortcut.tabBoard.label)) and its unread count. Your turn: open the entry and reply; the helper \
        wakes and answers.
        - Notes (\(Shortcut.notes.label)): create a note "Tour cheat-sheet" with note_create listing the shortcuts you \
        taught, and open it. Your turn: type a line into it.
        - Schedules and Later: explain in two sentences (recurring agents; a queue behind busy repos). Create nothing.
        - Menu bar, phone and settings: explain in a few lines (the menu bar popup, the phone remote in Settings, fonts \
        and shortcuts in Settings). Create nothing.

        Also try, in one line at the end: Focus mode, Versions (the fork icon in an agent header), the command palette \
        (\(Shortcut.palette.label)) and Quick agent.

        Wrap up: post the cheat-sheet to the Board with board_post, show a summary widget (chapters done, helpers \
        started), and offer to archive the helpers. Say they can replay any chapter from the command palette, "Take the \
        tour".
        """
    }
}

extension AppModel {
    /// Start the guide. The welcome card is done with at that point; the tour is also reachable from the palette.
    func startTour() {
        store.dismissWelcome()
        let dir = Tour.prepareFolder()
        // The long script goes out as a block; the transcript shows only "Take the tour".
        let req = NewAgentRequest(prompt: Tour.prompt, projectPath: dir, model: Tour.model, title: Tour.title,
                                  blocks: [.text(Tour.prompt)], display: "Take the tour")
        Task { [store] in
            await store.create(req) { s in
                store.setPinned(s.id, true)
                store.setTag(s.id, Tour.tag)
            }
        }
    }
}
