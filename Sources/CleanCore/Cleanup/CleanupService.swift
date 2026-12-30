import Foundation

public enum RemovalMode: String, Codable, Sendable { case trash, permanent }

public struct CleanupReport: Sendable {
    public struct Removed: Sendable {
        public let item: CleanItem
        public let bytes: Int64
        /// Where it is now, if it went to the Trash.
        public let trashPath: String?
    }

    public struct Failure: Sendable, Identifiable {
        public var id: String { item.path }
        public let item: CleanItem
        public let reason: String
    }

    public var removed: [Removed] = []
    public var failures: [Failure] = []

    public init() {}

    /// Space available right away. Things in the Trash still take up room.
    public var freedNow: Int64 { removed.filter { $0.trashPath == nil }.reduce(0) { $0 + $1.bytes } }
    public var movedToTrash: Int64 { removed.filter { $0.trashPath != nil }.reduce(0) { $0 + $1.bytes } }
}

/// Moves something to the Trash after asking for an administrator's password.
public protocol AdminTrasher: Sendable {
    func moveToTrash(_ url: URL) async throws
}

/// The only way anything gets deleted.
public struct CleanupService: Sendable {
    public typealias Trasher = @Sendable (URL) throws -> URL?

    private let policy: SafetyPolicy
    private let keep: KeepList?
    private let history: HistoryStore?
    private let admin: (any AdminTrasher)?
    private let trash: Trasher

    public init(
        policy: SafetyPolicy, keep: KeepList? = nil, history: HistoryStore? = nil, admin: (any AdminTrasher)? = nil,
        trash: @escaping Trasher = CleanupService.systemTrash
    ) {
        self.policy = policy
        self.keep = keep
        self.history = history
        self.admin = admin
        self.trash = trash
    }

    /// Only things that rebuild themselves, or are in the Trash already, skip the Trash. The
    /// location has to agree with the scan: a mislabelled document still goes to the Trash.
    public func mode(for item: CleanItem) -> RemovalMode {
        if policy.isInTrash(item.path) { return .permanent }
        return item.safety == .safe && !item.needsAdmin && policy.rebuildsItself(item.path) ? .permanent : .trash
    }

    public func canDelete(_ item: CleanItem) -> Bool { refusal(for: item) == nil }

    /// The reason an item has to stay, or nil.
    public func refusal(for item: CleanItem) -> SafetyPolicy.Refusal? {
        if let kept = keep?.refusal(for: item.path) { return kept }
        if item.safety == .protected { return .init(reason: "This item is view-only.") }
        return policy.refusal(for: item.path)
    }

    public func clean(
        _ items: [CleanItem], onProgress: @escaping @Sendable (Int, CleanItem) -> Void = { _, _ in }
    ) async -> CleanupReport {
        var report = CleanupReport()
        for (index, item) in items.enumerated() {
            if Task.isCancelled { break }
            onProgress(index, item)
            do {
                report.removed.append(try await remove(item))
            } catch {
                report.failures.append(.init(item: item, reason: error.localizedDescription))
            }
        }
        await history?.append(report)
        return report
    }

    private func remove(_ item: CleanItem) async throws -> CleanupReport.Removed {
        keep?.refresh()
        if let refusal = refusal(for: item) { throw refusal }

        switch mode(for: item) {
        case .permanent:
            let outcome = try await Self.onLargeStack {
                Result { () throws(RemovalError) in
                    try SecureRemover.remove(item.path, identity: item.identity, contentsOnly: item.contentsOnly)
                }
            }
            // A file or two may be locked or in use. Report what was really freed, and only
            // call it a failure when nothing could be deleted.
            if let problem = outcome.problem, outcome.freed == 0 { throw problem }
            return .init(item: item, bytes: outcome.freed, trashPath: nil)

        case .trash:
            try SecureRemover.verify(item.path, identity: item.identity)
            do {
                if item.needsAdmin { throw RemovalError.needsAdmin }
                let destination = try trash(item.url)
                try Self.confirmMoved(item, to: destination?.path)
                return .init(item: item, bytes: item.bytes, trashPath: destination?.path ?? "")
            } catch {
                guard let admin, Self.isPermissionProblem(error) else { throw error }
                try SecureRemover.verify(item.path, identity: item.identity)
                try await admin.moveToTrash(item.url)
                try Self.confirmMoved(item, to: nil)
                return .init(item: item, bytes: item.bytes, trashPath: "")
            }
        }
    }

    /// The system calls for the Trash take a path, so another program could swap the file just
    /// before. This checks that the scanned file is the one that moved. Anything else stays in
    /// the Trash: the path can't be trusted anymore, so moving it "back" could expose it.
    private static func confirmMoved(_ item: CleanItem, to destination: String?) throws(RemovalError) {
        guard let identity = item.identity else { return }
        if let destination, let moved = FileIdentity(path: destination) {
            // A file only gets a new number when it's copied to another disk, and then the
            // original is gone.
            if moved == identity || (moved.device != identity.device && identity.currentPath == nil) { return }
            throw .swapped
        }
        if let now = identity.currentPath, Set(PathTools.names(now)).isDisjoint(with: [".Trash", ".Trashes"]) {
            throw .swapped
        }
    }

    public static let systemTrash: Trasher = { url in
        var destination: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &destination)
        return destination as URL?
    }

    static func isPermissionProblem(_ error: any Error) -> Bool {
        if error as? RemovalError == .needsAdmin { return true }
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSFileWriteNoPermissionError { return true }
        if error.domain == NSPOSIXErrorDomain, [EPERM, EACCES].contains(Int32(error.code)) { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(isPermissionProblem) ?? false
    }

    /// Deleting recurses once per folder level, which can outgrow a default thread stack.
    private static func onLargeStack<T: Sendable>(
        _ body: @escaping @Sendable () -> Result<T, RemovalError>
    ) async throws -> T {
        try await withCheckedContinuation { (continuation: CheckedContinuation<Result<T, RemovalError>, Never>) in
            let thread = Thread { continuation.resume(returning: body()) }
            thread.stackSize = 16 << 20
            thread.qualityOfService = .userInitiated
            thread.start()
        }.get()
    }
}
