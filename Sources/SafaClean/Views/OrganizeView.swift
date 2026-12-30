import CleanCore
import SwiftUI

/// Shows which files would go into which folders, and moves them when the user agrees.
struct OrganizeView: View {
    @Environment(AppModel.self) private var model
    static let groupingKey = "organizeBy"
    @AppStorage(groupingKey) private var grouping = Organizer.Grouping.related
    @State private var folder: String?
    @State private var plan: OrganizePlan?
    @State private var problem: String?
    @State private var lastRun: OrganizeRun?
    /// Files the user unticked.
    @State private var left: Set<String> = []
    @State private var edited = false
    @State private var reloads = 0
    @State private var choosing = false
    @State private var report: OrganizeReport?

    private var current: String { folder ?? model.services.home + "/Downloads" }
    private var name: String { (current as NSString).lastPathComponent }

    /// What would move if the button was clicked now.
    private var chosen: [OrganizeGroup] {
        (plan?.groups ?? []).compactMap { group in
            var group = group
            group.files.removeAll { left.contains($0.path) }
            return group.files.isEmpty ? nil : group
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let lastRun {
                undoBar(lastRun)
                Divider()
            }
            content
        }
        .navigationTitle("Organize")
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): folder = url.path
            case .failure(let error): model.problem = error.localizedDescription
            }
        }
        .fileDialogMessage("Choose a folder to organize.")
        .fileDialogConfirmationLabel("Choose")
        .task(id: Reload(folder: current, grouping: grouping, count: reloads, finishedAt: model.result?.finishedAt)) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Files may have changed in Finder, but don't throw away names that were typed here.
            if !edited, !model.isBusy { reloads += 1 }
        }
        .sheet(isPresented: Binding(get: { report != nil }, set: { if !$0 { report = nil } })) {
            if let report { StayedSheet(report: report) }
        }
    }

    private struct Reload: Equatable { let folder: String; let grouping: Organizer.Grouping; let count: Int; let finishedAt: Date? }

    private func load() async {
        let organizer = model.services.organizer, folder = current
        let answer: Result<OrganizePlan, any Error>
        do { answer = .success(try await organizer.plan(for: folder, by: grouping)) } catch { answer = .failure(error) }
        let run = await organizer.lastRun(in: folder)
        guard !Task.isCancelled else { return }
        lastRun = run
        left = []
        edited = false
        switch answer {
        case .success(let new): (plan, problem) = (new, nil)
        case .failure(let error): (plan, problem) = (nil, error.localizedDescription)
        }
    }

    // MARK: - Top

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Put related files together").font(.title.weight(.bold))
                Text("Moves the loose files in a folder into folders inside it. Check the list first. You can undo it afterwards.")
                    .foregroundStyle(.secondary).lineLimit(3)
            }
            HStack(spacing: 16) {
                Menu {
                    ForEach(["Downloads", "Desktop", "Documents", "Movies", "Pictures", "Music"], id: \.self) { name in
                        Button(name) { folder = model.services.home + "/" + name }
                    }
                    Divider()
                    Button("Choose Folder…") { choosing = true }
                } label: {
                    Label(name, systemImage: "folder").labelStyle(.titleAndIcon)
                }
                .fixedSize().help(current.abbreviated(home: model.services.home)).accessibilityLabel("Folder to organize: \(name)")
                Picker("Group files", selection: $grouping) {
                    Text("By name and type").tag(Organizer.Grouping.related)
                    Text("By type only").tag(Organizer.Grouping.kind)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help("By name and type: files that share a name go together, and the rest are sorted by type.")
            }
            .disabled(model.isBusy)
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func undoBar(_ run: OrganizeRun) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.safe).accessibilityHidden(true)
            Text("Moved \(files(run.fileCount)) into \(folders(run.folderCount))")
            Text(run.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
            Spacer()
            Button("Undo") { Task { await finish(await model.undoOrganize(run)) } }
                .disabled(model.isBusy).help("Move the files back to where they were")
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
    }

    // MARK: - The list

    @ViewBuilder private var content: some View {
        if let problem {
            ContentUnavailableView("Can’t organize “\(name)”", systemImage: "folder.badge.questionmark", description: Text(problem))
                .frame(maxHeight: .infinity)
        } else if let plan, plan.groups.isEmpty, plan.staying.isEmpty {
            ContentUnavailableView("No loose files in “\(name)”", systemImage: "folder",
                description: Text("Folders stay as they are. Choose another folder to organize."))
                .frame(maxHeight: .infinity)
        } else if let plan {
            List {
                if plan.groups.isEmpty {
                    Text("The files here don’t go together, so there’s nothing to move.").foregroundStyle(.secondary).padding(.vertical, 6)
                }
                ForEach(plan.groups.indices, id: \.self) { group($0, in: plan) }
                if !plan.staying.isEmpty { staying(plan.staying) }
            }
            .listStyle(.inset)
            Divider()
            bottomBar
        } else {
            Color.clear
        }
    }

    private func group(_ index: Int, in plan: OrganizePlan) -> some View {
        let group = plan.groups[index]
        return Section {
            ForEach(group.files) { file in
                HStack(spacing: 10) {
                    Toggle(isOn: ticked([file])) { Text("Move \(file.name)") }.toggleStyle(.checkbox).labelsHidden()
                    Image(nsImage: NSWorkspace.shared.icon(forFile: file.path)).resizable().frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                    Text(file.name).lineLimit(1).truncationMode(.middle).help(file.name)
                        .foregroundStyle(left.contains(file.path) ? .secondary : .primary)
                    Spacer(minLength: 16)
                    Button("Show in Finder", systemImage: "magnifyingglass") { model.reveal(file.path) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).tint(.primary).help("Show in Finder")
                    Text(file.bytes.size).monospacedDigit().foregroundStyle(.secondary).frame(width: 84, alignment: .trailing)
                }
                .padding(.leading, 26)
            }
        } header: {
            HStack(spacing: 10) {
                Toggle(isOn: ticked(group.files)) { Text("Move every file in this group") }.toggleStyle(.checkbox).labelsHidden()
                Image(systemName: "folder.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Folder name", text: folderName(index)).textFieldStyle(.roundedBorder).frame(width: 230)
                Text(plan.hasFolder(named: group.folderName) ? "Goes into your existing folder" : "New folder").foregroundStyle(.secondary)
                Spacer(minLength: 16)
                Text(files(group.files.count)).foregroundStyle(.secondary)
                Text(group.files.reduce(0) { $0 + $1.bytes }.size).monospacedDigit().frame(width: 84, alignment: .trailing)
            }
            .font(.body).foregroundStyle(.primary).padding(.vertical, 6)
        }
    }

    private func staying(_ files: [OrganizePlan.Staying]) -> some View {
        DisclosureGroup {
            ForEach(files) { file in
                HStack(spacing: 12) {
                    Text(file.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 16)
                    Text(file.reason).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        } label: {
            Text("\(self.files(files.count)) will stay where \(files.count == 1 ? "it is" : "they are")").foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }

    private var bottomBar: some View {
        let groups = chosen, count = groups.reduce(0) { $0 + $1.files.count }
        return HStack {
            Text(count == 0 ? "Nothing selected" : "\(files(count)) into \(folders(Set(groups.map(\.folderName)).count))")
                .monospacedDigit().foregroundStyle(count == 0 ? .secondary : .primary)
            Spacer()
            Button(count == 0 ? "Organize" : "Organize \(files(count))") {
                Task { if let report = await model.organize(groups, in: current) { await finish(report) } }
            }
            .buttonStyle(.borderedProminent).disabled(count == 0 || model.isBusy)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    // MARK: - Changes

    private func finish(_ report: OrganizeReport) async {
        await load()
        if !report.failures.isEmpty { self.report = report }
    }

    private func ticked(_ files: [LooseFile]) -> Binding<Bool> {
        let paths = files.map(\.path)
        return Binding {
            !paths.allSatisfy(left.contains)
        } set: { on in
            edited = true
            if on { left.subtract(paths) } else { left.formUnion(paths) }
        }
    }

    private func folderName(_ index: Int) -> Binding<String> {
        Binding {
            plan?.groups.indices.contains(index) == true ? plan?.groups[index].folderName ?? "" : ""
        } set: { new in
            guard plan?.groups.indices.contains(index) == true, plan?.groups[index].folderName != new else { return }
            edited = true
            plan?.groups[index].folderName = new
        }
    }

    private func files(_ count: Int) -> String { "\(count.formatted()) \(count == 1 ? "file" : "files")" }
    private func folders(_ count: Int) -> String { "\(count.formatted()) \(count == 1 ? "folder" : "folders")" }
}

/// Files that couldn't be moved, and why.
private struct StayedSheet: View {
    @Environment(\.dismiss) private var dismiss
    let report: OrganizeReport

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(report.failures.count == 1 ? "1 file wasn’t moved" : "\(report.failures.count.formatted()) files weren’t moved")
                .font(.title2.weight(.bold))
            if !report.moved.isEmpty { Text(report.moved.count == 1 ? "1 file was moved." : "\(report.moved.count.formatted()) files were moved.") }
            List(Array(report.failures.enumerated()), id: \.offset) { _, failure in
                VStack(alignment: .leading, spacing: 1) {
                    Text(failure.name).lineLimit(1).truncationMode(.middle)
                    Text(failure.reason).font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(height: min(260, CGFloat(report.failures.count) * 50 + 20)).clipShape(.rect(cornerRadius: 8))
            HStack {
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(24).frame(width: 480)
    }
}
