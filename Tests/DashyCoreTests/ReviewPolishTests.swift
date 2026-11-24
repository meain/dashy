import Foundation
import Testing
@testable import DashyCore

// What `jj diff --git` prints for a new empty file, a deletion, a binary change, a pure rename and a mode change.
private let statusDiff = """
diff --git a/.keep b/.keep
new file mode 100644
index 0000000000..e69de29bb2
diff --git a/gone.go b/gone.go
deleted file mode 100644
index fe9d0df5d9..0000000000
--- a/gone.go
+++ /dev/null
@@ -1,3 +0,0 @@
-package audit
-
-func Gone() {}
diff --git a/logo.png b/logo.png
index d9d65335f2..a6a3e7f3ba 100644
Binary files a/logo.png and b/logo.png differ
diff --git a/old_name.go b/new_name.go
rename from old_name.go
rename to new_name.go
diff --git a/run.sh b/run.sh
old mode 100644
new mode 100755
"""

@Test func diffStatusBadgesAndEmptyNotes() {
    let files = Dictionary(uniqueKeysWithValues: DiffParser.parse(statusDiff).map { ($0.path, $0) })
    #expect(files.count == 5)

    let keep = files[".keep"]!
    #expect(keep.badge == "A")
    #expect(keep.emptyNote == "New empty file")

    let gone = files["gone.go"]!
    #expect(gone.badge == "D")
    #expect(gone.emptyNote == nil)   // it has lines

    let logo = files["logo.png"]!
    #expect(logo.isBinary)
    #expect(logo.badge == nil)
    #expect(logo.emptyNote == nil)   // binary files say so themselves

    let renamed = files["new_name.go"]!
    #expect(renamed.badge == "R")
    #expect(renamed.renamedFrom == "old_name.go")
    #expect(renamed.emptyNote == "Renamed, contents unchanged")

    let run = files["run.sh"]!
    #expect(run.badge == nil)
    #expect(run.modeChange == "100644 → 100755")
    #expect(run.emptyNote == "Mode changed 100644 → 100755, contents unchanged")
}

@Test func renameWithModeChangeSaysBoth() {
    let text = """
    diff --git a/a.sh b/b.sh
    old mode 100644
    new mode 100755
    similarity index 100%
    rename from a.sh
    rename to b.sh
    """
    let f = DiffParser.parse(text)[0]
    #expect(f.renamedFrom == "a.sh")
    #expect(f.emptyNote == "Renamed, contents unchanged; mode changed 100644 → 100755")
}

@Test func shellErrorSummaryPicksTheMeaningfulLine() {
    let jj = ShellError(command: "jj log -r @ --no-graph", status: 1,
                        stderr: "Error: There is no jj repo in \".\"\nHint: It looks like this is a git repo. You can create a jj repo backed by it by running this:\njj git init\n")
    #expect(jj.summary == "Error: There is no jj repo in \".\"")

    let git = ShellError(command: "git diff HEAD", status: 128, stderr: "warning: something\nfatal: ambiguous argument 'HEAD'\n")
    #expect(git.summary == "fatal: ambiguous argument 'HEAD'")

    let plain = ShellError(command: "rg x", status: 2, stderr: "first\nlast line\nhint: try again\n")
    #expect(plain.summary == "last line")

    let silent = ShellError(command: "jj diff --git", status: 1, stderr: "  \n")
    #expect(silent.summary == "jj exited 1")

    #expect(ShellError.brief(git) == git.summary)
    struct Other: Error, CustomStringConvertible { var description: String { "other failure" } }
    #expect(ShellError.brief(Other()) == "other failure")
}
