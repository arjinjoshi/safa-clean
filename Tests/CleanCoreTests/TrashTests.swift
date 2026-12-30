import Foundation
import Testing
@testable import CleanCore

@Suite struct PutBackRecordsTests {
    /// Written by macOS itself, after moving files to the Trash on an empty test disk.
    private var sample: Data {
        get throws { try Data(contentsOf: #require(Bundle.module.url(forResource: "Fixtures/trash-records", withExtension: "bin"))) }
    }

    @Test func readsWhatMacOSWrote() throws {
        let paths = PutBackRecords.parse(try sample)
        #expect(paths["Budget.xlsx"] == "/Reports/2024/Budget.xlsx")
        #expect(paths["Été 1.jpg"] == "/Photos/Été 1.jpg")
        #expect(paths["same-name"] == "/same-name")
        #expect(paths.count == 3)
    }

    @Test func survivesDamagedFiles() throws {
        let good = try sample
        #expect(PutBackRecords.parse(Data()).isEmpty)
        #expect(PutBackRecords.parse(Data(repeating: 0xFF, count: 5000)).isEmpty)
        for length in stride(from: 0, to: good.count, by: 97) { _ = PutBackRecords.parse(good.prefix(length)) }
        for offset in stride(from: 0, to: good.count, by: 13) {
            var damaged = good
            damaged[offset] = 0xFF
            for path in PutBackRecords.parse(damaged).values { #expect(SafetyPolicy.isCanonical(path)) }
        }
    }
}

@Suite struct TrashStoreTests {
    let box: Sandbox
    let history: HistoryStore

    init() throws {
        box = try Sandbox()
        try box.folder(".Trash")
        history = HistoryStore(folder: URL(fileURLWithPath: box.home + "/support"))
    }

    /// Deletes through the real service, into the sandbox's own Trash.
    private func trash(_ relative: String) async {
        let bin = box.home + "/.Trash/"
        let service = CleanupService(policy: SafetyPolicy(home: box.home), history: history) { url in
            var target = URL(fileURLWithPath: bin + url.lastPathComponent)
            if access(target.path, F_OK) == 0 { target = URL(fileURLWithPath: bin + UUID().uuidString) }
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
        _ = await service.clean([box.item(relative, .largeFiles, .review)])
    }

    @Test func listsEverythingIncludingTinyFiles() async throws {
        try box.file(".Trash/tiny.txt", kilobytes: 1)
        try box.file(".Trash/folder/inside.bin", kilobytes: 300)
        try box.file(".Trash/.DS_Store", kilobytes: 1)
        let items = await box.trash().items()
        #expect(Set(items.map(\.name)) == ["tiny.txt", "folder"])
        #expect(items.allSatisfy { $0.category == .trash && $0.originalPath == nil })
    }

    @Test func putsItemsBackWhereTheyCameFrom() async throws {
        try box.file("Documents/2024/notes.txt")
        try box.file("Movies/Trip/clip.mov")
        await trash("Documents/2024/notes.txt")
        await trash("Movies/Trip")
        try FileManager.default.removeItem(atPath: box.home + "/Documents/2024")

        let store = box.trash(history: history)
        let report = await store.putBack(await store.items())
        #expect(report.failures.isEmpty)
        #expect(box.exists("Documents/2024/notes.txt"))
        #expect(box.exists("Movies/Trip/clip.mov"))
        #expect(await store.items().isEmpty)
        #expect(await history.entries().allSatisfy(\.restored))
    }

    @Test func tellsApartItemsWithTheSameName() async throws {
        try box.file("Documents/a/same.txt", kilobytes: 10)
        try box.file("Documents/b/same.txt", kilobytes: 20)
        await trash("Documents/a/same.txt")
        await trash("Documents/b/same.txt")
        let store = box.trash(history: history)
        #expect(await store.putBack(await store.items()).failures.isEmpty)
        #expect(SizeMeter.measure(box.home + "/Documents/a/same.txt").bytes < SizeMeter.measure(box.home + "/Documents/b/same.txt").bytes)
    }

    @Test func neverReplacesAnExistingFile() async throws {
        try box.file("Documents/notes.txt", kilobytes: 10)
        await trash("Documents/notes.txt")
        try box.file("Documents/notes.txt", kilobytes: 500)
        let store = box.trash(history: history)
        let report = await store.putBack(await store.items())
        #expect(report.restored.isEmpty)
        #expect(report.failures.first?.reason == RemovalError.nameTaken.localizedDescription)
        #expect(SizeMeter.measure(box.home + "/Documents/notes.txt").bytes == Int64(500 * 1024))
        #expect(box.exists(".Trash/notes.txt"))
    }

    @Test(arguments: ["Library/LaunchAgents/com.apple.evil.plist", "Library/Mail/x", ".ssh/authorized_keys", "../escape", ".Trash/x"])
    func refusesUnsafeDestinations(_ destination: String) async throws {
        try box.file(".Trash/x.bin")
        var item = try #require(await box.trash().items().first)
        let origin = box.home + "/" + destination
        item.originalPath = origin
        let report = await box.trash(history: await box.history(ofMoving: item, from: origin)).putBack([item])
        #expect(report.restored.isEmpty)
        #expect(report.failures.first?.reason == "Its original location is protected. Use Put Back in Finder instead.")
        #expect(box.exists(".Trash/x.bin"))
    }

    @Test func refusesADestinationBehindALink() async throws {
        try box.file(".Trash/x.bin")
        try box.folder("Library/Mail")
        try box.link("Documents", to: box.home + "/Library/Mail")
        var item = try #require(await box.trash().items().first)
        let origin = box.home + "/Documents/x.bin"
        item.originalPath = origin
        let report = await box.trash(history: await box.history(ofMoving: item, from: origin)).putBack([item])
        #expect(report.restored.isEmpty)
        #expect(report.failures.first?.reason != "Its original folder isn’t known. Drag it out of the Trash in Finder.")
        #expect(!box.exists("Library/Mail/x.bin"))
    }

    @Test func onlyPutsBackThingsThatAreInTheTrash() async throws {
        try box.file("Documents/x.bin")
        var item = box.item("Documents/x.bin", .trash, .review)
        item.originalPath = box.home + "/Movies/x.bin"
        #expect(await box.trash().putBack([item]).restored.isEmpty)
        #expect(box.exists("Documents/x.bin"))
    }

    @Test func emptyingRemovesEverything() async throws {
        try box.file(".Trash/a.bin")
        try box.file(".Trash/b/c.bin")
        let service = CleanupService(policy: SafetyPolicy(home: box.home)) { _ in nil }
        let report = await service.clean(await box.trash().items())
        #expect(report.failures.isEmpty)
        #expect(await box.trash().items().isEmpty)
    }
}
