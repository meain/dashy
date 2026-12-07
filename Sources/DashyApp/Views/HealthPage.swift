import AppKit
import DashyCore
import SwiftUI

/// Settings → Health: what Dashy needs to run, whether it can work in the project roots, and the optional macOS
/// permissions agents can use. Off is never a warning; only a Needed row or a project root turns red.
struct HealthPage: View {
    @Environment(AppModel.self) private var model
    @ViewState private var optionalOpen = false
    @ViewState private var copied = false
    /// Start with the Optional list open (snapshot scenes).
    var startOpen = false

    private var health: HealthModel { model.health }

    var body: some View {
        let rows = health.rows
        Form {
            summarySection(rows)
            Section("Needed to run") {
                ForEach(rows.filter { $0.tier == .needed }) { HealthRowView(row: $0) }
            }
            if !rows.filter({ $0.tier == .root }).isEmpty {
                Section("Project roots") {
                    ForEach(rows.filter { $0.tier == .root }) { HealthRowView(row: $0, mono: true) }
                }
            }
            Section {
                HStack(spacing: 8) {
                    Text(Health.optionalSummary(rows)).font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    Button(optionalOpen ? "Hide" : "Show") { optionalOpen.toggle() }
                        .buttonStyle(.dashyBorderless).controlSize(.small)
                }
                if optionalOpen {
                    ForEach(rows.filter { $0.tier == .optional }) { r in
                        HealthRowView(row: r)
                        if r.id == "automation", health.automationOpen { automationList }
                    }
                }
            } header: { Text("Optional") }
            if !rows.filter({ $0.tier == .remote }).isEmpty {
                Section("Phone remote") {
                    ForEach(rows.filter { $0.tier == .remote }) { HealthRowView(row: $0) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { if startOpen { optionalOpen = true }; health.refresh() }
        // After the user flips a switch in System Settings and comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in health.refresh() }
    }

    @ViewBuilder private func summarySection(_ rows: [HealthRow]) -> some View {
        let problems = Health.problemCount(rows)
        Section {
            HStack(spacing: 8) {
                if health.snapshot == nil {
                    Text("Checking…").font(Typo.ui(size: 12.5)).foregroundStyle(.secondary)
                } else if problems == 0 {
                    HealthDot(state: .ok)
                    Text("Everything Dashy needs is in place.").font(Typo.ui(size: 12.5))
                } else {
                    HealthDot(state: .problem)
                    Text(problems == 1 ? "1 problem" : "\(problems) problems").font(Typo.ui(size: 12.5, weight: .semibold))
                }
                Spacer()
                Button("Recheck") { health.refresh() }.buttonStyle(.dashy).controlSize(.small).disabled(health.refreshing)
                Button(copied ? "Copied" : "Copy report") { copyReport() }.buttonStyle(.dashy).controlSize(.small)
            }
        }
    }

    private var automationList: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(health.snapshot?.automation ?? []) { t in
                HStack(spacing: 8) {
                    HealthDot(state: t.state == .allowed ? .ok : .off)
                    Text(t.name).font(Typo.ui(size: 12))
                    Text(Self.automationNote(t)).font(Typo.ui(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    if t.state != .allowed {
                        Button(t.state == .denied ? "Open Settings" : "Allow…") { health.allowAutomation(t) }
                            .buttonStyle(.dashy).controlSize(.small)
                    }
                }
            }
        }
        .padding(.leading, 17)
    }

    private static func automationNote(_ t: AutomationTarget) -> String {
        switch t.state {
        case .allowed: "Allowed"
        case .denied: "Not allowed"
        case .notAsked: "Not asked yet"
        default: t.running ? "" : "Not running; Allow starts it in the background"
        }
    }

    private func copyReport() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(health.report(), forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

struct HealthDot: View {
    let state: HealthRow.State
    var body: some View {
        Group {
            switch state {
            case .ok: Circle().fill(Palette.work)
            case .problem: Circle().fill(Palette.error)
            case .off: Circle().strokeBorder(Color.secondary.opacity(0.7), lineWidth: 1.5)
            case .unknown: Circle().fill(Color.secondary.opacity(0.35))
            }
        }
        .frame(width: 9, height: 9)
    }
}

struct HealthRowView: View {
    @Environment(AppModel.self) private var model
    let row: HealthRow
    var mono = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            HealthDot(state: row.state)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(mono ? Typo.mono(size: 12) : Typo.ui(size: 12.5))
                Text(row.detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let chip = row.chip {
                Text(chip).font(Typo.ui(size: 11)).foregroundStyle(row.state == .ok ? Palette.work : .secondary)
            }
            if let action = row.action, let label = row.actionLabel {
                Button(label) { model.health.perform(action) }
                    .buttonStyle(row.state == .problem ? .dashyProminent : .dashy).controlSize(.small)
            }
        }
    }
}

/// One line under Overview's header when a Needed item (node, the adapter, claude) is broken, so a new agent
/// would fail. Optional permissions and project roots never raise it.
struct HealthBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let row = model.health.blocking {
            HStack(spacing: 10) {
                HealthDot(state: .problem)
                Text("\(row.title): \(row.detail)").font(Typo.ui(size: 12.5)).lineLimit(2)
                Spacer(minLength: 8)
                Button("Open Health") { model.openSettings(page: .health) }.buttonStyle(.dashy).controlSize(.small)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(Palette.error.opacity(0.10)))
            .padding(.trailing, 22).padding(.bottom, 6)
        }
    }
}
