import Foundation
import Testing
@testable import CleanCore

@Suite struct KeepListTests {
    let box: Sandbox
    let keep: KeepList
    init() throws {
        box = try Sandbox()
        keep = KeepList(folder: URL(fileURLWithPath: box.home + "/support"), home: box.home)
    }

    func url(_ relative: String) -> URL { URL(fileURLWithPath: box.home + "/" + relative) }
    func refuses(_ relative: String, by list: KeepList? = nil) -> Bool {
        (list ?? keep).refusal(for: box.home + "/" + relative) != nil
    }
    func move(_ from: String, _ to: String) throws { try FileManager.default.moveItem(at: url(from), to: url(to)) }
    func reopened() -> KeepList { KeepList(folder: url("support"), home: box.home) }

    /// Moves into the sandbox instead of the real Trash.
    func service() throws -> CleanupService {
        let bin = try box.folder("fake-trash")
        return CleanupService(policy: SafetyPolicy(home: box.home), keep: keep) { url in
            let target = URL(fileURLWithPath: bin + "/" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
    }

    @Test func protectsTheFileWhatIsInsideAndWhatContainsIt() throws {
        try box.file("Work/taxes/2025/a.pdf")
        try keep.add([url("Work/taxes")])
        for path in ["Work", "Work/taxes", "Work/taxes/2025", "Work/taxes/2025/a.pdf", "WORK/Taxes/2025"] {
            #expect(refuses(path), "\(path)")
        }
        for path in ["Work/taxes-old", "Work/other.pdf", "Wor", "Movies"] { #expect(!refuses(path), "\(path)") }
    }

    /// The whole way through the code that deletes, in both modes, for items called safe.
    @Test func nothingKeptIsEverDeleted() async throws {
        try box.file("Movies/wedding.mov")
        try box.file("Movies/other.mov")
        try box.file("Library/Caches/com.foo.app/important.db")
        try box.file("Library/Caches/com.bar.app/x")
        try box.file(".Trash/letter.txt")
        try keep.add([url("Movies/wedding.mov"), url("Library/Caches/com.foo.app/important.db"), url(".Trash/letter.txt")])
        let report = try await service().clean([
            box.item("Movies/wedding.mov", .media, .review), box.item("Movies/other.mov", .media, .review),
            box.item("Movies", .largeFiles, .review), box.item("Library/Caches/com.foo.app"),
            box.item("Library/Caches/com.bar.app"), box.item(".Trash/letter.txt", .trash, .review),
        ])
        #expect(Set(report.removed.map(\.item.name)) == ["other.mov", "com.bar.app"])
        #expect(report.failures.count == 4)
        for path in ["Movies/wedding.mov", "Library/Caches/com.foo.app/important.db", ".Trash/letter.txt"] {
            #expect(box.exists(path), "\(path)")
        }
    }

    @Test func followsAFileThatMovesEvenBetweenLaunches() throws {
        try box.file("Work/a.pdf")
        try box.folder("Archive/old")
        try keep.add([url("Work/a.pdf")])
        try move("Work/a.pdf", "Archive/old/renamed.pdf")
        let list = reopened()
        #expect(refuses("Archive/old/renamed.pdf", by: list))
        #expect(refuses("Archive", by: list))
        #expect(!refuses("Work", by: list))
        #expect(list.files.map(\.name) == ["renamed.pdf"])
    }

    @Test func aFileMovedJustBeforeDeletingIsStillKept() async throws {
        try box.file("Work/a.pdf")
        try keep.add([url("Work/a.pdf")])
        try move("Work/a.pdf", "Work/b.pdf")
        let report = try await service().clean([box.item("Work/b.pdf", .largeFiles, .review)])
        #expect(report.removed.isEmpty)
        #expect(box.exists("Work/b.pdf"))
    }

    @Test func keepsBothWhenANewFileTakesTheOldName() throws {
        try box.file("Work/a.pdf")
        try keep.add([url("Work/a.pdf")])
        try move("Work/a.pdf", "Work/original.pdf")
        try box.file("Work/a.pdf")
        keep.refresh()
        #expect(refuses("Work/a.pdf"))
        #expect(refuses("Work/original.pdf"))
    }

    @Test func survivesAnEditorThatReplacesTheFile() throws {
        try box.file("notes.txt")
        try keep.add([url("notes.txt")])
        try Data("new".utf8).write(to: url("notes.txt"), options: .atomic)
        keep.refresh()
        try box.folder("elsewhere")
        try move("notes.txt", "elsewhere/notes.txt")
        keep.refresh()
        #expect(refuses("elsewhere/notes.txt"))
    }

    @Test func isSavedPrivatelyAndCanBeUndone() throws {
        try box.file("a.txt")
        try keep.add([url("a.txt"), url("a.txt")])
        #expect(keep.files.count == 1)
        var info = stat()
        #expect(stat(box.home + "/support/never-delete.json", &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)
        let list = reopened()
        #expect(refuses("a.txt", by: list))
        try list.remove(list.files[0].id)
        #expect(!refuses("a.txt", by: list))
        #expect(!refuses("a.txt", by: reopened()))
    }

    @Test func aLinkProtectsWhatItPointsTo() throws {
        try box.file("real/a.txt")
        try box.link("shortcut", to: box.home + "/real")
        try keep.add([url("shortcut")])
        #expect(refuses("real/a.txt"))
    }

    @Test func aDamagedListStopsAllDeleting() async throws {
        try box.file("Library/Caches/com.foo.app/x")
        try box.folder("support")
        try Data("not a list".utf8).write(to: url("support/never-delete.json"))
        let list = reopened()
        #expect(list.isUnreadable)
        #expect(throws: (any Error).self) { try list.add([url("Library")]) }
        let service = CleanupService(policy: SafetyPolicy(home: box.home), keep: list) { _ in nil }
        #expect(await service.clean([box.item("Library/Caches/com.foo.app")]).removed.isEmpty)
        #expect(box.exists("Library/Caches/com.foo.app/x"))
        try list.reset()
        #expect(await service.clean([box.item("Library/Caches/com.foo.app")]).removed.count == 1)
    }

    @Test func aFileThatDoesNotExistIsReported() {
        #expect(throws: (any Error).self) { try keep.add([url("nope.txt")]) }
        #expect(keep.files.isEmpty)
    }
}
