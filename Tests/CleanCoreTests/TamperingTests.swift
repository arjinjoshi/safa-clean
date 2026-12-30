import Foundation
import Testing
@testable import CleanCore

/// Another program running as the same person tries to turn this app's access against them.
@Suite struct TamperingTests {
    let box: Sandbox
    init() throws { box = try Sandbox() }

    /// Swift reads "/" and a combining mark after it as one character, which hides the slash.
    @Test func aCombiningMarkCannotHideAFolder() throws {
        let policy = SafetyPolicy(home: box.home)
        for folder in ["Library", "Library/Mail", "Library/Keychains", ".ssh", "code/.git", "Trip.fcpbundle"] {
            for mark in ["\u{301}", "\u{338}", "\u{20DD}", "\u{200D}", "\u{FE0F}"] {
                #expect(policy.refusal(for: box.home + "/" + folder + "/" + mark + "x") != nil, "\(folder)")
            }
        }
        #expect(PathTools.isInside("/a/b/\u{301}c", "/a/b"))
        #expect(PathTools.hasAncestor("/a/b/\u{301}c", in: ["/a/b"]))
        #expect(!PathTools.isInside("/a/b\u{301}/c", "/a/b"))

        try box.file("Work/\u{301}odd.txt")
        let keep = KeepList(folder: URL(fileURLWithPath: box.home + "/support"), home: box.home)
        try keep.add([URL(fileURLWithPath: box.home + "/Work")])
        #expect(keep.refusal(for: box.home + "/Work/\u{301}odd.txt") != nil)
    }

    /// The same name can be stored in two ways. "é" is one letter, or "e" and an accent.
    @Test func bothSpellingsOfAnAccentAreTheSameName() throws {
        try box.file("Caf\u{E9}/menu.txt")
        let keep = KeepList(folder: URL(fileURLWithPath: box.home + "/support"), home: box.home)
        try keep.add([URL(fileURLWithPath: box.home + "/Caf\u{E9}")])
        #expect(keep.refusal(for: box.home + "/Caf\u{E9}/menu.txt") != nil)
        #expect(keep.refusal(for: box.home + "/Cafe\u{301}/menu.txt") != nil)
    }

    /// Nothing is lost: what was moved instead is still in the Trash, and the person is told.
    @Test func aFolderSwappedDuringTheMoveIsNoticed() async throws {
        try box.file("Movies/chat.db", kilobytes: 10)
        try box.file("Library/Messages/chat.db", kilobytes: 20)
        try box.folder(".Trash")
        let home = box.home
        let history = HistoryStore(folder: URL(fileURLWithPath: home + "/support"))
        for reportsDestination in [true, false] {
            let service = CleanupService(policy: SafetyPolicy(home: home), history: history) { url in
                // The swap happens after the last check, right before the system call.
                let files = FileManager.default
                try files.moveItem(atPath: home + "/Movies", toPath: home + "/Hidden")
                try files.createSymbolicLink(atPath: home + "/Movies", withDestinationPath: home + "/Library/Messages")
                let target = URL(fileURLWithPath: home + "/.Trash/chat.db")
                try files.moveItem(at: url, to: target)
                return reportsDestination ? target : nil
            }
            let report = await service.clean([box.item("Movies/chat.db", .media, .review)])
            #expect(report.removed.isEmpty)
            #expect(report.failures.first?.reason == RemovalError.swapped.localizedDescription)
            #expect(await history.entries().isEmpty)
            #expect(box.exists("Hidden/chat.db"))
            #expect(SizeMeter.measure(home + "/.Trash/chat.db").bytes == 20 * 1024)
            // Back to how it was, for the second round.
            try FileManager.default.removeItem(atPath: home + "/Movies")
            try FileManager.default.moveItem(atPath: home + "/Hidden", toPath: home + "/Movies")
            try FileManager.default.moveItem(atPath: home + "/.Trash/chat.db", toPath: home + "/Library/Messages/chat.db")
        }
    }

    @Test func puttingBackNeverCreatesFoldersThroughALink() async throws {
        try box.file(".Trash/x.bin")
        try box.folder("Library/Mail")
        try box.link("Documents", to: box.home + "/Library/Mail")
        var item = try #require(await box.trash().items().first)
        let origin = box.home + "/Documents/new/deeper/x.bin"
        item.originalPath = origin
        let report = await box.trash(history: await box.history(ofMoving: item, from: origin)).putBack([item])
        #expect(report.restored.isEmpty)
        #expect(report.failures.first?.reason != "Its original folder isn’t known. Drag it out of the Trash in Finder.")
        #expect(!box.exists("Library/Mail/new"))
        #expect(box.exists(".Trash/x.bin"))
    }

