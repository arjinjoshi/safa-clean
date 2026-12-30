import CleanCore
import QuickLook
import SwiftUI

struct CategoryView: View {
    @Environment(AppModel.self) private var model
    let category: CleanCategory
    @State private var group: String?
    @State private var search = ""
    @State private var preview: URL?

    var body: some View {
        let all = model.items(category)
        let shown = filter(all)
        VStack(spacing: 0) {
            header(all, shown)
            Divider()
            if shown.isEmpty {
                ContentUnavailableView(
                    search.isEmpty ? category.emptyMessage : "Nothing matches “\(search)”",
                    systemImage: search.isEmpty ? category.symbol : "magnifyingglass")
                    .frame(maxHeight: .infinity)
            } else if category == .media {
                MediaGrid(items: shown, preview: $preview)
            } else {
                List(shown) { ItemRow(item: $0, preview: $preview) }.listStyle(.inset)
            }
            if category != .appData, !all.isEmpty {
                Divider()
                SelectionBar(items: shown, category: category)
            }
        }
        .navigationTitle(category.title)
        .searchable(text: $search, prompt: "Name or folder")
        .task { if category == .trash { await model.refreshTrash() } }
        .quickLookPreview($preview)
    }

    private func filter(_ items: [CleanItem]) -> [CleanItem] {
        guard group != nil || !search.isEmpty else { return items }
        return items.filter { item in
            (group == nil || item.group == group)
                && (search.isEmpty || item.name.localizedCaseInsensitiveContains(search)
                    || item.path.localizedCaseInsensitiveContains(search))
        }
    }

