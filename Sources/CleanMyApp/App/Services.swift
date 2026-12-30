import AppKit
import CleanCore

/// Everything the app model needs from outside, built once at launch.
struct Services: Sendable {
    let home: String
    let roots: [String]
    let policy: SafetyPolicy
    let cleanup: CleanupService
    let keep: KeepList
    let history: HistoryStore
    let related: RelatedFiles
    let trash: TrashStore
    let organizer: Organizer
    var diskSpace: @Sendable () -> DiskSpace? = { DiskSpace.current() }

    static func live() -> Services {
        var home = NSHomeDirectory()
        var roots = RuleBook.systemRoots()
        var trash = CleanupService.systemTrash
        var diskSpace: @Sendable () -> DiskSpace? = { DiskSpace.current() }
        #if DEBUG
        // Lets a debug build run against a made-up home folder, with its own Trash.
        if let practice = ProcessInfo.processInfo.environment["CLEAN_PRACTICE_HOME"] {
            home = practice
            roots = [practice]
            trash = { url in
                var target = URL(fileURLWithPath: practice + "/.Trash/" + url.lastPathComponent)
                if access(target.path, F_OK) == 0 { target.appendPathExtension(UUID().uuidString) }
                try FileManager.default.moveItem(at: url, to: target)
                return target
            }
            diskSpace = { DiskSpace(total: 245_000_000_000, free: 71_000_000_000) }
        }
        #endif
        let bundle = Bundle.main
        let policy = SafetyPolicy(home: home, ownBundlePath: bundle.bundlePath, ownBundleID: bundle.bundleIdentifier)
        let support = URL(fileURLWithPath: home + "/Library/Application Support/CleanMyApp")
        let history = HistoryStore(folder: support)
        let keep = KeepList(folder: support, home: home)
        return Services(
            home: home, roots: roots, policy: policy,
            cleanup: CleanupService(policy: policy, keep: keep, history: history, admin: FinderTrasher(), trash: trash),
            keep: keep,
            history: history, related: RelatedFiles(home: home, policy: policy) { id in
                NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).map(\.path)
            },
            trash: TrashStore(home: home, policy: policy, history: history),
            organizer: Organizer(home: home, policy: policy, keep: keep, support: support, ownNames: [NSFullUserName()]),
            diskSpace: diskSpace)
    }

    func scanner(fullAccess: Bool) -> DiskScanner {
        let apps = AppCatalog.installed(home: home) { id in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil
        }
        return DiskScanner(rules: RuleBook(home: home, roots: roots, apps: apps, fullAccess: fullAccess))
    }
}

/// Asks Finder to move something to the Trash, so macOS itself asks for the administrator's
/// password. This app never sees the password and never runs as root.
struct FinderTrasher: AdminTrasher {
    struct Declined: LocalizedError {
        var errorDescription: String? { "Finder didn’t move it. An administrator’s permission is needed." }
    }

    func moveToTrash(_ url: URL) async throws {
        try await Task.detached {
            // The path is passed as data, not as script text, so a file name can't inject a command.
            let event = NSAppleEventDescriptor(
                eventClass: AEEventClass(kAECoreSuite), eventID: AEEventID(kAEDelete),
                targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder"),
                returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            event.setParam(NSAppleEventDescriptor(fileURL: url), forKeyword: AEKeyword(keyDirectObject))
            do {
                let reply = try event.sendEvent(options: [.waitForReply, .canInteract], timeout: 180)
                let code = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value ?? 0
                if code != 0 { throw Declined() }
            } catch {
                throw Declined()
            }
            if access(url.path, F_OK) == 0 { throw Declined() }
        }.value
    }
}
