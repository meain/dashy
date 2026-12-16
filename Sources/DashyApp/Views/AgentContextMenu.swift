import DashyCore
import SwiftUI

struct AgentContextMenu: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        if !agent.isSubagent && agent.record.plannedPrompt == nil {
            if agent.state == .unread {
                Button("Mark as Read") { agent.markRead() }
                SwiftUI.Divider()
            } else if agent.state == .idle {
                Button("Mark as Unread") { agent.markUnread() }
                SwiftUI.Divider()
            }
        }
        Button("Review Changes") { model.select(agent.id); model.toggleReview() }
        Button("Toggle Terminal") { model.select(agent.id); model.toggleTerminal(agent) }
        Button("Open in Terminal App") { model.openInTerminalApp(agent) }
        Button("Reveal in Finder") { model.revealInFinder(agent.record.cwd) }
        Button(model.logTitle(agent)) { model.openLog(agent) }
        Button("Copy Agent Details") {
            let r = agent.record
            let text = "Title: \(r.title)\nDashy ID: \(r.id.uuidString)\nSession ID:\(r.sessionId ?? "none")"
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        SwiftUI.Divider()
        if agent.isWorking { Button("Cancel Turn") { agent.stopTurn() } }
        Button(agent.status == .ready ? "Restart" : "Resume") { model.store.restart(agent) }
        if !agent.isSubagent && agent.record.plannedPrompt == nil && agent.record.sessionId != nil {
            Button("Compact Now") { model.compact(agent) }.disabled(!agent.canCompactNow && agent.status == .ready)
            if let mark = agent.record.compactions?.last(where: { agent.canUndoCompaction($0.id) }) {
                Button("Undo Compaction (\(mark.at.formatted(date: .omitted, time: .shortened)))") {
                    model.undoCompaction(agent, id: mark.id)
                }
            }
            if let mark = agent.record.compactions?.last(where: { agent.canRedoCompaction($0.id) }) {
                Button("Redo Compaction") { model.redoCompaction(agent, id: mark.id) }
            }
            Button(agent.record.noIdleCompaction == true ? "Compact This Agent When Idle" : "Don't Compact This Agent When Idle") {
                agent.record.noIdleCompaction = agent.record.noIdleCompaction == true ? nil : true
                model.store.save()
            }
        }
        if !agent.isSubagent && agent.record.plannedPrompt == nil { Button("Fork to New Card") { model.fork(agent) } }
        if !agent.isSubagent {
            if agent.record.plannedPrompt != nil, agent.status != .ready {
                Menu("Start at") { StartAtItems(agent: agent) }
            } else if agent.record.isSnoozed {
                Button("Unsnooze") { model.store.unsnooze(agent.id) }
            } else {
                Menu("Snooze") {
                    Button("Until Next Message") { model.store.snooze(agent.id, until: .nextMessage) }
                    Button("Until Done") { model.store.snooze(agent.id, until: .done) }
                    Button("For 15 Minutes") { model.store.snooze(agent.id, until: .date(Date().addingTimeInterval(15 * 60))) }
                    Button("For 30 Minutes") { model.store.snooze(agent.id, until: .date(Date().addingTimeInterval(30 * 60))) }
                    Button("For 1 Hour") { model.store.snooze(agent.id, until: .date(Date().addingTimeInterval(3600))) }
                    Button("For 3 Hours") { model.store.snooze(agent.id, until: .date(Date().addingTimeInterval(3 * 3600))) }
                    Button("Until Tomorrow") { model.store.snooze(agent.id, until: .date(SnoozeUntil.tomorrow())) }
                    Button("Until Next Monday") { model.store.snooze(agent.id, until: .date(SnoozeUntil.nextMonday())) }
                    Button("Custom…") { model.snoozingId = agent.id }
                }
            }
            Button(agent.record.isPinned ? "Unpin" : "Pin") { model.store.setPinned(agent.id, !agent.record.isPinned) }
            Button(agent.record.isBookmarked ? "Remove Bookmark" : "Bookmark") { model.store.setBookmarked(agent.id, !agent.record.isBookmarked) }
            Button(agent.record.tag == nil ? "Add Tag…" : "Edit Tag…") { model.taggingId = agent.id }
        }
        SwiftUI.Divider()
        if agent.isWorking && !agent.isSubagent {
            Button(model.archiveWhenDone.contains(agent.id) ? "Cancel Archive When Done" : "Archive When Done") { model.requestArchive(agent) }
            Button("Archive Now (Stop Turn)") { model.archive(agent, removeWorkspace: false) }
        } else {
            Button("Archive") { model.archive(agent, removeWorkspace: false) }
        }
        if agent.record.isolation != .sameDirectory {
            Button("Archive and Remove Workspace") { model.archive(agent, removeWorkspace: true) }
        }
    }
}
