import DashyCore
import SwiftUI

/// A budget's level as a colour: amber near the cap, red at it.
private extension AgentBudget.Level {
    var color: Color {
        switch self {
        case .ok: return .primary
        case .warn: return Palette.need
        case .tripped: return Palette.error
        }
    }
}

/// The cost on a card or pane header. Clicking it opens the budget editor. With a budget it reads
/// "$4.72 / $10" (and "12m / 20m" when there is a time cap), amber near the cap and red at it.
struct BudgetCostLabel: View {
    let agent: AgentSession
    @ViewState private var open = false

    var body: some View {
        Button { open = true } label: {
            if agent.record.budget?.minutes != nil {
                Ticking(interval: 10) { _ in text }
            } else {
                text
            }
        }
        .buttonStyle(.plain)
        .help(agent.record.budget == nil ? "Set a spend or time budget for this agent" : "Edit this agent's budget")
        .popover(isPresented: $open, arrowEdge: .bottom) { BudgetPopover(agent: agent, isPresented: $open) }
    }

    private var text: some View {
        let b = agent.record.budget
        let level = agent.budgetReading?.level ?? .ok
        var parts: [String] = []
        if let usd = b?.usd { parts.append("\(Format.cost(agent.totalCost)) / \(AgentBudget.money(usd))") } else { parts.append(Format.cost(agent.totalCost)) }
        if let m = b?.minutes { parts.append("\(AgentBudget.duration(agent.workSeconds)) / \(m)m") }
        return Text(parts.joined(separator: " · "))
            .foregroundStyle(level == .ok ? Color.primary : level.color)
            .fontWeight(level == .ok ? .regular : .semibold)
    }
}

/// A thin bar for the worse of the two limits, and, once a cap is reached, what happened and how to go on.
/// Nothing at all for an agent without a budget.
struct BudgetStrip: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        if agent.record.budget != nil {
            if agent.record.budget?.minutes != nil {
                Ticking(interval: 10) { _ in content }
            } else {
                content
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let r = agent.budgetReading, let b = agent.record.budget {
            VStack(alignment: .leading, spacing: 4) {
                bar(r)
                if r.level == .tripped {
                    HStack(spacing: 6) {
                        Text("Budget reached").font(Typo.ui(size: 11.5)).foregroundStyle(Palette.error).lineLimit(1)
                            .help(b.hitText(spent: agent.cost, workSeconds: agent.workSeconds))
                        Spacer(minLength: 4)
                        Button(continueLabel(b)) { model.store.send("Continue.", to: agent) }
                            .buttonStyle(.dashyProminent)
                        Button("Remove") { agent.setBudget(nil) }.buttonStyle(.dashy)
                    }
                    .controlSize(.small)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Palette.error.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                }
            }
        }
    }

    private func bar(_ r: AgentBudget.Reading) -> some View {
        let color = r.level == .ok ? Palette.work : r.level.color
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.18))
                Capsule().fill(color).frame(width: geo.size.width * min(1, max(0, r.fraction)))
            }
        }
        .frame(height: 3)
    }

    /// "Continue, +$5" / "Continue, +20m": what a message grants, since sending re-arms the reached caps.
    private func continueLabel(_ b: AgentBudget) -> String {
        var grant: [String] = []
        if let u = b.usd, agent.cost >= u, let s = b.stepUSD { grant.append("+" + AgentBudget.money(s)) }
        if let m = b.minutes, agent.workSeconds >= Double(m) * 60, let s = b.stepMinutes { grant.append("+\(s)m") }
        return grant.isEmpty ? "Continue" : "Continue " + grant.joined(separator: " ")
    }
}

/// Set or clear an agent's budget: a spend cap in dollars and a cap on minutes of work. Either can be left empty.
struct BudgetPopover: View {
    let agent: AgentSession
    @Binding var isPresented: Bool
    @ViewState private var usd = ""
    @ViewState private var minutes = ""
    @ViewState private var loaded = false

    private var parsedUSD: Double? { Double(usd.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "$", with: "")) }
    private var parsedMinutes: Int? { Int(minutes.trimmingCharacters(in: .whitespaces)) }
    private var problem: String? {
        if !usd.trimmingCharacters(in: .whitespaces).isEmpty, parsedUSD.map({ $0 <= 0 }) ?? true { return "Spend limit must be a positive number" }
        if !minutes.trimmingCharacters(in: .whitespaces).isEmpty, parsedMinutes.map({ $0 <= 0 }) ?? true { return "Minutes must be a positive whole number" }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Budget").font(Typo.ui(size: 13, weight: .semibold))
            Text("Stops the run when either limit is reached. Sending a message afterwards continues it with a fresh allowance.")
                .font(Typo.ui(size: 11)).foregroundStyle(.secondary)
            row("Stop at $", FieldBox(prompt: "none", text: $usd, mono: true, width: 80))
            row("or after minutes of work", FieldBox(prompt: "none", text: $minutes, mono: true, width: 80))
            if let problem { Text(problem).font(Typo.ui(size: 11)).foregroundStyle(Palette.error) }
            HStack(spacing: 6) {
                Text("Spent \(Format.cost(agent.cost)) · \(AgentBudget.duration(agent.workSeconds)) of work")
                    .font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                Spacer(minLength: 0)
                Button("Clear") { agent.setBudget(nil); isPresented = false }.disabled(agent.record.budget == nil)
                Button("Set") { apply() }.buttonStyle(.dashyProminent).disabled(problem != nil)
            }
            .buttonStyle(.dashy).controlSize(.small)
        }
        .padding(14).frame(width: 320)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let b = agent.record.budget {
                usd = b.usd.map { $0 == $0.rounded() ? String(Int($0)) : String(format: "%.2f", $0) } ?? ""
                minutes = b.minutes.map(String.init) ?? ""
            }
        }
    }

    private func row(_ label: String, _ field: some View) -> some View {
        HStack { Text(label).font(Typo.ui(size: 12)); Spacer(minLength: 0); field }
    }

    private func apply() {
        let b = AgentBudget(usd: parsedUSD, minutes: parsedMinutes)
        agent.setBudget(b.isEmpty ? nil : b)
        isPresented = false
    }
}
