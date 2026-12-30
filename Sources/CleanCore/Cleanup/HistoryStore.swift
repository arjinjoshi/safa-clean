import Foundation

public struct HistoryEntry: Codable, Identifiable, Sendable, Hashable {
    public let id: UUID
    public let date: Date
    public let path: String
    public let name: String
    public let bytes: Int64
    public let mode: RemovalMode
    public let trashPath: String?
    /// Which file it was, so it can be recognised in the Trash later.
    public let identity: FileIdentity?
    public var restored = false
}

/// A list of what was deleted, kept only on this Mac and readable only by its owner.
public actor HistoryStore {
    private static let limit = 2000
    private let file: URL
    /// What was moved since the app opened. Unlike the file, other programs can't change it.
    private var movedNow: [FileIdentity: String] = [:]

    public init(folder: URL) { file = folder.appendingPathComponent("history.json") }

    public func entries() -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([HistoryEntry].self, from: data)) ?? []
    }

    func append(_ report: CleanupReport) {
        guard !report.removed.isEmpty else { return }
        for removed in report.removed where removed.trashPath != nil {
            if let identity = removed.item.identity { movedNow[identity] = removed.item.path }
        }
        let now = Date.now
        let new = report.removed.map {
            HistoryEntry(
                id: UUID(), date: now, path: $0.item.path, name: $0.item.name, bytes: $0.bytes,
                mode: $0.trashPath == nil ? .permanent : .trash, trashPath: $0.trashPath.flatMap { $0.isEmpty ? nil : $0 },
                identity: $0.item.identity)
        }
        save(Array((new + entries()).prefix(Self.limit)))
    }

    func movedHere(_ identity: FileIdentity?, from path: String) -> Bool {
        identity.map { movedNow[$0] == path } ?? false
    }

    func markRestored(_ trashPaths: Set<String>) {
        guard !trashPaths.isEmpty else { return }
        save(entries().map { entry in
            guard let path = entry.trashPath, trashPaths.contains(path) else { return entry }
            var entry = entry
            entry.restored = true
            return entry
        })
    }

    public func clear() { save([]) }

    private func save(_ entries: [HistoryEntry]) {
        let files = FileManager.default
        try? files.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: file, options: .atomic)
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
