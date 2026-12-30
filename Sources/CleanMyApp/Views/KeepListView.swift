import CleanCore
import SwiftUI
import UniformTypeIdentifiers

/// Files and folders the user has put off limits.
struct KeepListView: View {
    @Environment(AppModel.self) private var model
    @State private var choosing = false
    @State private var dropping = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.keepListUnreadable { damaged } else if model.keptFiles.isEmpty { empty } else { list }
        }
        .navigationTitle("Never Delete")
        .overlay { if dropping { Rectangle().strokeBorder(Theme.safe, lineWidth: 3).allowsHitTesting(false) } }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            model.keep(files)
            return !files.isEmpty
        } isTargeted: { dropping = $0 }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): model.keep(urls)
            case .failure(let error): model.problem = error.localizedDescription
            }
        }
        .fileDialogMessage("Choose files or folders that Clean My App should never delete.")
        .fileDialogConfirmationLabel("Never Delete")
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Files you always want to keep").font(.title.weight(.bold))
                Text("Clean My App won’t delete anything on this list, anything inside it, or a folder that contains it. Files stay protected if you rename or move them.")
                    .foregroundStyle(.secondary).lineLimit(4)
            }
            Spacer(minLength: 0)
            Button("Add Files or Folders…") { choosing = true }
                .buttonStyle(.borderedProminent).controlSize(.large).fixedSize().disabled(model.keepListUnreadable)
        }
        .padding(20)
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("Nothing on the list yet", systemImage: "lock.shield")
        } description: {
            Text("Add files or folders with the button above, or drag them here from Finder.")
        }
        .frame(maxHeight: .infinity)
    }

    private var damaged: some View {
        ContentUnavailableView {
            Label("The list can’t be read", systemImage: "exclamationmark.triangle")
        } description: {
            Text("Its file is damaged. To be safe, Clean My App won’t delete anything until you start a new list and add your files again.")
        } actions: {
            Button("Start a New List") { model.resetKeepList() }
        }
        .frame(maxHeight: .infinity)
    }

    private var list: some View {
        List(model.keptFiles) { file in
            let exists = FileManager.default.fileExists(atPath: file.path)
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: file.path)).resizable().frame(width: 32, height: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(exists ? file.path.abbreviated(home: model.services.home) : "Not found. It may have been deleted, or its disk isn’t connected.")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(file.path)
                }
                Spacer(minLength: 16)
                Button("Show in Finder", systemImage: "magnifyingglass") { model.reveal(file.path) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).tint(.primary).help("Show in Finder").disabled(!exists)
                Button("Remove from List") { model.stopKeeping(file) }
                    .help("Allow Clean My App to delete it again. The file itself isn’t touched.")
            }
            .padding(.vertical, 5)
        }
        .listStyle(.inset)
    }
}
