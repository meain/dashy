import Foundation

/// `!` shell commands from the phone. This runs arbitrary code on the Mac, so every check is made here and nothing
/// the phone sends is trusted: the device's switch (off unless the Mac's Settings turned it on), the agent (a
/// read-only subagent thread or a folderless agent never runs one) and the command itself. The run is the Mac's own
/// (`AgentStore.runShell`, zsh in the agent's folder with the 120 s limit, output to the agent or kept for the
/// next message), and the full command is written to remote-audit.log, refusals included.
@MainActor
extension RemoteHost {
    /// `shell {agent, text, keep?}`: `text` is the whole prompt including its leading `!`. Answers at once; the
    /// run's card appears in the thread when it finishes (up to two minutes later).
    func shell(_ s: AgentSession, _ args: JSONValue, device: RemoteDevice) throws -> JSONValue {
        let text = args["text"]?.stringValue ?? ""
        func refuse(_ why: String) -> ControlError {
            audit(device.name, "shell REFUSED (\(why)) in \(s.title): \(text)", limit: 4000)
            return ControlError(why)
        }
        // The switch is read fresh: it may have changed since this connection said hello, or the device been revoked.
        guard devices.all.first(where: { $0.id == device.id })?.shellEnabled == true else {
            throw refuse("Shell commands are off for this phone. Turn them on for it in Settings → Remote on the Mac.")
        }
        guard !s.isSubagent else { throw refuse("A subagent thread is read-only") }
        var isDir: ObjCBool = false
        guard !s.record.cwd.isEmpty, FileManager.default.fileExists(atPath: s.record.cwd, isDirectory: &isDir), isDir.boolValue else {
            throw refuse("This agent has no folder to run in")
        }
        guard let command = BangShell.command(in: text) else { throw refuse("Not a shell command (it must start with ! and have a command)") }
        guard s.runningShell == nil else { throw refuse("A shell command is already running") }
        let keep = args["keep"]?.boolValue ?? false
        audit(device.name, "shell\(keep ? " (keep)" : "") in \(s.title) [\(s.record.cwd)]: \(command)", limit: 4000)
        store.runShell(command, in: s, send: !keep)
        return ["running": true]
    }
}
