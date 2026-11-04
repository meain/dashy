import AppKit
import DashyCore
import SwiftTerm
import SwiftUI

/// A shell tab. The NSView lives here (not in SwiftUI state) so shells survive switching agents.
@MainActor
@Observable
final class ShellTab: Identifiable {
    let id = UUID()
    @ObservationIgnored let view: LocalProcessTerminalView
    @ObservationIgnored private let delegate = ShellDelegate()
    let cwd: String
    var title: String
    var exited = false

    init(title: String, cwd: String) {
        self.title = title
        self.cwd = cwd
        view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
        view.configureNativeColors()
        view.font = FontSettings.shared.nsMono(size: 12)
        delegate.tab = self
        view.processDelegate = delegate
        start()
    }

    func start() {
        exited = false
        var env = ShellEnvironment.shared.base
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Dashy"
        // Apps launched from Finder often have no locale; shells then fall back to ASCII.
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let execName = "-" + URL(fileURLWithPath: shell).lastPathComponent // login shell
        view.startProcess(executable: shell, args: [], environment: env.map { "\($0.key)=\($0.value)" },
                          execName: execName, currentDirectory: cwd)
    }

    func restart() {
        view.resetToInitialState()
        start()
    }

    func terminate() {
        view.process?.terminate()
    }
}

final class ShellDelegate: NSObject, LocalProcessTerminalViewDelegate {
    weak var tab: ShellTab?
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func processTerminated(source: TerminalView, exitCode: Int32?) {
        Task { @MainActor [weak self] in self?.tab?.exited = true }
    }
}

/// Read-only terminal for an agent's Bash tool call; replays streamed output with ANSI colours.
@MainActor
final class AgentOutputTab {
    let toolId: String
    let view: TerminalView
    private var fed = 0

    init(toolId: String) {
        self.toolId = toolId
        view = TerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
        view.configureNativeColors()
        view.font = FontSettings.shared.nsMono(size: 12)
    }

    func update(_ output: String) {
        let s = output.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
        let chars = Array(s.unicodeScalars)
        if chars.count < fed { view.resetToInitialState(); fed = 0 }
        guard chars.count > fed else { return }
        var piece = String.UnicodeScalarView()
        piece.append(contentsOf: chars[fed...])
        view.feed(text: String(piece))
        fed = chars.count
    }
}

@MainActor
@Observable
final class TerminalManager {
    static let shared = TerminalManager()
    private(set) var shells: [UUID: [ShellTab]] = [:]
    var selected: [UUID: String] = [:] // agent → tab key ("shell:<uuid>" or "agent:<toolId>")
    @ObservationIgnored private var agentTabs: [String: AgentOutputTab] = [:]
    @ObservationIgnored weak var model: AppModel?

    func tabs(for agent: AgentSession) -> [ShellTab] {
        if shells[agent.id] == nil { newShell(for: agent) }
        return shells[agent.id] ?? []
    }

    @discardableResult
    func newShell(for agent: AgentSession) -> ShellTab {
        let n = (shells[agent.id]?.count ?? 0) + 1
        let shell = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh").lastPathComponent
        let tab = ShellTab(title: n == 1 ? shell : "\(shell) \(n)", cwd: agent.record.cwd)
        shells[agent.id, default: []].append(tab)
        selected[agent.id] = "shell:\(tab.id)"
        return tab
    }

    func close(_ tab: ShellTab, agent: AgentSession) {
        tab.terminate()
        shells[agent.id]?.removeAll { $0.id == tab.id }
        if selected[agent.id] == "shell:\(tab.id)" { selected[agent.id] = shells[agent.id]?.last.map { "shell:\($0.id)" } }
    }

    func agentTab(_ tool: ToolCallState) -> AgentOutputTab {
        let t = agentTabs[tool.id] ?? AgentOutputTab(toolId: tool.id)
        agentTabs[tool.id] = t
        t.update(tool.terminalOutput ?? "")
        return t
    }