    private func header(_ all: [CleanItem], _ shown: [CleanItem]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(shown.total.size).font(.title.weight(.bold)).monospacedDigit()
                Text("in \(shown.count.formatted()) \(shown.count == 1 ? "item" : "items")").foregroundStyle(.secondary)
                Spacer()
                if category == .trash {
                    Button("Empty Trash…") { model.emptyTrash() }.disabled(all.isEmpty || model.isBusy)
                }
            }
            Text(category.blurb).foregroundStyle(.secondary)
            let groups = Dictionary(grouping: all, by: \.group).map { ($0.key, $0.value.total) }.sorted { $0.1 > $1.1 }
            if groups.count > 1 {
                let picker = Picker("Show", selection: $group) {
                    Text("Everything").tag(String?.none)
                    ForEach(groups, id: \.0) { Text("\($0.0)  \($0.1.size)").tag(String?.some($0.0)) }
                }
                .fixedSize()
                ViewThatFits(in: .horizontal) {
                    picker.pickerStyle(.segmented).labelsHidden()
                    picker.pickerStyle(.menu)
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Selects or deletes everything currently shown.
struct SelectionBar: View {
    @Environment(AppModel.self) private var model
    let items: [CleanItem]
    let category: CleanCategory

    var body: some View {
        let deletable = items.filter(model.canDelete)
        let chosen = model.selected(in: deletable)
        HStack(spacing: 14) {
            Toggle("Select all", isOn: Binding(
                get: { !deletable.isEmpty && chosen.count == deletable.count },
                set: { model.setSelected($0, deletable) }))
                .toggleStyle(.checkbox).disabled(deletable.isEmpty)
            Spacer()
            Text(chosen.isEmpty ? "Nothing selected" : "\(chosen.count.formatted()) selected, \(chosen.total.size)")
                .monospacedDigit().foregroundStyle(.secondary)
            if category == .trash {
                Button("Put Back") { model.putBack(chosen) }.disabled(chosen.isEmpty || model.isBusy)
            }
            Button(verb) { model.requestClean(chosen, title: verb.replacingOccurrences(of: "…", with: "")) }
                .buttonStyle(.borderedProminent).disabled(chosen.isEmpty || model.isBusy)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    private var verb: String {
        switch category {
        case .applications: "Uninstall…"
        case .trash: "Delete Forever…"
        case .caches, .logs, .developer: "Clean…"
        default: "Move to Trash…"
        }
    }
}

struct ItemRow: View {
    @Environment(AppModel.self) private var model
    let item: CleanItem
    @Binding var preview: URL?
    @State private var hovering = false

    var body: some View {
        let deletable = model.canDelete(item)
        HStack(spacing: 12) {
            if deletable { SelectBox(item: item) } else {
                Image(systemName: "lock.fill").font(.caption).foregroundStyle(.tertiary).frame(width: 16)
                    .help(model.lockReason(item)).accessibilityLabel(model.lockReason(item))
            }
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.path)).resizable().frame(width: 32, height: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    if model.isRunning(item) { tag("Open now") }
                    if item.inCloud { tag("In the cloud") }
                }
                Text(location)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(item.path)
                if !detail.isEmpty { Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength: 16)
            HStack(spacing: 4) {
                if item.category == .trash {
                    Button("Put Back", systemImage: "arrow.uturn.backward") { model.putBack([item]) }
                        .help(item.originalPath == nil ? "Its original folder isn’t known" : "Put back in its original folder")
                        .disabled(item.originalPath == nil)
                }
                Button("Show in Finder", systemImage: "magnifyingglass") { model.reveal(item.path) }
                    .help("Show in Finder")
                if deletable {
                    Button(item.deleteLabel, systemImage: "trash") { model.requestClean([item], title: "\(item.deleteLabel): \(item.name)") }
                        .help(item.deleteLabel)
                }
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).tint(.primary).opacity(hovering ? 1 : 0.45)
            Image(systemName: item.safety.symbol).foregroundStyle(item.safety.color)
                .help(item.safety.label).accessibilityLabel(item.safety.label)
            Text(item.bytes.size).font(.headline).monospacedDigit().frame(width: 84, alignment: .trailing)
        }
        .padding(.vertical, 5)
        .contentShape(.rect)
        // Clicking anywhere on the row selects it, like the checkbox.
        .onTapGesture { if deletable { model.setSelected(!model.selection.contains(item.id), [item]) } }
        .listRowBackground(model.selection.contains(item.id) ? Color.primary.opacity(0.07) : nil)
        .onHover { hovering = $0 }
        .contextMenu { ItemMenu(item: item, preview: $preview) }
    }

    private var location: String {
        guard item.category == .trash else { return item.path.abbreviated(home: model.services.home) }
        guard let origin = item.originalPath else { return "Original folder not known" }
        return "From " + origin.folderInWords(home: model.services.home)
    }

    private var detail: String {
        guard let app = item.app else { return item.note }
        var parts: [String] = []
        if let version = app.version { parts.append("Version \(version)") }
        if let used = app.lastUsed { parts.append("last opened \(used.formatted(.relative(presentation: .named)))") }
        let text = parts.joined(separator: ", ")
        return parts.isEmpty ? item.note : text.prefix(1).uppercased() + text.dropFirst()
    }

    private func tag(_ text: String) -> some View {
        Text(text).font(.caption).padding(.horizontal, 6).padding(.vertical, 1)
            .background(.quaternary, in: .capsule)
    }
}

extension CleanItem {
    /// The same words on the button, the sheet and the menu.
    var deleteLabel: String { category == .trash ? "Delete Forever" : "Delete" }
}

struct SelectBox: View {
    @Environment(AppModel.self) private var model
    let item: CleanItem

    var body: some View {
        Toggle("Select \(item.name)", isOn: Binding(
            get: { model.selection.contains(item.id) }, set: { model.setSelected($0, [item]) }))
            .toggleStyle(.checkbox).labelsHidden().frame(width: 16)
    }
}

struct ItemMenu: View {
    @Environment(AppModel.self) private var model
    let item: CleanItem
    @Binding var preview: URL?

    var body: some View {
        Button("Show in Finder") { model.reveal(item.path) }
        if !item.isDirectory { Button("Quick Look") { preview = item.url } }
        Button("Copy Path") { model.copyPath(item.path) }
        if let kept = model.kept(item) {
            Button("Remove from Never Delete") { model.stopKeeping(kept) }
        } else if item.safety != .protected {
            Button("Never Delete") { model.keep([item.url]) }
        }
        if model.canDelete(item) {
            Divider()
            if item.category == .trash {
                Button("Put Back") { model.putBack([item]) }.disabled(item.originalPath == nil)
            }
            Button("\(item.deleteLabel)…", role: .destructive) {
                model.requestClean([item], title: "\(item.deleteLabel): \(item.name)")
            }
        }
    }
}

struct MediaGrid: View {
    let items: [CleanItem]
    @Binding var preview: URL?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, maximum: 260), spacing: 18)], spacing: 22) {
                ForEach(items) { MediaTile(item: $0, preview: $preview) }
            }
            .padding(20)
        }
    }
}

private struct MediaTile: View {
    @Environment(AppModel.self) private var model
    let item: CleanItem
    @Binding var preview: URL?
    @State private var hovering = false

    var body: some View {
        let chosen = model.selection.contains(item.id)
        VStack(alignment: .leading, spacing: 8) {
            Button { model.reveal(item.path) } label: {
                Thumbnail(path: item.path)
                    .frame(maxWidth: .infinity).frame(height: 130)
                    .background(.quaternary.opacity(0.5))
                    .overlay(alignment: .bottom) {
                        if hovering {
                            Text("Show in Finder").font(.callout.weight(.medium)).padding(.vertical, 5)
                                .frame(maxWidth: .infinity).background(.regularMaterial)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(chosen ? Theme.review : .clear, lineWidth: 3) }
            }
            .buttonStyle(.plain).help(item.path)
            .accessibilityLabel("Show \(item.name) in Finder")
            HStack(alignment: .top, spacing: 8) {
                if model.canDelete(item) { SelectBox(item: item) } else {
                    Image(systemName: "lock.fill").font(.caption).foregroundStyle(.tertiary).help(model.lockReason(item))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(item.bytes.size).monospacedDigit().fontWeight(.semibold).layoutPriority(1)
                        Text(item.folder.abbreviated(home: model.services.home))
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                    .font(.callout)
                }
                Spacer(minLength: 0)
            }
        }
        .onHover { hovering = $0 }
        .contextMenu { ItemMenu(item: item, preview: $preview) }
    }
}
