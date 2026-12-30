import CleanCore
import SwiftUI

/// Says exactly what will happen, before it happens.
struct ConfirmSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let pending: PendingClean
    @State private var includeRelated = true

    var body: some View {
        let everything = pending.items + (includeRelated ? pending.related : [])
        let blocked = everything.filter { $0.category == .applications && model.isRunning($0) }
        let forever = everything.filter { model.services.cleanup.mode(for: $0) == .permanent }
        let trashed = everything.filter { model.services.cleanup.mode(for: $0) == .trash }
        VStack(alignment: .leading, spacing: 18) {
            Text(pending.title).font(.title2.weight(.bold))
            VStack(alignment: .leading, spacing: 8) {
                if !forever.isEmpty {
                    line("bolt.fill", forever.allSatisfy { $0.category == .trash }
                        ? "\(count(forever)) in the Trash will be deleted for good, freeing \(forever.total.size). This can’t be undone."
                        : "\(count(forever)) will be deleted right away, freeing \(forever.total.size). Apps rebuild these as needed.")
                }
                if !trashed.isEmpty {
                    line("trash", "\(count(trashed)) will move to the Trash (\(trashed.total.size)). You can put \(trashed.count == 1 ? "it" : "them") back until you empty the Trash.")
                }
                if everything.contains(where: \.inCloud) {
                    line("icloud", "Some of these are in cloud storage. Deleting them here deletes them on your other devices too.")
                }
                if let other = pending.sharedWith {
                    line("doc.on.doc", "Support files stay, because the app at \(other.abbreviated(home: model.services.home)) uses the same ones.")
                }
                if everything.contains(where: \.needsAdmin) {
                    line("lock", "macOS may ask for an administrator’s password.")
                }
            }
            if !pending.related.isEmpty {
                Toggle("Also remove \(count(pending.related)) of support files (\(pending.related.total.size))", isOn: $includeRelated)
            }
            ForEach(blocked) { app in
                HStack {
                    Label("\(app.name) is open", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.review)
                    Spacer()
                    Button("Quit \(app.name)") { if let id = app.ownerBundleID { model.quit(id) } }
                }
            }
            List(everything.sorted { $0.bytes > $1.bytes }) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.name).lineLimit(1)
                        Text(location(item)).font(.callout)
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Text(item.bytes.size).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .frame(height: 220).clipShape(.rect(cornerRadius: 8))
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(action(forever, trashed)) { model.confirm(everything) }
                    .buttonStyle(.borderedProminent).disabled(!blocked.isEmpty)
            }
            .controlSize(.large)
        }
        .padding(24).frame(width: 560)
    }

    /// A file in the Trash may share its old path with a newer file, so say which one this is.
    private func location(_ item: CleanItem) -> String {
        let home = model.services.home
        guard item.category == .trash else { return item.path.abbreviated(home: home) }
        guard let origin = item.originalPath else { return "In the Trash" }
        return "In the Trash, from " + origin.folderInWords(home: home)
    }

    private func count(_ items: [CleanItem]) -> String { "\(items.count.formatted()) \(items.count == 1 ? "item" : "items")" }

    private func action(_ forever: [CleanItem], _ trashed: [CleanItem]) -> String {
        if pending.title == "Empty Trash" { return pending.title }
        if trashed.isEmpty { return forever.allSatisfy { $0.category == .trash } ? "Delete Forever" : "Clean \(forever.total.size)" }
        return forever.isEmpty ? "Move to Trash" : "Clean"
    }

    private func line(_ symbol: String, _ text: String) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: symbol).foregroundStyle(.secondary)
        }
    }
}

struct ReportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let report: CleanupReport

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(headline).font(.title2.weight(.bold))
            if report.movedToTrash > 0 {
                Text("\(report.movedToTrash.size) is in the Trash. Empty it to get that space back.")
            }
            if !report.failures.isEmpty {
                Text("\(report.failures.count.formatted()) \(report.failures.count == 1 ? "item was" : "items were") left alone:")
                List(report.failures) { failure in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(failure.item.name).lineLimit(1)
                        Text(failure.reason).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(height: min(220, CGFloat(report.failures.count) * 44 + 16)).clipShape(.rect(cornerRadius: 8))
            }
            HStack {
                Spacer()
                if report.movedToTrash > 0 {
                    Button("Review Trash") {
                        dismiss()
                        model.destination = .category(.trash)
                    }
                }
                Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(24).frame(width: 480)
    }

    private var headline: String {
        if report.freedNow > 0 { return "Freed \(report.freedNow.size)" }
        if report.movedToTrash > 0 { return "Moved to the Trash" }
        return "Nothing was deleted"
    }
}

struct PutBackSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let report: PutBackReport

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(headline).font(.title2.weight(.bold))
            List {
                ForEach(report.restored, id: \.path) { restored in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(restored.item.name).lineLimit(1)
                            Text(restored.path.abbreviated(home: model.services.home)).font(.callout)
                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button("Show in Finder") { model.reveal(restored.path) }
                    }
                }
                ForEach(report.failures) { failure in
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(failure.item.name) is still in the Trash").lineLimit(1)
                        Text(failure.reason).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(height: min(260, CGFloat(report.restored.count + report.failures.count) * 50 + 20))
            .clipShape(.rect(cornerRadius: 8))
            HStack {
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(24).frame(width: 480)
    }

    private var headline: String {
        let count = report.restored.count
        return count == 0 ? "Nothing was put back" : "Put back \(count.formatted()) \(count == 1 ? "item" : "items")"
    }
}

struct CleaningOverlay: View {
    let cleaning: (done: Int, total: Int, name: String)

    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.25)).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 12) {
                Text("Cleaning").font(.title3.weight(.semibold))
                ProgressView(value: Double(cleaning.done), total: Double(max(1, cleaning.total)))
                Text(cleaning.name).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .padding(24).frame(width: 360).background(.regularMaterial, in: .rect(cornerRadius: 14))
        }
    }
}
