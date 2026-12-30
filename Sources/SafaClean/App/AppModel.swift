import AppKit
import CleanCore
import Observation

enum Destination: Hashable {
    case overview
    case category(CleanCategory)
    case folders
    case organize
    case keepList
    case history
}

/// A deletion waiting for the user to confirm it.
struct PendingClean: Identifiable {
    let id = UUID()
    let title: String
    let items: [CleanItem]
    /// Support files of apps being uninstalled. Included unless the user opts out.
    var related: [CleanItem] = []
    /// Where another app that needs those support files is, if there is one.
    var sharedWith: String?
}

@MainActor @Observable
final class AppModel {
    enum Phase { case welcome, scanning, ready }

    private(set) var phase = Phase.welcome
    private(set) var progress = ScanProgress()
    private(set) var result: ScanResult?
    private(set) var itemsByCategory: [CleanCategory: [CleanItem]] = [:]
    private(set) var disk: DiskSpace?
    private(set) var hasFullAccess = false
    private(set) var runningApps: Set<String> = []
    private(set) var cleaning: (done: Int, total: Int, name: String)?
    private(set) var isOrganizing = false

    var destination: Destination? = .overview
    var selection: Set<String> = []
    var pending: PendingClean?
    var report: CleanupReport?
    var putBackReport: PutBackReport?
    /// Something the user asked for that didn't work.
    var problem: String?
    private(set) var keptFiles: [KeptFile] = []
    private(set) var keepListUnreadable = false

    @ObservationIgnored let services = Services.live()
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var deletable: Set<String> = []
    /// Items deleted in this session, by where they are in the Trash, so putting one back
    /// returns it to its list.
    @ObservationIgnored private var recentlyTrashed: [String: [CleanItem]] = [:]

    var isBusy: Bool { phase == .scanning || cleaning != nil || isOrganizing }

    init() { refreshSystemState() }

    // MARK: - Access

