import Foundation

/// Which changed files are generated (lockfiles, codegen output), so Review can dim them.
public enum GeneratedFiles {
    private static let names: Set<String> = [
        "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "Cargo.lock", "Gemfile.lock", "poetry.lock", "uv.lock",
        "go.sum", "Package.resolved", "Podfile.lock", "composer.lock", "flake.lock", "bun.lockb", "mix.lock",
    ]
    private static let suffixes = [".pb.go", ".pb.swift", "_pb2.py", "_pb2_grpc.py", ".min.js", ".min.css", ".generated.swift"]
    private static let infixes = ["_generated.", ".generated.", "_gen.", ".gen."]

    /// Name-only guess, for repos without git attributes.
    public static func looksGenerated(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        if names.contains(name) { return true }
        if suffixes.contains(where: { name.hasSuffix($0) }) { return true }
        if infixes.contains(where: { name.contains($0) }) { return true }
        return path.split(separator: "/").contains("__generated__")
    }

    /// The subset of `paths` (repo-relative) that is generated: `linguist-generated` in .gitattributes
    /// (via `git check-attr`, which also works in colocated jj repos) or a known generated name.
    /// A path marked `-linguist-generated` is never generated.
    public static func detect(root: String, paths: [String]) async -> Set<String> {
        var out = Set(paths.filter(looksGenerated))
        guard !paths.isEmpty, FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent(".git")) else { return out }
        var i = 0
        while i < paths.count {
            let chunk = Array(paths[i..<min(i + 200, paths.count)])
            i += 200
            guard let text = try? await Shell.run("git", ["check-attr", "-z", "linguist-generated", "--"] + chunk, cwd: root, allowFailure: true) else { continue }
            for (path, value) in parse(text) {
                if value == "set" || value == "true" { out.insert(path) } else if value == "unset" || value == "false" { out.remove(path) }
            }
        }
        return out
    }

    /// `git check-attr -z` output: `path NUL attribute NUL value NUL`, repeated.
    static func parse(_ text: String) -> [(path: String, value: String)] {
        let f = text.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        return stride(from: 0, to: f.count - 2, by: 3).map { (f[$0], f[$0 + 2]) }
    }
}
