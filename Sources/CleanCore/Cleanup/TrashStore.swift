import Foundation

public struct PutBackReport: Sendable {
    public struct Restored: Sendable {
        public let item: CleanItem
        public let path: String
    }

    public var restored: [Restored] = []
    public var failures: [CleanupReport.Failure] = []
}

/// Lists what's in the Trash, and puts things back where they came from.
public struct TrashStore: Sendable {
    public struct Problem: Error, LocalizedError {
        public let errorDescription: String?
    }

    public let folder: String
    private let policy: SafetyPolicy
    private let history: HistoryStore?

    public init(home: String, policy: SafetyPolicy, history: HistoryStore?) {
        self.folder = home + "/.Trash"
        self.policy = policy
        self.history = history
    }

    /// Everything in the Trash right now, whatever its size.
    public func items() async -> [CleanItem] {
        let origins = await origins()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else {
            // Without Full Disk Access the Trash can't be listed, but the history knows what
            // this app moved there. Anything it says is checked against the file itself.
            return await history?.entries().compactMap { entry in
                guard let path = entry.trashPath, let name = PathTools.names(path).last, path == folder + "/" + name,
                      SafetyPolicy.isCanonical(path), let identity = FileIdentity(path: path), identity == entry.identity else { return nil }
                return item(at: path, origin: origins(name, identity))
            } ?? []
        }
        return names.filter { $0 != ".DS_Store" && $0 != ".localized" }.compactMap { name in
            let path = folder + "/" + name
            return item(at: path, origin: origins(name, FileIdentity(path: path)))
        }
    }

    /// Finds where things in the Trash came from. It only believes what this app moved itself
    /// since it opened, and what macOS noted down, which other programs need Full Disk Access
    /// to change. The history file isn't used, because any program can write it.
    private func origins() async -> (_ name: String, _ identity: FileIdentity?) -> String? {
        let moved = await history?.movedSinceOpening ?? [:]
        let records = records()
        return { name, identity in identity.flatMap { moved[$0] } ?? records[name] }
    }

    /// macOS writes these within a few seconds of moving something.
    private func records() -> [String: String] {
        FileManager.default.contents(atPath: folder + "/.DS_Store").map(PutBackRecords.parse) ?? [:]
    }

    private func item(at path: String, origin: String?) -> CleanItem? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        let size = SizeMeter.measure(path)
        return CleanItem(
            path: path, name: origin.map { ($0 as NSString).lastPathComponent }, category: .trash,
            group: "In the Trash", safety: .review, bytes: size.bytes, fileCount: size.files,
            modified: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)),
            isDirectory: info.st_mode & S_IFMT == S_IFDIR,
            identity: FileIdentity(device: info.st_dev, inode: info.st_ino), originalPath: origin)
    }

    /// Moves items back to their original folders. Never replaces anything.
    public func putBack(_ items: [CleanItem]) async -> PutBackReport {
        var report = PutBackReport()
        for item in items {
            do {
                report.restored.append(.init(item: item, path: try await putBack(item)))
            } catch {
                report.failures.append(.init(item: item, reason: error.localizedDescription))
            }
        }
        await history?.markRestored(Set(report.restored.map(\.item.path)))
        return report
    }

    private func putBack(_ item: CleanItem) async throws -> String {
        guard item.category == .trash, PathTools.isInside(item.path, folder), policy.refusal(for: item.path) == nil else {
            throw Problem(errorDescription: "It isn’t in the Trash.")
        }
        let trusted = await origins()((item.path as NSString).lastPathComponent, FileIdentity(path: item.path))
        guard let destination = item.originalPath, destination == trusted else {
            throw Problem(errorDescription: "Its original folder isn’t known. Drag it out of the Trash in Finder.")
        }
        // The same allowlist as for deleting, so a wrong record can't place a file
        // somewhere only this app is allowed to write.
        guard policy.refusal(for: destination) == nil, !PathTools.isInside(destination, folder) else {
            throw Problem(errorDescription: "Its original location is protected. Use Put Back in Finder instead.")
        }
        try SecureRemover.move(item.path, identity: item.identity, to: destination)
        return destination
    }
}