    func refreshSystemState() {
        hasFullAccess = FullDiskAccess.isGranted(home: services.home)
        disk = services.diskSpace()
        services.keep.refresh()
        showKeepList()
        runningApps = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() })
    }

    func openAccessSettings() { NSWorkspace.shared.open(FullDiskAccess.settingsURL) }

    func relaunch() {
        let options = NSWorkspace.OpenConfiguration()
        options.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: options) { _, error in
            guard error == nil else { return }
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }

    // MARK: - Scanning

    func startScan() {
        guard !isBusy else { return }
        refreshSystemState()
        phase = .scanning
        progress = ScanProgress()
        let services = services
        let fullAccess = hasFullAccess
        scanTask = Task {
            let outcome = await Task.detached { () -> ScanResult? in
                var found = try? await services.scanner(fullAccess: fullAccess).scan { update in
                    Task { @MainActor in self.show(update) }
                }
                found?.setTrash(await services.trash.items(), folder: services.trash.folder)
                return found
            }.valueWithCancellation()
            finishScan(outcome)
        }
    }

    func stopScan() { scanTask?.cancel() }

    private func show(_ update: ScanProgress) {
        if phase == .scanning, update.files >= progress.files { progress = update }
    }

    private func finishScan(_ outcome: ScanResult?) {
        scanTask = nil
        refreshSystemState()
        guard let outcome else {
            phase = result == nil ? .welcome : .ready
            return
        }
        apply(outcome)
        selection = Set(quickCleanItems.map(\.id))
        phase = .ready
    }

    private func apply(_ new: ScanResult) {
        result = new
        itemsByCategory = Dictionary(grouping: new.items, by: \.category)
        deletable = Set(new.items.lazy.filter(services.cleanup.canDelete).map(\.id))
        selection.formIntersection(deletable)
    }

    // MARK: - Reading results

    func items(_ category: CleanCategory) -> [CleanItem] { itemsByCategory[category] ?? [] }
    func bytes(_ category: CleanCategory) -> Int64 { items(category).total }

    func isRunning(_ item: CleanItem) -> Bool {
        guard let id = item.ownerBundleID?.lowercased() else { return false }
        return runningApps.contains(id)
    }

    /// Caches and logs that rebuild themselves, leaving out apps that are open now.
    var quickCleanItems: [CleanItem] {
        [CleanCategory.caches, .logs, .developer].flatMap(items)
            .filter { $0.safety == .safe && !$0.needsAdmin && !isRunning($0) && deletable.contains($0.id) }
    }

    func canDelete(_ item: CleanItem) -> Bool {
        _ = keptFiles // Redraws locks when the list changes.
        return deletable.contains(item.id) || services.cleanup.canDelete(item)
    }

    /// Why an item can't be deleted, for the lock next to it.
    func lockReason(_ item: CleanItem) -> String {
        services.cleanup.refusal(for: item)?.reason ?? "This location is protected."
    }

    // MARK: - Never Delete list

    func keep(_ urls: [URL]) { changeKeepList { try $0.add(urls) } }
    func stopKeeping(_ file: KeptFile) { changeKeepList { try $0.remove(file.id) } }
    func resetKeepList() { changeKeepList { try $0.reset() } }

    /// The entry for exactly this file, if it has one.
    func kept(_ item: CleanItem) -> KeptFile? { keptFiles.first { $0.path == item.path } }

    private func changeKeepList(_ change: (KeepList) throws -> Void) {
        do { try change(services.keep) } catch {
            problem = "The Never Delete list wasn’t changed. \(error.localizedDescription)"
        }
        showKeepList()
    }

    private func showKeepList() {
        let files = services.keep.files, unreadable = services.keep.isUnreadable
        guard files != keptFiles || unreadable != keepListUnreadable else { return }
        keptFiles = files
        keepListUnreadable = unreadable
        // Work out again what may be deleted, and drop anything now protected.
        if let result { apply(result) }
    }

    // MARK: - Selecting

    func setSelected(_ selected: Bool, _ items: [CleanItem]) {
        let ids = items.filter(canDelete).map(\.id)
        if selected { selection.formUnion(ids) } else { selection.subtract(ids) }
    }

    func selected(in items: [CleanItem]) -> [CleanItem] { items.filter { selection.contains($0.id) } }

    // MARK: - Cleaning

    /// Every deletion goes through here, so nothing is removed without a confirmation.
    func requestClean(_ items: [CleanItem], title: String) {
        // Remember which files these are now, in case something is swapped while the sheet is open.
        let chosen = Set(items.map(\.id))
        let allowed = items.filter { canDelete($0) && !PathTools.hasAncestor($0.path, in: chosen) }.map { item in
            guard item.identity == nil else { return item }
            var item = item
            item.identity = FileIdentity(path: item.path)
            return item
        }
        guard !allowed.isEmpty, !isBusy else { return }
        refreshSystemState()
        let apps = allowed.filter { $0.category == .applications && $0.app?.kind != .game }
        guard !apps.isEmpty else {
            pending = PendingClean(title: title, items: allowed)
            return
        }
        let finder = services.related
        let everyApp = self.items(.applications)
        Task {
            let (related, sharedWith) = await Task.detached {
                let removing = Set(apps.map(\.path))
                let shared = apps.map { finder.sharesFiles($0, with: everyApp, removing: removing) }
                let alone = zip(apps, shared).filter { $0.1 == nil }.map(\.0)
                return (alone.flatMap(finder.find), shared.compactMap { $0 }.first)
            }.value
            let chosen = Set(allowed.map(\.id))
            var seen = Set<String>()
            pending = PendingClean(
                title: title, items: allowed,
                related: related.filter { canDelete($0) && !chosen.contains($0.id) && seen.insert($0.id).inserted },
                sharedWith: sharedWith)
        }
    }

    func confirm(_ items: [CleanItem]) {
        pending = nil
        guard !items.isEmpty, cleaning == nil else { return }
        cleaning = (0, items.count, items[0].name)
        let cleanup = services.cleanup
        Task {
            let report = await cleanup.clean(items) { index, item in
                Task { @MainActor in
                    guard let current = self.cleaning, index >= current.done else { return }
                    self.cleaning = (index, items.count, item.name)
                }
            }
            finishCleaning(report)
        }
    }

    private func finishCleaning(_ report: CleanupReport) {
        cleaning = nil
        if var updated = result {
            for removed in report.removed {
                let dropped = updated.remove([removed.item])
                if let path = removed.trashPath, !path.isEmpty { recentlyTrashed[path] = dropped }
            }
            apply(updated)
        }
        disk = services.diskSpace()
        self.report = report
        Task { await refreshTrash() }
    }

    // MARK: - Trash

    /// Lists the Trash again, so it includes things deleted in Finder since the scan.
    func refreshTrash() async {
        let store = services.trash
        let items = await Task.detached { await store.items() }.value
        guard var updated = result else { return }
        updated.setTrash(items, folder: store.folder)
        apply(updated)
    }

    func emptyTrash() {
        Task {
            await refreshTrash()
            requestClean(items(.trash), title: "Empty Trash")
        }
    }

    func putBack(_ items: [CleanItem]) {
        guard !items.isEmpty, !isBusy else { return }
        let store = services.trash
        Task {
            let report = await Task.detached { await store.putBack(items) }.value
            if var updated = result {
                updated.remove(report.restored.map(\.item))
                for restored in report.restored {
                    updated.restore(
                        restored.path, bytes: restored.item.bytes, isDirectory: restored.item.isDirectory,
                        listing: recentlyTrashed.removeValue(forKey: restored.item.path)
                            ?? (restored.item.isDirectory ? [] : [restored.item.putBack(at: restored.path)]))
                }
                apply(updated)
            }
            await refreshTrash()
            putBackReport = report
        }
    }

    // MARK: - Organizing

    /// Moves files into folders. Returns nil when it couldn't start.
    func organize(_ groups: [OrganizeGroup], in folder: String) async -> OrganizeReport? {
        guard !isBusy else { return nil }
        isOrganizing = true
        defer { isOrganizing = false }
        do {
            let report = try await services.organizer.move(groups, in: folder)
            follow(report)
            return report
        } catch {
            problem = "Nothing was moved. \(error.localizedDescription)"
            return nil
        }
    }

    func undoOrganize(_ run: OrganizeRun) async -> OrganizeReport {
        isOrganizing = true
        defer { isOrganizing = false }
        let report = await services.organizer.undo(run)
        follow(report)
        return report
    }

    /// Keeps the other lists right, so a file that moved can still be found and deleted there.
    private func follow(_ report: OrganizeReport) {
        guard var updated = result, !report.moved.isEmpty else { return }
        for moved in report.moved { updated.move(moved.from, to: moved.to, bytes: moved.bytes) }
        apply(updated)
    }

    func quit(_ bundleID: String) {
        for app in NSWorkspace.shared.runningApplications
        where app.bundleIdentifier?.lowercased() == bundleID.lowercased() { app.terminate() }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            refreshSystemState()
        }
    }

    // MARK: - Finder

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func copyPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }
}

extension Task where Failure == Never {
    /// Waits for a detached task, and passes cancellation on to it.
    func valueWithCancellation() async -> Success {
        await withTaskCancellationHandler { await value } onCancel: { cancel() }
    }
}

extension CleanItem {
    /// How something that was trashed before this session is listed until the next scan.
    func putBack(at path: String) -> CleanItem {
        CleanItem(
            path: path, category: .largeFiles, group: "Put back from the Trash", safety: .review, bytes: bytes,
            fileCount: fileCount, modified: modified, isDirectory: isDirectory, identity: identity)
    }
}

extension Sequence<CleanItem> {
    var total: Int64 { reduce(0) { $0 + $1.bytes } }
}
