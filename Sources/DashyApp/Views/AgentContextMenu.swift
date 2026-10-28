import DashyCore
import SwiftUI

struct AgentContextMenu: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("Open Full Window") { model.expand(agent) }
        Button("Review Changes") { model.select(agent.id); model.toggleReview() }
        Button("Toggle Terminal") { model.select(agent.id); model.toggleTerminal(agent) }
        Button("Open in Terminal App") { model.openInTerminalApp(agent) }
        Button("Reveal in Finder") { model.revealInFinder(agent.record.cwd) }
        Button("Open Log") { model.openLog(agent) }
        Divider()
        if agent.isWorking { Button("Cancel Turn") { agent.cancel() } }
        Button(agent.status == .ready ? "Restart" : "Resume") { model.store.restart(agent) }
        if !agent.isSubagent && agent.record.plannedPrompt == nil { Button("Fork") { model.fork(agent) } }
        if !agent.isSubagent {
            Button(agent.record.isPinned ? "Unpin" : "Pin") { model.store.setPinned(agent.id, !agent.record.isPinned) }
            Button(agent.record.isBookmarked ? "Remove Bookmark" : "Bookmark") { model.store.setBookmarked(agent.id, !agent.record.isBookmarked) }
            Button(agent.record.tag == nil ? "Add Tag…" : "Edit Tag…") { model.taggingId = agent.id }
        }
        Divider()
        Button("Archive") { model.archive(agent, removeWorkspace: false) }
        if agent.record.isolation != .sameDirectory {
            Button("Archive and Remove Workspace") { model.archive(agent, removeWorkspace: true) }
        }
    }
}
