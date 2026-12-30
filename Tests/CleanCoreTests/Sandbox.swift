import Foundation
@testable import CleanCore

/// A throwaway home folder. Nothing in the tests touches the real one.
final class Sandbox {
    let home: String

    init() throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        let real = base.hasPrefix("/var/") ? "/private" + base : base
        home = real + "/clean-tests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(atPath: home) }

    @discardableResult
    func file(_ relative: String, kilobytes: Int = 100) throws -> String {
        let path = home + "/" + relative
        try folder((relative as NSString).deletingLastPathComponent)
        try Data(repeating: 7, count: kilobytes * 1024).write(to: URL(fileURLWithPath: path))
        return path
    }

    @discardableResult
    func folder(_ relative: String) throws -> String {
        let path = relative.isEmpty ? home : home + "/" + relative
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }

    func link(_ relative: String, to target: String) throws {
        try FileManager.default.createSymbolicLink(atPath: home + "/" + relative, withDestinationPath: target)
    }

    func exists(_ relative: String) -> Bool { access(home + "/" + relative, F_OK) == 0 }

    func identity(_ path: String) -> FileIdentity {
        var info = stat()
        lstat(path, &info)
        return FileIdentity(device: info.st_dev, inode: info.st_ino)
    }

    func item(
        _ relative: String, _ category: CleanCategory = .caches, _ safety: Safety = .safe,
        contentsOnly: Bool = false
    ) -> CleanItem {
        let path = home + "/" + relative
        return CleanItem(
            path: path, category: category, group: "Test", safety: safety,
            bytes: SizeMeter.measure(path).bytes, isDirectory: true, identity: identity(path),
            contentsOnly: contentsOnly)
    }

    func rules(apps: [String: String] = [:], fullAccess: Bool = true) -> RuleBook {
        RuleBook(home: home, roots: [home], apps: InstalledApps(namesByID: apps), fullAccess: fullAccess)
    }

    func scan(apps: [String: String] = [:], fullAccess: Bool = true) async throws -> ScanResult {
        try await DiskScanner(rules: rules(apps: apps, fullAccess: fullAccess)).scan()
    }

    func trash(history: HistoryStore? = nil) -> TrashStore {
        TrashStore(home: home, policy: SafetyPolicy(home: home), history: history)
    }

    /// A history that has seen the app itself move this item to the Trash.
    func history(ofMoving item: CleanItem, from origin: String) async -> HistoryStore {
        let history = HistoryStore(folder: URL(fileURLWithPath: home + "/support"))
        var report = CleanupReport()
        report.removed = [.init(
            item: CleanItem(
                path: origin, category: .largeFiles, group: "Test", safety: .review, bytes: 1, identity: item.identity),
            bytes: 1, trashPath: item.path)]
        await history.append(report)
        return history
    }

    func relative(_ item: CleanItem) -> String { String(item.path.dropFirst(home.count + 1)) }
}
