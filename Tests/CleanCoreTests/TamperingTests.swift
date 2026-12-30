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
        item.originalPath = box.home + "/Documents/new/deeper/x.bin"
        #expect(await box.trash().putBack([item]).restored.isEmpty)
        #expect(!box.exists("Library/Mail/new"))
        #expect(box.exists(".Trash/x.bin"))
    }

    /// Any program can write the history file, but not the Trash's own records.
    @Test func aForgedHistoryCannotPlaceFilesInSensitiveFolders() async throws {
        try box.file(".Trash/planted/x")
        let identity = box.identity(box.home + "/.Trash/planted")
        for place in ["Library/Containers/com.foo.app", "Library/LaunchAgents/com.foo.app.plist", "Library/Application Scripts/com.foo.app"] {
            let forged = [HistoryEntry(
                id: UUID(), date: .now, path: box.home + "/" + place, name: "planted", bytes: 1, mode: .trash,
                trashPath: box.home + "/.Trash/planted", identity: identity)]
            try box.folder("support")
            try JSONEncoder().encode(forged).write(to: URL(fileURLWithPath: box.home + "/support/history.json"))
            let store = box.trash(history: HistoryStore(folder: URL(fileURLWithPath: box.home + "/support")))
            let items = await store.items()
            #expect(items.first?.originalPath == box.home + "/" + place)
            #expect(await store.putBack(items).restored.isEmpty, "\(place)")
            #expect(!box.exists(place))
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
