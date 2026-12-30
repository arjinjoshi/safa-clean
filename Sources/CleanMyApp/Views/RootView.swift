import CleanCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Appearance.key) private var appearance = Appearance.system

    var body: some View {
        @Bindable var model = model
        Group {
            switch model.phase {
            case .welcome: WelcomeView()
            case .scanning: ScanningView()
            case .ready: ResultsView()
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("Appearance", systemImage: "circle.lefthalf.filled") {
                    AppearancePicker().pickerStyle(.inline).labelsHidden()
                }
                .help("Light, dark, or match your Mac")
                .accessibilityLabel("Appearance")
            }
        }
        .onChange(of: appearance, initial: true) { appearance.apply() }
        .tint(Theme.safe)
        .sheet(item: $model.pending) { ConfirmSheet(pending: $0) }
        .sheet(isPresented: Binding(get: { model.report != nil }, set: { if !$0 { model.report = nil } })) {
            if let report = model.report { ReportSheet(report: report) }
        }
        .sheet(isPresented: Binding(get: { model.putBackReport != nil }, set: { if !$0 { model.putBackReport = nil } })) {
            if let report = model.putBackReport { PutBackSheet(report: report) }
        }
        .alert("That didn’t work", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
        } message: {
            Text(model.problem ?? "")
        }
        .overlay { if let cleaning = model.cleaning { CleaningOverlay(cleaning: cleaning) } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !model.isBusy { model.refreshSystemState() }
        }
    }
}

struct ResultsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.destination) {
                sidebarLabel("Overview", "internaldrive").tag(Destination.overview)
                Section("Clean up") { rows([.caches, .logs, .developer, .trash]) }
                Section("Review") { rows([.media, .applications, .largeFiles, .installers, .leftovers, .backups]) }
                Section("Look around") {
                    sidebarLabel("Folders", "folder").tag(Destination.folders)
                    sidebarLabel("Organize", "folder.badge.plus").tag(Destination.organize)
                    rows([.appData])
                    sidebarLabel("Never Delete", "lock.shield").tag(Destination.keepList)
                    sidebarLabel("History", "clock").tag(Destination.history)
                }
            }
            .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 320)
        } detail: {
            detail
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Scan Again", systemImage: "arrow.clockwise") { model.startScan() }
                            .help("Scan this Mac again")
                            .disabled(model.isBusy)
                    }
                }
        }
    }

    /// Neutral icons, because colour is kept for what's safe to delete.
    private func sidebarLabel(_ title: String, _ symbol: String) -> some View {
        Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(.secondary) }
    }

    private func rows(_ categories: [CleanCategory]) -> some View {
        ForEach(categories) { category in
            HStack {
                sidebarLabel(category.title, category.symbol)
                Spacer()
                let bytes = model.bytes(category)
                Text(bytes == 0 ? "" : bytes.size).monospacedDigit().foregroundStyle(.secondary).font(.callout)
            }
            .tag(Destination.category(category))
        }
    }

    @ViewBuilder private var detail: some View {
        switch model.destination ?? .overview {
        case .overview: OverviewView()
        case .category(let category): CategoryView(category: category).id(category)
        case .folders: FoldersView()
        case .organize: OrganizeView()
        case .keepList: KeepListView()
        case .history: HistoryView()
        }
    }
}
