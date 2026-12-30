import CleanCore
import SwiftUI

/// Every folder on the Mac, largest first, one level at a time.
struct FoldersView: View {
    @Environment(AppModel.self) private var model
    @State private var path: String?
    @State private var listing: Listing?

    /// A folder and the files directly in it. They change together, so a folder is never shown as empty
    /// while its files are still being read.
    private struct Listing { let folder: String; let files: [CleanItem] }

    private var chosen: String { path ?? model.services.home }
    private var current: String { listing?.folder ?? chosen }

    var body: some View {
        let entries = entries
        let largest = entries.first?.bytes ?? 1
        VStack(spacing: 0) {
            trail
            Divider()
            if listing == nil {
                Color.clear
            } else if entries.isEmpty {
                ContentUnavailableView("Nothing over 1 MB in here", systemImage: "folder").frame(maxHeight: .infinity)
            } else {
                List(entries) { item in row(item, largest: largest) }.listStyle(.inset)
                Divider()
                SelectionBar(items: entries, category: .largeFiles)
            }
        }
        .navigationTitle("Folders")
        .task(id: Reload(path: chosen, finishedAt: model.result?.finishedAt, items: model.result?.items.count ?? 0)) {
            let folder = chosen
            let files = await Task.detached {
                SizeMeter.files(in: folder, atLeast: 1024 * 1024).map {
                    CleanItem(
                        path: folder + "/" + $0.name, category: .largeFiles, group: "Files", safety: .review,
                        bytes: $0.bytes, modified: $0.modified, identity: $0.identity)
                }
            }.value
            // If another folder was opened meanwhile, that one is shown instead.
            if !Task.isCancelled { listing = Listing(folder: folder, files: files) }
        }
    }

    private struct Reload: Equatable { let path: String; let finishedAt: Date?; let items: Int }

    private var entries: [CleanItem] {
        let folders = (model.result?.folders.children(of: current) ?? []).map {
            CleanItem(path: $0.path, category: .largeFiles, group: "Folders", safety: .review, bytes: $0.bytes, isDirectory: true)
        }
        return (folders + (listing?.files ?? [])).sorted { $0.bytes > $1.bytes }
    }

    private var trail: some View {
        HStack(spacing: 6) {
            Button("Back", systemImage: "chevron.left") { path = (current as NSString).deletingLastPathComponent }
                .labelStyle(.iconOnly).disabled(model.result?.folders.bytes(at: (current as NSString).deletingLastPathComponent) == nil)
            Text(current.abbreviated(home: model.services.home)).font(.headline).lineLimit(1).truncationMode(.head)
            Spacer()
            if let bytes = model.result?.folders.bytes(at: current) { Text(bytes.size).monospacedDigit().font(.headline) }
            Menu("Go To") {
                Button("Home") { path = model.services.home }
                ForEach(model.services.roots.filter { model.result?.folders.bytes(at: $0) != nil }, id: \.self) { root in
                    Button(root) { path = root }
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    private func row(_ item: CleanItem, largest: Int64) -> some View {
        HStack(spacing: 12) {
            if model.canDelete(item) { SelectBox(item: item) } else {
                Image(systemName: "lock.fill").font(.caption).foregroundStyle(.tertiary).frame(width: 16)
                    .help(model.lockReason(item)).accessibilityLabel(model.lockReason(item))
            }
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.path)).resizable().frame(width: 28, height: 28)
                .accessibilityHidden(true)
            Text(item.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 16)
            Capsule().fill(Theme.keep.opacity(0.6))
                .frame(width: max(2, 160 * CGFloat(item.bytes) / CGFloat(max(1, largest))), height: 6)
                .frame(width: 160, alignment: .leading).accessibilityHidden(true)
            Text(item.bytes.size).monospacedDigit().frame(width: 84, alignment: .trailing)
            Button("Show in Finder", systemImage: "magnifyingglass") { model.reveal(item.path) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("Show in Finder")
            Button("Delete", systemImage: "trash") { model.requestClean([item], title: "Delete \(item.name)") }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                .disabled(!model.canDelete(item)).help(model.canDelete(item) ? "Delete" : model.lockReason(item))
            Button("Open", systemImage: "chevron.right") { path = item.path }
                .labelStyle(.iconOnly).buttonStyle(.borderless).opacity(item.isDirectory ? 1 : 0).disabled(!item.isDirectory)
        }
        .tint(.primary).padding(.vertical, 3).contentShape(.rect)
        .contextMenu {
            Button("Show in Finder") { model.reveal(item.path) }
            if let kept = model.kept(item) {
                Button("Remove from Never Delete") { model.stopKeeping(kept) }
            } else {
                Button("Never Delete") { model.keep([item.url]) }
            }
        }
        .onTapGesture(count: 2) { if item.isDirectory { path = item.path } else { model.reveal(item.path) } }
    }
}

struct HistoryView: View {
    @Environment(AppModel.self) private var model
    /// Not known until the saved list has been read.
    @State private var entries: [HistoryEntry]?

    var body: some View {
        Group {
            if let entries, entries.isEmpty {
                ContentUnavailableView("Nothing deleted yet", systemImage: "clock",
                    description: Text("Everything you clean is listed here, so you can check what went and where."))
            } else {
                List(entries ?? []) { entry in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name).font(.headline).lineLimit(1)
                            Text(entry.path.abbreviated(home: model.services.home)).font(.callout)
                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        if let item = inTrash(entry) {
                            Button("Put Back") { model.putBack([item]) }.disabled(model.isBusy)
                        } else {
                            Text(entry.restored ? "Put back" : entry.mode == .trash ? "Moved to the Trash" : "Deleted")
                                .foregroundStyle(.secondary)
                        }
                        Text(entry.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                        Text(entry.bytes.size).monospacedDigit().frame(width: 84, alignment: .trailing)
                    }
                    .padding(.vertical, 3)
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("History")
        .task { await model.refreshTrash() }
        .toolbar {
            if entries?.isEmpty == false {
                Button("Clear History") {
                    Task {
                        await model.services.history.clear()
                        entries = []
                    }
                }
            }
        }
        .task(id: Reload(cleaning: model.cleaning != nil, trash: model.items(.trash).count)) { entries = await model.services.history.entries() }
    }

    private struct Reload: Equatable { let cleaning: Bool; let trash: Int }

    private func inTrash(_ entry: HistoryEntry) -> CleanItem? {
        guard let path = entry.trashPath, !entry.restored else { return nil }
        return model.items(.trash).first { $0.path == path && $0.identity == entry.identity }
    }
}
