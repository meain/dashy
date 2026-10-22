import DashyCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @ViewState private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 240, ideal: 290, max: 380)
        } detail: {
            Group {
                switch model.mode {
                case .overview:
                    OverviewView()
                case .focus:
                    if let a = model.selected {
                        if model.reviewOpen {
                            ReviewView(agent: a).id(a.id)
                        } else {
                            FocusView(agent: a).id(a.id)
                        }
                    } else {
                        EmptyStateView()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .font(Typo.ui(size: 13)) // default for text without an explicit font
        .toolbar { MainToolbar() }
        .sheet(isPresented: $model.showNewAgent) {
            NewAgentSheet().environment(model)
        }
        .onChange(of: model.mode) { _, m in columns = m == .overview ? .detailOnly : .all }
        .onAppear { columns = model.mode == .overview ? .detailOnly : .all }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.store.lastError != nil },
            set: { if !$0 { model.store.lastError = nil } })
        ) {
            Button("OK") { model.store.lastError = nil }
        } message: {
            Text(model.store.lastError ?? "")
        }
    }
}

struct MainToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        @Bindable var model = model
        ToolbarItem(placement: .navigation) {
            Picker("View", selection: $model.mode) {
                ForEach(MainMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(width: 170)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            let needs = model.store.needsYouCount
            if needs > 0 {
                Button { model.jumpToNextNeedingYou() } label: {
                    HStack(spacing: 5) {
                        Circle().fill(Palette.need).frame(width: 7, height: 7)
                        Text("\(needs) need\(needs == 1 ? "s" : "") you")
                        Kbd("⌘J")
                    }
                    .font(Typo.ui(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.need)
                }
                .help("Jump to the next agent waiting on you")
            }
            Text("\(model.store.agents.count) agents · \(Format.cost(model.store.costToday)) today")
                .font(Typo.ui(size: 12))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
            Button { model.showNewAgent = true } label: { Image(systemName: "plus") }
                .help("New agent (⌘N)")
        }
    }
}

struct EmptyStateView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles.rectangle.stack").font(Typo.ui(size: 40)).foregroundStyle(.tertiary)
            Text("No agent selected").font(Typo.ui(size: 16, weight: .semibold))
            Text("Start one with ⌘N, or pick one from the sidebar.").foregroundStyle(.secondary)
            Button("New Agent…") { model.showNewAgent = true }.keyboardShortcut(.defaultAction)
        }
    }
}
