import Foundation

/// OpenCode has no permission modes in ACP, only agents, and an agent carries a `permission` block. Dashy defines
/// four of its own in `OPENCODE_CONFIG_CONTENT` when it starts the opencode process; they appear in the ACP `mode`
/// option next to OpenCode's own `build` and `plan`, and switching between them (also mid-session) is honoured.
/// Each block starts with a `"*"` rule so tools the config doesn't name (and anything the user's own opencode.json
/// allows) follow the level; the specific rules after it win because the last match does.
public enum OpenCodeModes {
    public struct Level: Sendable, Hashable {
        public let id: String
        public let label: String
        public let detail: String
        /// A phone may pick it. Bypass permissions stays on the Mac, like Claude's bypassPermissions.
        public let phoneAllowed: Bool
        /// Whether a run in this level can stop to ask. Unattended runs (schedules) need one that never does.
        public let asks: Bool
        /// The JSON object text of its `permission` block. Written by hand: key order is the rule order.
        let permission: String
    }

    /// Tools that only look: allowed in every level but Bypass permissions (which allows everything anyway).
    private static let look = #""read":"allow","glob":"allow","grep":"allow","list":"allow","todowrite":"allow","skill":"allow","question":"allow","task":"allow""#

    public static let manual = Level(id: "dashy-manual", label: "Manual", detail: "Asks before editing files or running commands",
                                     phoneAllowed: true, asks: true, permission: #"{"*":"ask",\#(look)}"#)
    public static let acceptEdits = Level(id: "dashy-accept-edits", label: "Accept edits", detail: "Edits files freely, asks before running commands",
                                          phoneAllowed: true, asks: true, permission: #"{"*":"ask",\#(look),"edit":"allow"}"#)
    public static let fullAccess = Level(id: "dashy-bypass-permissions", label: "Bypass permissions", detail: "Never asks. Claude's bypass permissions level",
                                       phoneAllowed: false, asks: false, permission: #"{"*":"allow"}"#)
    /// Not in the pickers: the quick helper's level. Edit and bash are denied, so the model doesn't even see them.
    public static let readOnly = Level(id: "dashy-readonly", label: "Read only", detail: "Reads and searches only",
                                       phoneAllowed: false, asks: false,
                                       permission: #"{"*":"deny","read":"allow","glob":"allow","grep":"allow","list":"allow","todowrite":"allow","skill":"allow","question":"allow"}"#)

    public static let levels: [Level] = [manual, acceptEdits, fullAccess, readOnly]
    /// What a new OpenCode agent starts in when the user hasn't picked a default (Claude's default is Accept edits too).
    public static let defaultModeID = acceptEdits.id
    public static let planID = "plan"
    public static let buildID = "build"
    public static let configEnvKey = "OPENCODE_CONFIG_CONTENT"

    public static func level(_ id: String?) -> Level? { levels.first { $0.id == id } }

    /// The inline config for the opencode process. Bump nothing here lightly: the process reads it once, so a change
    /// only applies after OpenCode restarts.
    public static var configContent: String {
        let agents = levels.map { l in
            let d = l.detail.replacingOccurrences(of: "\"", with: "'")
            return #""\#(l.id)":{"mode":"primary","description":"\#(d)","permission":\#(l.permission)}"#
        }
        return #"{"agent":{\#(agents.joined(separator: ","))}}"#
    }

    /// The level names for a picker before any session has reported its own list.
    public static let builtIn: [AgentOption] = [AgentOption(manual.id, manual.label), AgentOption(acceptEdits.id, acceptEdits.label),
                                                AgentOption(planID, "Plan"), AgentOption(fullAccess.id, fullAccess.label)]

    /// OpenCode's reported `mode` values as the picker shows them: Dashy's levels first (Manual, Accept edits, Plan,
    /// Bypass permissions), then the user's own agents, with the read-only helper level left out. The levels are always there,
    /// even before a session reported (or when an older report predates them): Dashy puts them in the process config.
    public static func arrange(_ reported: [AgentOption]) -> [AgentOption] {
        var out = builtIn
        // `build` (the agent that follows the user's own opencode.json) is left out: the levels cover what it was for.
        for o in reported where !out.contains(where: { $0.value == o.value }) && o.value != readOnly.id && o.value != buildID {
            out.append(o)
        }
        return out
    }

    /// A mode a phone may choose on an OpenCode agent: every one but Bypass permissions and the helper level.
    public static func phoneAllows(_ id: String) -> Bool { level(id)?.phoneAllowed ?? !levels.contains { $0.id == id } }

    /// A mode in which an unattended run can't stop on a question. `build` is the user's own config: unknown.
    public static func neverAsks(_ id: String) -> Bool { id == planID || (level(id).map { !$0.asks } ?? false) }

    /// Whether `id` may be a schedule's mode without a hint: Dashy's non-asking levels and Plan.
    public static func scheduleSafe(_ id: String) -> Bool { neverAsks(id) }
}
