import Foundation

public struct ScanOptions: Sendable {
    /// Items below this are counted but not listed.
    public var smallestItem: Int64 = 64 * 1024
    public var smallestFolder: Int64 = 1024 * 1024
    public var smallestMedia: Int64 = 1024 * 1024
    public var smallestInstaller: Int64 = 1024 * 1024
    public var smallestLargeFile: Int64 = 50 * 1024 * 1024

    public init() {}
}

public struct DiskScanner: Sendable {
    private let rules: RuleBook
    private let options: ScanOptions

    public init(rules: RuleBook, options: ScanOptions = ScanOptions()) {
        self.rules = rules
        self.options = options
    }

    /// Scans every root. Throws `CancellationError` if the task is cancelled.
    public func scan(onProgress: @escaping @Sendable (ScanProgress) -> Void = { _ in }) async throws -> ScanResult {
        let started = Date.now
        let walker = DiskWalker(rules: rules, options: options)
        let reporter = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                onProgress(walker.snapshot())
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
        defer { reporter.cancel() }

        let output = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Thread.detachNewThread { continuation.resume(returning: walker.run()) }
            }
        } onCancel: {
            walker.cancel()
        }
        guard let output else { throw CancellationError() }

        let items = output.items.map { item in
            guard item.category == .applications, item.isDirectory else { return item }
            return AppCatalog.describe(item)
        }
        return ScanResult(
            items: items, folders: output.folders, scannedBytes: output.bytes,
            fileCount: output.files, unreadable: output.unreadable,
            duration: Date.now.timeIntervalSince(started))
    }
}

/// Adds up one folder or file. Used for things outside a full scan, such as an app's support files.
public enum SizeMeter {
    public static func measure(_ path: String) -> (bytes: Int64, files: Int) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return (0, 0) }
        guard info.st_mode & S_IFMT == S_IFDIR else { return (Int64(info.st_blocks) * 512, 1) }
        let reader = DirectoryReader()
        var total: Int64 = 0
        var files = 0
        var links = Set<UInt64>()
        var pending = [path]
        while let folder = pending.popLast() {
            let fd = open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { continue }
            _ = reader.read(fd: fd) { entry in
                switch entry.kind {
                case .directory where !entry.isMountPoint && !entry.isDataless:
                    pending.append(folder + "/" + entry.nameString)
                case .file:
                    files += 1
                    if entry.linkCount == 1 || links.insert(entry.inode).inserted {
                        total += entry.allocatedBytes
                    }
                default: break
                }
            }
            close(fd)
        }
        return (total, files)
    }

    /// Files directly inside a folder, largest first.
    public static func files(in folder: String, atLeast minimum: Int64 = 0) -> [(name: String, bytes: Int64, modified: Date, identity: FileIdentity)] {
        let fd = open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var found: [(name: String, bytes: Int64, modified: Date, identity: FileIdentity)] = []
        _ = DirectoryReader().read(fd: fd) { entry in
            guard entry.kind == .file, entry.allocatedBytes >= minimum else { return }
            found.append((
                entry.nameString, entry.allocatedBytes,
                Date(timeIntervalSince1970: TimeInterval(entry.modified)),
                FileIdentity(device: entry.device, inode: entry.inode)))
        }
        return found.sorted { $0.bytes > $1.bytes }
    }
}
