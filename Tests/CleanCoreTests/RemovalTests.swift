import Foundation
import Testing
@testable import CleanCore

@Suite struct SecureRemoverTests {
    let box: Sandbox
    init() throws { box = try Sandbox() }

    @Test func removesFoldersAndReportsSpace() throws {
        try box.file("cache/a/b/c.bin", kilobytes: 300)
        try box.file("cache/d.bin", kilobytes: 200)
        let outcome = try SecureRemover.remove(box.home + "/cache", identity: box.identity(box.home + "/cache"))
        #expect(!box.exists("cache"))
        #expect(outcome.freed >= 500 * 1024)
        #expect(outcome.problem == nil)
    }

    @Test func keepsTheFolderWhenOnlyContentsAreRemoved() throws {
        try box.file("cache/a.bin")
        _ = try SecureRemover.remove(box.home + "/cache", identity: nil, contentsOnly: true)
        #expect(box.exists("cache"))
        #expect(!box.exists("cache/a.bin"))
    }

    @Test func neverFollowsLinksInside() throws {
        try box.file("precious/photo.jpg")
        try box.folder("cache")
        try box.link("cache/link", to: box.home + "/precious")
        _ = try SecureRemover.remove(box.home + "/cache", identity: nil)
        #expect(box.exists("precious/photo.jpg"))
    }

    @Test func refusesALinkedParent() throws {
        try box.file("precious/cache/data.bin")
        try box.link("Caches", to: box.home + "/precious")
        #expect(throws: RemovalError.throughLink) {
            _ = try SecureRemover.remove(box.home + "/Caches/cache", identity: nil)
        }
        #expect(box.exists("precious/cache/data.bin"))
    }

    @Test func refusesAPathSwappedAfterTheScan() throws {
        try box.file("cache/old.bin")
        let scanned = box.identity(box.home + "/cache")
        try FileManager.default.moveItem(atPath: box.home + "/cache", toPath: box.home + "/moved")
        try box.file("cache/new-and-important.bin")
        #expect(throws: RemovalError.changed) {
            _ = try SecureRemover.remove(box.home + "/cache", identity: scanned)
        }
        #expect(box.exists("cache/new-and-important.bin"))
    }

    @Test func removesReadOnlyPackageCaches() throws {
        try box.file("mod/pkg/file.go")
        chmod(box.home + "/mod/pkg/file.go", 0o444)
        chmod(box.home + "/mod/pkg", 0o555)
        let outcome = try SecureRemover.remove(box.home + "/mod", identity: nil)
        #expect(outcome.problem == nil)
        #expect(!box.exists("mod"))
    }

    @Test func reportsMissingFiles() {
        #expect(throws: RemovalError.missing) { _ = try SecureRemover.remove(box.home + "/nope", identity: nil) }
    }
}

@Suite struct CleanupServiceTests {
    let box: Sandbox
    init() throws { box = try Sandbox() }

    /// Moves into the sandbox instead of the real Trash.
    func service(history: HistoryStore? = nil, admin: (any AdminTrasher)? = nil, denies: Bool = false) throws -> CleanupService {
        let bin = try box.folder("fake-trash")
        return CleanupService(policy: SafetyPolicy(home: box.home), history: history, admin: admin) { url in
            if denies { throw CocoaError(.fileWriteNoPermission) }
            let target = URL(fileURLWithPath: bin + "/" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
    }

    @Test func safeItemsAreDeletedAndOthersGoToTheTrash() async throws {
        try box.file("Library/Caches/com.foo.bar/x.bin", kilobytes: 400)
        try box.file("Movies/clip.mov", kilobytes: 400)
        let report = try await service().clean([
            box.item("Library/Caches/com.foo.bar"), box.item("Movies/clip.mov", .media, .review),
        ])
        #expect(report.failures.isEmpty)
        #expect(!box.exists("Library/Caches/com.foo.bar"))
        #expect(box.exists("fake-trash/clip.mov"))
        #expect(report.freedNow >= 400 * 1024)
        #expect(report.movedToTrash >= 400 * 1024)
    }

    @Test func refusesProtectedItemsAndPaths() async throws {
        try box.file("Library/Mail/inbox.mbox")
        try box.file("Library/Caches/com.foo.bar/x.bin")
        let report = try await service().clean([
            box.item("Library/Mail"), box.item("Library/Caches/com.foo.bar", .caches, .protected),
        ])
        #expect(report.removed.isEmpty)
        #expect(report.failures.count == 2)
        #expect(box.exists("Library/Mail/inbox.mbox"))
        #expect(box.exists("Library/Caches/com.foo.bar/x.bin"))
    }

    @Test func oneFailureDoesNotStopTheRest() async throws {
        try box.file("Library/Caches/one/x.bin")
        try box.file("Library/Caches/two/x.bin")
        let gone = box.item("Library/Caches/one")
        let kept = box.item("Library/Caches/two")
        try FileManager.default.removeItem(atPath: gone.path)
        let report = try await service().clean([gone, kept])
        #expect(report.failures.map(\.item.path) == [gone.path])
        #expect(report.removed.map(\.item.path) == [kept.path])
    }

    @Test func reportsWhatWasReallyFreedWhenAFileIsLocked() async throws {
        try box.file("Library/Caches/mixed/free.bin", kilobytes: 400)
        let locked = try box.file("Library/Caches/mixed/locked.bin", kilobytes: 600)
        let onlyLocked = try box.file("Library/Caches/stuck/locked.bin", kilobytes: 600)
        for path in [locked, onlyLocked] { chflags(path, UInt32(UF_IMMUTABLE)) }
        defer { for path in [locked, onlyLocked] { chflags(path, 0) } }
        let report = try await service().clean([box.item("Library/Caches/mixed"), box.item("Library/Caches/stuck")])
        #expect(report.removed.map(\.bytes) == [Int64(400 * 1024)])
        #expect(report.failures.map(\.item.name) == ["stuck"])
        #expect(box.exists("Library/Caches/mixed/locked.bin"))
    }

    final class RecordingAdmin: AdminTrasher, @unchecked Sendable {
        var asked: [String] = []
        let bin: String
        init(bin: String) { self.bin = bin }
        func moveToTrash(_ url: URL) async throws {
            asked.append(url.path)
            try FileManager.default.moveItem(atPath: url.path, toPath: bin + "/" + url.lastPathComponent)
        }
    }

    @Test func asksForAnAdministratorOnlyWhenPermissionIsMissing() async throws {
        try box.file("Movies/clip.mov")
        let admin = RecordingAdmin(bin: try box.folder(".Trash"))
        let item = box.item("Movies/clip.mov", .media, .review)
        let report = try await service(admin: admin, denies: true).clean([item])
        #expect(admin.asked == [item.path])
        #expect(report.failures.isEmpty)
    }

    @Test func historyIsRecordedAndPrivate() async throws {
        try box.file("Library/Caches/com.foo.bar/x.bin")
        let history = HistoryStore(folder: URL(fileURLWithPath: box.home + "/support"))
        _ = try await service(history: history).clean([box.item("Library/Caches/com.foo.bar")])
        let entries = await history.entries()
        #expect(entries.count == 1)
        #expect(entries.first?.mode == .permanent)
        var info = stat()
        #expect(stat(box.home + "/support/history.json", &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)
    }
}
