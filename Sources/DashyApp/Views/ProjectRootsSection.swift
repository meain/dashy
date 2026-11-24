import AppKit
import DashyCore
import SwiftUI

/// Settings → Agents → Project roots: the folders the New Agent project picker (and the phone's project
/// list) scans for git and jj repos, each two levels deep.
struct ProjectRootsSection: View {
    @Environment(AppModel.self) private var model
    @ViewState private var typed = ""

    private var roots: [String] { model.store.settings.projectRoots ?? [Format.tildify(ProjectIndex.defaultRoot)] }

    var body: some View {
        Section("Project roots") {
            ForEach(roots, id: \.self) { root in
                HStack(spacing: 8) {
                    Text(root).font(Typo.mono(size: 12)).lineLimit(1).truncationMode(.middle)
                    if !Self.exists(root) {
                        Text("missing, skipped").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Button("Remove") { set(roots.filter { $0 != root }) }
                        .buttonStyle(.dashy).controlSize(.small)
                }
            }
            if roots.isEmpty {
                Text("No roots: the picker offers recent projects and typed paths only.")
                    .font(Typo.ui(size: 12)).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                // A grouped Form right-aligns a labelled field; this one has no label.
                FieldBox(prompt: "~/worksapces", text: $typed, mono: true)
                    .labelsHidden().multilineTextAlignment(.leading)
                    .onSubmit { add(typed) }
                Button("Add") { add(typed) }
                    .buttonStyle(.dashy).controlSize(.small)
                    .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Choose…") { choose() }.buttonStyle(.dashy).controlSize(.small)
                if model.store.settings.projectRoots != nil {
                    Button("Reset") { model.store.settings.projectRoots = nil }
                        .buttonStyle(.dashyBorderless).controlSize(.small)
                        .help("Back to ~/dev alone")
                }
            }
            Text("The project picker and the phone's project list offer git and jj repos up to two folders below each root (`~/dev/<group>/<repo>`). Missing folders are skipped. Recent projects and typed paths work wherever they are.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private static func exists(_ root: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: (root as NSString).expandingTildeInPath, isDirectory: &isDir) && isDir.boolValue
    }

    private func set(_ list: [String]) {
        model.store.settings.projectRoots = list
    }

    private func add(_ raw: String) {
        let t = raw.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        let expanded = ((t as NSString).expandingTildeInPath as NSString).standardizingPath
        let entry = Format.tildify(expanded)
        if !roots.contains(where: { (($0 as NSString).expandingTildeInPath as NSString).standardizingPath == expanded }) {
            set(roots + [entry])
        }
        typed = ""
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { add(url.path) }
    }
}
