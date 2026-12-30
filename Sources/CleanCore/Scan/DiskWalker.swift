import Foundation

/// Walks folders on several threads and hands each one to the `RuleBook`, which decides
/// whether it becomes an item, is opened further, or is skipped.
///
/// Safety across threads: everything mutable is guarded by `condition`. Workers collect
/// results for one folder locally and publish them in a single locked step.
final class DiskWalker: @unchecked Sendable {
    struct Output {
        var items: [CleanItem]
        var folders: FolderIndex
        var bytes: Int64
        var files: Int
        var unreadable: [String]
    }

    private struct Job {
        let node: Int32
        let path: String
        let zone: Zone
    }

    private struct Node {
        let parent: Int32
        let name: String
        var bytes: Int64 = 0
    }

    private struct Claim {
        let template: ClaimTemplate
        let path: String
        let name: String
        let identity: FileIdentity
        let flags: UInt32
        let modified: Int
        let cloud: Bool
        var bytes: Int64 = 0
        var files = 0
    }

    /// What one folder produced, before it is published.
    private struct Batch {
        var children: [(name: String, zone: Zone, claim: Claim?)] = []
        var items: [CleanItem] = []
        var hardLinks: [(inode: UInt64, bytes: Int64)] = []
        var bytes: Int64 = 0
        var files = 0
    }

    private let rules: RuleBook
    private let options: ScanOptions
    private let condition = NSCondition()
    private var stack: [Job] = []
    private var active = 0
    private var cancelled = false
    private var nodes: [Node] = []
    private var claims: [Claim] = []
    private var items: [CleanItem] = []
    private var seenLinks = Set<UInt64>()
    private var unreadable: [String] = []
    private var progress = ScanProgress()

    init(rules: RuleBook, options: ScanOptions) {
        self.rules = rules
        self.options = options
    }

    func cancel() {
        condition.withLock {
            cancelled = true
            condition.broadcast()
        }
    }

    func snapshot() -> ScanProgress { condition.withLock { progress } }

    /// Blocks until the walk ends. Returns nil if it was cancelled.
    func run() -> Output? {
        for root in rules.roots {
            var info = stat()
            guard lstat(root, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
            nodes.append(Node(parent: -1, name: root))
            stack.append(Job(node: Int32(nodes.count - 1), path: root, zone: rules.zone(forRoot: root)))
        }
        let workers = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount))
        let group = DispatchGroup()
        for index in 0..<workers {
            group.enter()
            let thread = Thread { [self] in
                // Listing an iCloud folder must never trigger a download.
                _ = setiopolicy_np(
                    IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
                    IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
                work()
                group.leave()
            }
            thread.name = "scan-\(index)"
            thread.stackSize = 1 << 20
            thread.qualityOfService = .userInitiated
            thread.start()
        }
        group.wait()
        return condition.withLock { cancelled ? nil : finish() }
    }

    // MARK: - Workers

    private func work() {
        let reader = DirectoryReader()
        while let job = next() {
            autoreleasepool {
                var batch = Batch()
                let error = list(job, reader, into: &batch)
                publish(batch, for: job, error: error)
            }
        }
    }

    private func next() -> Job? {
        condition.withLock {
            while stack.isEmpty, active > 0, !cancelled { condition.wait() }
            guard !cancelled, let job = stack.popLast() else {
                condition.broadcast()
                return nil
            }
            active += 1
            return job
        }
    }

    private func list(_ job: Job, _ reader: DirectoryReader, into batch: inout Batch) -> Int32 {
        let fd = open(job.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return errno }
        defer { close(fd) }
        return reader.read(fd: fd) { entry in
            switch entry.kind {
            case .directory: visitFolder(entry, in: job, &batch)
            case .file: visitFile(entry, in: job, &batch)
            case .symlink, .other: break
            }
        }
    }

    private func visitFolder(_ entry: RawEntry, in job: Job, _ batch: inout Batch) {
        guard !entry.isMountPoint, !entry.isDataless else { return }
        let name = entry.nameString
        let path = job.path == "/" ? "/" + name : job.path + "/" + name
        switch rules.decide(folder: path, name: name, zone: job.zone) {
        case .skip:
            break
        case .enter(let zone):
            batch.children.append((name, zone, nil))
        case .claim(let template):
            let claim = Claim(
                template: template, path: path, name: name,
                identity: FileIdentity(device: entry.device, inode: entry.inode),
                flags: entry.flags, modified: entry.modified, cloud: job.zone.cloud)
            var zone = Zone()
            zone.carvable = template.carvable
            batch.children.append((name, zone, claim))
        }
    }