    /// Gives the agent's selected shell the keyboard, once SwiftUI has put its view in the window.
    func focus(_ agent: AgentSession) {
        let tabs = tabs(for: agent)
        let key = selected[agent.id]
        let tab = tabs.first { "shell:\($0.id)" == key } ?? tabs.first
        guard let view = tab?.view else { return }
        Task { @MainActor in
            for _ in 0..<10 {
                if let w = view.window { w.makeFirstResponder(view); return }
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
    }

    func closeAll(for agentId: UUID) {
        for t in shells[agentId] ?? [] { t.terminate() }
        shells[agentId] = nil
    }
}

struct TerminalDrawer: View {
    let agent: AgentSession
    var popped = false
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @ViewState private var dragStart: CGFloat?
    private var manager: TerminalManager { TerminalManager.shared }

    /// Recent Bash tool calls become read-only "agent" tabs.
    private var agentTools: [ToolCallState] {
        Array(agent.orderedTools.filter { $0.toolName == "Bash" || ($0.kind == .execute && $0.terminalOutput != nil) }.suffix(4))
    }

    var body: some View {
        let shells = manager.tabs(for: agent)
        let selection = manager.selected[agent.id] ?? shells.first.map { "shell:\($0.id)" } ?? ""
        VStack(spacing: 0) {
            if !popped {
                Capsule().fill(Palette.line).frame(width: 40, height: 4).padding(.vertical, 5)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
                    // Global coordinates: the handle moves with the height, so a local translation would jitter.
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { g in
                        let s = dragStart ?? model.terminalHeight
                        dragStart = s
                        model.terminalHeight = min(900, max(140, s - g.translation.height))
                    }.onEnded { _ in dragStart = nil })
            }
            HStack(spacing: 2) {
                ForEach(shells) { t in
                    tabButton(t.title, key: "shell:\(t.id)", selection: selection, closable: shells.count > 1) {
                        manager.close(t, agent: agent)
                    }
                }
                ForEach(agentTools) { t in
                    tabButton(String((t.command ?? t.title).prefix(28)), key: "agent:\(t.id)", selection: selection,
                              badge: t.isRunning ? "running" : "agent")
                }
                Button { manager.newShell(for: agent) } label: { Image(systemName: "plus") }
                    .buttonStyle(.dashyBorderless).padding(.horizontal, 6)
                    .keyboardShortcut("t", modifiers: .command)
                Spacer()
                Text(Format.tildify(agent.record.cwd)).font(Typo.ui(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.head)
                if agent.record.isolation != .sameDirectory {
                    Pill(text: "\(agent.record.isolation == .jjWorkspace ? "jj ws" : "worktree") \(agent.record.workspaceName ?? "")", style: .mono)
                }
            }
            .padding(.horizontal, 10).padding(.top, 4)
            Divider()

            Group {
                if selection.hasPrefix("agent:"), let t = agentTools.first(where: { "agent:\($0.id)" == selection }) {
                    TerminalHost(view: manager.agentTab(t).view)
                } else if let t = shells.first(where: { "shell:\($0.id)" == selection }) ?? shells.first {
                    TerminalHost(view: t.view)
                        .overlay {
                            if t.exited {
                                VStack(spacing: 8) {
                                    Text("Shell exited").foregroundStyle(.secondary)
                                    HStack {
                                        Button("Restart") { t.restart() }.buttonStyle(.dashyProminent)
                                        if shells.count > 1 { Button("Close tab") { manager.close(t, agent: agent) } }
                                    }
                                }
                                .padding(16)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color(nsColor: .textBackgroundColor))

            Divider()
            HStack(spacing: 8) {
                Kbd("⌃`"); Text("toggle ·")
                Kbd("⌘T"); Text("new tab ·")
                Kbd("⇧⌘T"); Text("pop out")
                Spacer()
                Button { sendSelection(selection: selection, shells: shells) } label: { Text("Send selection to agent") }
                    .controlSize(.small)
                Button("Open in Terminal App") { model.openInTerminalApp(agent) }.controlSize(.small)
                if !popped {
                    Button { model.terminalOpen.remove(agent.id); openWindow(id: "terminal", value: agent.id) } label: {
                        Image(systemName: "rectangle.portrait.and.arrow.right")
                    }
                    .buttonStyle(.dashyBorderless).help("Pop out")
                }
            }
            .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.vertical, 6)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .top) { if !popped { Divider() } }
        .onAppear { manager.model = model }
    }

    private func tabButton(_ title: String, key: String, selection: String, closable: Bool = false, badge: String? = nil,
                           close: (() -> Void)? = nil) -> some View
    {
        let on = key == selection
        return HStack(spacing: 5) {
            Text(title).font(Typo.ui(size: 12, weight: on ? .medium : .regular)).lineLimit(1)
            if let badge { Pill(text: badge, style: .done) }
            if closable, let close {
                Button(action: close) { Image(systemName: "xmark").font(Typo.ui(size: 8, weight: .bold)) }
                    .buttonStyle(.dashyBorderless)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(on ? Color(nsColor: .textBackgroundColor) : .clear, in: UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6))
        .foregroundStyle(on ? .primary : .secondary)
        .contentShape(Rectangle())
        .onTapGesture { manager.selected[agent.id] = key }
    }

    private func sendSelection(selection: String, shells: [ShellTab]) {
        var text: String?
        if selection.hasPrefix("agent:"), let t = agentTools.first(where: { "agent:\($0.id)" == selection }) {
            text = manager.agentTab(t).view.getSelection() ?? t.terminalOutput
        } else if let t = shells.first(where: { "shell:\($0.id)" == selection }) ?? shells.first {
            text = t.view.getSelection()
        }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        agent.send("Here's some terminal output from \(Format.tildify(agent.record.cwd)):\n```\n\(text.prefix(20000))\n```")
    }
}

/// Hosts a long-lived NSView; reparents it into whichever SwiftUI container is showing it.
struct TerminalHost: NSViewRepresentable {
    let view: NSView
    /// Read in the SwiftUI body so font setting changes re-run updateNSView.
    var font: NSFont = FontSettings.shared.nsMono(size: 12)

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if view.superview !== container { attach(to: container) }
        if let t = view as? TerminalView, t.font != font { t.font = font }
    }

    private func attach(to container: NSView) {
        container.subviews.forEach { $0.removeFromSuperview() }
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }
}

/// Pop-out window showing an agent's terminals.
struct TerminalWindow: View {
    let agentId: UUID?
    @Environment(AppModel.self) private var model

    var body: some View {
        if let a = model.store.agent(agentId) {
            TerminalDrawer(agent: a, popped: true)
                .navigationTitle("\(a.title) — Terminal")
                .frame(minWidth: 600, minHeight: 300)
                // While popped out, the drawer stays hidden so a shell view is only ever in one place.
                .onAppear { model.poppedOut.insert(a.id); model.terminalOpen.remove(a.id) }
                .onDisappear { model.poppedOut.remove(a.id) }
        } else {
            Text("Agent not found").foregroundStyle(.secondary).frame(minWidth: 400, minHeight: 200)
        }
    }
}