    /// Any program can write the history file, so it never decides where something goes.
    @Test(arguments: ["Library/Containers/com.foo.app", "Library/LaunchAgents/com.foo.app.plist", "Public/stolen", "Documents/x"])
    func aForgedHistoryCannotChooseWhereFilesGo(_ place: String) async throws {
        try box.file(".Trash/Budget.xlsx")
        let store = box.trash(history: try forge(place, trashPath: ".Trash/Budget.xlsx"))
        var item = try #require(await store.items().first)
        #expect(item.originalPath == nil)
        item.originalPath = box.home + "/" + place
        #expect(await store.putBack([item]).restored.isEmpty)
        #expect(!box.exists(place))
        #expect(box.exists(".Trash/Budget.xlsx"))

        // macOS's own record wins.
        let records = try #require(Bundle.module.url(forResource: "Fixtures/trash-records", withExtension: "bin"))
        try FileManager.default.copyItem(atPath: records.path, toPath: box.home + "/.Trash/.DS_Store")
        #expect(await store.items().first?.originalPath == "/Reports/2024/Budget.xlsx")
    }

    /// Without Full Disk Access the Trash can't be listed, and the history fills in.
    @Test func aForgedHistoryCannotPutOtherFilesInTheTrashList() async throws {
        try box.file("Documents/taxes.pdf")
        try box.file(".Trash/real.txt")
        #expect(chmod(box.home + "/.Trash", 0o300) == 0)
        defer { chmod(box.home + "/.Trash", 0o700) }
        #expect(await box.trash(history: try forge("Documents/x", trashPath: "Documents/taxes.pdf")).items().isEmpty)
        #expect(await box.trash(history: try forge("Documents/x", trashPath: ".Trash/../Documents/taxes.pdf")).items().isEmpty)
        #expect(await box.trash(history: try forge("Documents/x", trashPath: ".Trash/..")).items().isEmpty)
        #expect(await box.trash(history: try forge("Documents/x", trashPath: ".Trash/real.txt")).items().count == 1)
    }

    private func forge(_ origin: String, trashPath: String) throws -> HistoryStore {
        let entry = HistoryEntry(
            id: UUID(), date: .now, path: box.home + "/" + origin, name: "planted", bytes: 1, mode: .trash,
            trashPath: box.home + "/" + trashPath, identity: box.identity(box.home + "/" + trashPath))
        try box.folder("support")
        let folder = URL(fileURLWithPath: box.home + "/support")
        try JSONEncoder().encode([entry]).write(to: folder.appendingPathComponent("history.json"))
        return HistoryStore(folder: folder)
    }

    /// Finder doesn't say where it put something. Only finding it in the Trash counts.
    @Test(arguments: [nil, "Hidden/.Trash/clip.mov", ".Trash/other/clip.mov", "Movies/.Trashes/501/clip.mov"])
    func aMoveThatCannotBeConfirmedIsNotCalledDone(_ whereItWent: String?) async throws {
        try box.file("Movies/clip.mov")
        let service = try service(movingTo: whereItWent)
        let report = await service.clean([box.item("Movies/clip.mov", .media, .review)])
        #expect(report.removed.isEmpty)
        #expect(report.failures.first?.reason == RemovalError.swapped.localizedDescription)
    }

    @Test func aMoveIntoTheTrashIsConfirmed() async throws {
        try box.file("Movies/clip.mov")
        let report = await (try service(movingTo: ".Trash/clip 2.mov")).clean([box.item("Movies/clip.mov", .media, .review)])
        #expect(report.failures.isEmpty)
        #expect(report.removed.count == 1)
    }

    private func service(movingTo relative: String?) throws -> CleanupService {
        let target = relative.map { box.home + "/" + $0 }
        if let relative { try box.folder((relative as NSString).deletingLastPathComponent) }
        return CleanupService(policy: SafetyPolicy(home: box.home)) { url in
            if let target { try FileManager.default.moveItem(atPath: url.path, toPath: target) } else {
                try FileManager.default.removeItem(at: url)
            }
            return nil
        }
    }

    /// What this app just moved itself can still go back there.
    @Test func anUninstallCanBeUndoneRightAway() async throws {
        try box.file("Library/Containers/com.foo.app/Data/x")
        try box.folder(".Trash")
        let history = HistoryStore(folder: URL(fileURLWithPath: box.home + "/support"))
        let home = box.home
        let service = CleanupService(policy: SafetyPolicy(home: home), history: history) { url in
            let target = URL(fileURLWithPath: home + "/.Trash/" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
        _ = await service.clean([box.item("Library/Containers/com.foo.app", .leftovers, .review)])
        #expect(!box.exists("Library/Containers/com.foo.app"))
        let store = box.trash(history: history)
        #expect(await store.putBack(await store.items()).failures.isEmpty)
        #expect(box.exists("Library/Containers/com.foo.app/Data/x"))
    }
}