    private func visitFile(_ entry: RawEntry, in job: Job, _ batch: inout Batch) {
        batch.files += 1
        // A hard-linked file takes up space once, however many names it has.
        if entry.linkCount > 1 {
            batch.hardLinks.append((entry.inode, entry.allocatedBytes))
        } else {
            batch.bytes += entry.allocatedBytes
        }
        guard job.zone.claim < 0, entry.allocatedBytes >= options.smallestItem else { return }
        guard job.zone.itemizes || job.zone.policy != nil else { return }
        let name = entry.nameString
        guard let template = rules.classify(
            file: name, bytes: entry.allocatedBytes, zone: job.zone, options: options) else { return }
        batch.items.append(makeItem(
            template, path: job.path + "/" + name, name: name,
            identity: FileIdentity(device: entry.device, inode: entry.inode), flags: entry.flags,
            modified: entry.modified, cloud: job.zone.cloud, bytes: entry.allocatedBytes,
            files: 1, isDirectory: false))
    }

    private func publish(_ batch: Batch, for job: Job, error: Int32) {
        condition.withLock {
            var bytes = batch.bytes
            for link in batch.hardLinks where seenLinks.insert(link.inode).inserted {
                bytes += link.bytes
            }
            nodes[Int(job.node)].bytes += bytes
            if job.zone.claim >= 0 {
                claims[Int(job.zone.claim)].bytes += bytes
                claims[Int(job.zone.claim)].files += batch.files
            }
            for child in batch.children {
                nodes.append(Node(parent: job.node, name: child.name))
                var zone = child.zone
                if let claim = child.claim {
                    claims.append(claim)
                    zone.claim = Int32(claims.count - 1)
                }
                stack.append(Job(
                    node: Int32(nodes.count - 1), path: job.path + "/" + child.name, zone: zone))
            }
            items.append(contentsOf: batch.items)
            if error == EPERM || error == EACCES { unreadable.append(job.path) }
            progress.files += batch.files
            progress.bytes += bytes
            progress.currentPath = job.path
            active -= 1
            if active == 0 || !batch.children.isEmpty { condition.broadcast() }
        }
    }

    // MARK: - Results

    private func finish() -> Output {
        for claim in claims where claim.bytes >= options.smallestItem {
            items.append(makeItem(
                claim.template, path: claim.path, name: claim.name, identity: claim.identity,
                flags: claim.flags, modified: claim.modified, cloud: claim.cloud,
                bytes: claim.bytes, files: claim.files, isDirectory: true))
        }
        return Output(
            items: items, folders: buildFolderIndex(), bytes: progress.bytes,
            files: progress.files, unreadable: unreadable.sorted())
    }

    private func makeItem(
        _ template: ClaimTemplate, path: String, name: String, identity: FileIdentity,
        flags: UInt32, modified: Int, cloud: Bool, bytes: Int64, files: Int, isDirectory: Bool
    ) -> CleanItem {
        var safety = template.safety
        var note = template.note
        let locked = UInt32(SF_RESTRICTED) | UInt32(SF_NOUNLINK) | UInt32(SF_IMMUTABLE)
        if flags & locked != 0 {
            safety = .protected
            note = "Part of macOS, so it can’t be deleted."
        }
        var needsAdmin = false
        if safety != .protected {
            let parent = (path as NSString).deletingLastPathComponent
            needsAdmin = isDirectory && access(path, W_OK) != 0 && !ownedByUser(path)
            if !template.contentsOnly { needsAdmin = needsAdmin || access(parent, W_OK) != 0 }
        }
        return CleanItem(
            path: path, name: template.name ?? name, category: template.category,
            group: template.group, safety: safety, note: note, bytes: bytes, fileCount: files,
            modified: Date(timeIntervalSince1970: TimeInterval(modified)), isDirectory: isDirectory,
            identity: identity, contentsOnly: template.contentsOnly,
            ownerBundleID: template.ownerBundleID, needsAdmin: needsAdmin, inCloud: cloud,
            mediaKind: template.mediaKind,
            app: template.appKind.map { AppInfo(bundleID: nil, version: nil, kind: $0, lastUsed: nil) })
    }

    private func ownedByUser(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_uid == getuid()
    }

    /// Children are always numbered after their parent, so one backwards pass adds every
    /// folder's size to the folder above it.
    private func buildFolderIndex() -> FolderIndex {
        for index in nodes.indices.reversed() where nodes[index].parent >= 0 {
            nodes[Int(nodes[index].parent)].bytes += nodes[index].bytes
        }
        var paths = [Int32: String]()
        var sizes = [String: Int64]()
        var children = [String: [String]]()
        for (index, node) in nodes.enumerated() where node.bytes >= options.smallestFolder {
            let path: String
            if node.parent < 0 {
                path = node.name
            } else if let parent = paths[node.parent] {
                path = parent + "/" + node.name
                children[parent, default: []].append(path)
            } else {
                continue
            }
            paths[Int32(index)] = path
            sizes[path] = node.bytes
        }
        return FolderIndex(bytesByPath: sizes, childrenByPath: children)
    }
}
