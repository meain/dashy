import DashyCore
import SwiftUI

/// A setting ⌘K can change on the spot: a switch or a short list of choices. Each one reads and writes the same
/// `AppSettings` fields as its row on the Settings page, so the two always agree. Settings with no entry here
/// (paths, fonts, the global shortcut) show their explanation in ⌘K and open the page to be changed.
struct QuickSetting {
    enum Control {
        case toggle(isOn: Bool, set: (Bool) -> Void, default: Bool)
        case choice(current: String, options: [(tag: String, label: String)], set: (String) -> Void, default: String)
    }

    let id: String
    var control: Control
    /// False when another setting has to be on first (the screen switch needs keep-awake).
    var enabled = true

    var changed: Bool {
        switch control {
        case .toggle(let on, _, let d): on != d
        case .choice(let cur, _, _, let d): cur != d
        }
    }

    /// What the value reads as, for the preview and the hints.
    var valueLabel: String {
        switch control {
        case .toggle(let on, _, _): on ? "On" : "Off"
        case .choice(let cur, let options, _, _): options.first { $0.tag == cur }?.label ?? cur
        }
    }

    func reset() {
        switch control {
        case .toggle(_, let set, let d): set(d)
        case .choice(_, _, let set, let d): set(d)
        }
    }

    /// ⌘↩ in ⌘K: flip the switch, or move to the next choice.
    func step() {
        guard enabled else { return }
        switch control {
        case .toggle(let on, let set, _): set(!on)
        case .choice(let cur, let options, let set, _):
            guard !options.isEmpty else { return }
            let i = options.firstIndex { $0.tag == cur } ?? -1
            set(options[(i + 1) % options.count].tag)
        }
    }
}

@MainActor
enum QuickSettings {
    /// Ids that have a control here, so the list can say which rows change in place.
    static let ids: Set<String> = ["awake", "screen", "vim", "chatRail", "notify", "doneFocused", "focusAll",
                                   "quickWait", "model", "mode", "effort", "isolation"]

    static func make(_ id: String, store: AgentStore) -> QuickSetting? {
        func toggle(_ get: Bool, _ set: @escaping (Bool) -> Void, default d: Bool, enabled: Bool = true) -> QuickSetting {
            QuickSetting(id: id, control: .toggle(isOn: get, set: set, default: d), enabled: enabled)
        }
        func choice(_ cur: String, _ options: [(String, String)], _ set: @escaping (String) -> Void, default d: String) -> QuickSetting {
            QuickSetting(id: id, control: .choice(current: cur, options: options.map { (tag: $0.0, label: $0.1) }, set: set, default: d))
        }
        let s = store.settings
        switch id {
        case "awake":
            return toggle(s.keepAwakeWhileWorking ?? false,
                          { store.settings.keepAwakeWhileWorking = $0; AppDelegate.shared?.awake.update() }, default: false)
        case "screen":
            return toggle(s.keepScreenOnWhileWorking ?? true,
                          { store.settings.keepScreenOnWhileWorking = $0; AppDelegate.shared?.awake.update() }, default: true,
                          enabled: s.keepAwakeWhileWorking == true)
        case "vim":
            return toggle(s.vimNotes != false, { store.settings.vimNotes = $0 }, default: true)
        case "chatRail":
            return toggle(s.showsChatRail, { store.settings.chatRail = $0 ? true : nil }, default: false)
        case "notify":
            return toggle(s.notifications, { store.settings.notifications = $0 }, default: true)
        case "doneFocused":
            return toggle(s.notifiesDoneWhileFocused, { store.settings.doneWhileFocused = $0 }, default: false, enabled: s.notifications)
        case "focusAll":
            return toggle(s.focusAll == true, { store.setFocusAll($0) }, default: false)
        case "quickWait":
            return choice(String(s.quickStartCountdown ?? 10),
                          [("0", "Starts at once")] + [3, 5, 10, 15, 30].map { (String($0), "\($0) seconds") },
                          { store.settings.quickStartCountdown = $0 == "10" ? nil : Int($0) }, default: "10")
        case "model":
            return choice(s.defaultModel ?? "default", NewAgentSheet.models.map { ($0.0, $0.1) },
                          { store.settings.defaultModel = $0 == "default" ? nil : $0 }, default: "default")
        case "mode":
            return choice(s.defaultMode ?? "acceptEdits", NewAgentSheet.modes.map { ($0.0, $0.1) },
                          { store.settings.defaultMode = $0 == "acceptEdits" ? nil : $0 }, default: "acceptEdits")
        case "effort":
            return choice(s.defaultEffort ?? "default", NewAgentSheet.efforts.map { ($0, $0) },
                          { store.settings.defaultEffort = $0 == "default" ? nil : $0 }, default: "default")
        case "isolation":
            return choice((s.defaultIsolation.flatMap(Isolation.init(rawValue:)) ?? .sameDirectory).rawValue,
                          Isolation.allCases.map { ($0.rawValue, $0.label) },
                          { store.settings.defaultIsolation = $0 == Isolation.sameDirectory.rawValue ? nil : $0 },
                          default: Isolation.sameDirectory.rawValue)
        default:
            return nil
        }
    }
}
