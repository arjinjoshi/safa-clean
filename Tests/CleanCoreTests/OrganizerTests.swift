import Foundation
import Testing
@testable import CleanCore

/// Organize on a real, throwaway folder.
struct OrganizerTests {
    let box: Sandbox
    let keep: KeepList

    init() throws {
        box = try Sandbox()
        keep = KeepList(folder: URL(fileURLWithPath: box.home + "/support"), home: box.home)
    }

    private var organizer: Organizer {
        Organizer(home: box.home, policy: SafetyPolicy(home: box.home), keep: keep, support: URL(fileURLWithPath: box.home + "/support"))
    }

    private var downloads: String { box.home + "/Downloads" }

    private func trek() throws {
        try box.file("Downloads/Trek day 1.mov", kilobytes: 40)
        try box.file("Downloads/Trek day 2.mov", kilobytes: 50)
        try box.file("Downloads/Trek budget.pdf", kilobytes: 8)
    }

    private func contents(_ relative: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: box.home + "/" + relative)) ?? []).sorted()
    }

    // MARK: - Moving

    @Test func movesEachGroupIntoItsFolder() async throws {
        try trek()
        try box.file("Downloads/Song.mp3")
        let plan = try await organizer.plan(for: downloads, by: .related)
        #expect(contents("Downloads").count == 4, "Looking must not move anything")

        let report = try await organizer.move(plan.groups, in: downloads)
        #expect(report.moved.count == 3 && report.failures.isEmpty)
        #expect(contents("Downloads") == ["Song.mp3", "Trek"])
        #expect(contents("Downloads/Trek") == ["Trek budget.pdf", "Trek day 1.mov", "Trek day 2.mov"])
        #expect(try Data(contentsOf: URL(fileURLWithPath: downloads + "/Trek/Trek day 2.mov")).count == 50 * 1024)
    }

    @Test func neverReplacesAFile() async throws {
        try trek()
        let plan = try await organizer.plan(for: downloads, by: .related)
        try box.file("Downloads/Trek/Trek day 1.mov", kilobytes: 3)
        let report = try await organizer.move(plan.groups, in: downloads)
        #expect(report.moved.count == 2)
        #expect(report.failures.map(\.name) == ["Trek day 1.mov"])
        #expect(try Data(contentsOf: URL(fileURLWithPath: downloads + "/Trek/Trek day 1.mov")).count == 3 * 1024)
        #expect(try Data(contentsOf: URL(fileURLWithPath: downloads + "/Trek day 1.mov")).count == 40 * 1024)
    }

    @Test func aFileWhoseNameIsTakenIsNotOffered() async throws {
        try trek()
        try box.file("Downloads/Trek/TREK BUDGET.pdf")
        try box.file("Downloads/PDFs/Lease.pdf")
        try box.file("Downloads/Lease.pdf")
        let plan = try await organizer.plan(for: downloads, by: .related)
        #expect(plan.groups.map(\.folderName) == ["Trek"])
        #expect(plan.groups.flatMap(\.files).map(\.name) == ["Trek day 1.mov", "Trek day 2.mov"])
        #expect(plan.staying.map(\.name) == ["Lease.pdf", "Trek budget.pdf"])
    }

    @Test func usesAnExistingFolderWhateverItsLetterCase() async throws {
        try trek()
        try box.folder("Downloads/trek")
        var groups = try await organizer.plan(for: downloads, by: .related).groups
        groups[0].folderName = "TREK"
        let report = try await organizer.move(groups, in: downloads)
        #expect(report.moved.count == 3)
        #expect(contents("Downloads") == ["trek"])
    }

    @Test(arguments: ["", " ", ".", "..", ".hidden", "a/b", "../Library", "Fake.app", "x.photoslibrary", "a\u{0}b"])
    func refusesAFolderNameThatIsNotAPlainName(_ name: String) async throws {
        try trek()
        var groups = try await organizer.plan(for: downloads, by: .related).groups
        groups[0].folderName = name
        let report = try await organizer.move(groups, in: downloads)
        #expect(report.moved.isEmpty && report.failures.count == 3)
        #expect(contents("Downloads").count == 3)
    }

    @Test func aFileSwappedAfterThePreviewStays() async throws {
        try trek()
        let plan = try await organizer.plan(for: downloads, by: .related)
        // Kept under another name, so its number on the disk isn't used again.
        try FileManager.default.moveItem(atPath: downloads + "/Trek budget.pdf", toPath: box.home + "/old.pdf")
        try box.file("Downloads/Trek budget.pdf", kilobytes: 1)
        let report = try await organizer.move(plan.groups, in: downloads)
        #expect(report.failures.map(\.name) == ["Trek budget.pdf"])
        #expect(box.exists("Downloads/Trek budget.pdf"))
    }

    @Test func neverMovesThroughALink() async throws {
        try trek()
        let plan = try await organizer.plan(for: downloads, by: .related)
        try box.folder("Library/Mail")
        try box.link("Downloads/Trek", to: box.home + "/Library/Mail")
        let report = try await organizer.move(plan.groups, in: downloads)
        #expect(report.moved.isEmpty)
        #expect(contents("Library/Mail").isEmpty)
        #expect(box.exists("Downloads/Trek budget.pdf"))
    }

    @Test func nothingMovesWhenUndoCannotBeSaved() async throws {
        try trek()
        try box.file("blocked")
        let organizer = Organizer(
            home: box.home, policy: SafetyPolicy(home: box.home), keep: keep, support: URL(fileURLWithPath: box.home + "/blocked"))
        let plan = try await organizer.plan(for: downloads, by: .related)
        await #expect(throws: (any Error).self) { try await organizer.move(plan.groups, in: downloads) }
        #expect(contents("Downloads").count == 3)
    }

    // MARK: - What stays

    @Test func leavesEverythingElseAlone() async throws {
        try trek()
        try box.file("Downloads/Trek notes/inside.pdf")
        try box.file("Downloads/.Trek hidden.pdf")
        try box.file("Downloads/Trek film.mov.crdownload")
        try box.file("Downloads/Trek half.mov")
        try box.file("Downloads/Trek half.mov.part")
        try box.file("Downloads/Trek.unknown")
        try box.file("Downloads/Trek server.key", kilobytes: 2)
        try box.link("Downloads/Trek link.pdf", to: downloads + "/Trek budget.pdf")
        let kept = try box.file("Downloads/Trek passport.pdf")
        try keep.add([URL(fileURLWithPath: kept)])

        let plan = try await organizer.plan(for: downloads, by: .related)
        #expect(plan.groups.flatMap(\.files).map(\.name).sorted() == ["Trek budget.pdf", "Trek day 1.mov", "Trek day 2.mov"])
        #expect(plan.staying.map(\.name).sorted() == [
            "Trek film.mov.crdownload", "Trek half.mov", "Trek half.mov.part", "Trek passport.pdf", "Trek server.key", "Trek.unknown",
        ])
        _ = try await organizer.move(plan.groups, in: downloads)
        #expect(contents("Downloads").count == 10)
    }

    @Test func aFileAddedToNeverDeleteAfterThePreviewStays() async throws {
        try trek()
        let plan = try await organizer.plan(for: downloads, by: .related)
        try keep.add([URL(fileURLWithPath: downloads + "/Trek budget.pdf")])
        let report = try await organizer.move(plan.groups, in: downloads)
        #expect(report.failures.map(\.name) == ["Trek budget.pdf"])
    }

    @Test func aFolderThatIsAProjectIsNotJoined() async throws {
        try trek()
        try box.folder("Downloads/Trek/.git")
        let plan = try await organizer.plan(for: downloads, by: .related)
        let report = try await organizer.move(plan.groups, in: downloads)
        #expect(contents("Downloads/Trek") == [".git"])
        #expect(report.failures.isEmpty)
    }

    // MARK: - Where it works

    @Test(arguments: [
        "", "Library", "Library/Mail", "Library/Application Support/App", "Library/Mobile Documents/iCloud~com~app", "Applications",
        "Applications/Some.app/Contents", ".ssh", ".Trash", "Pictures/Photos.photoslibrary/originals", "Code/site", "Code/site/images",
        "Work/film", "Missing",
    ])
    func refusesFoldersThatAreNotYoursToTidy(_ relative: String) async throws {
        for folder in ["Library/Mail", "Library/Application Support/App", "Library/Mobile Documents/iCloud~com~app", "Applications/Some.app/Contents", ".ssh", ".Trash", "Pictures/Photos.photoslibrary/originals", "Code/site/images", "Code/site/.git", "Work/film"] {
            try box.folder(folder)
        }
        try box.file("Work/film/Cut.prproj")
        let folder = relative.isEmpty ? box.home : box.home + "/" + relative
        await #expect(throws: (any Error).self) { try await organizer.plan(for: folder, by: .kind) }
    }

    @Test(arguments: ["Downloads", "Desktop", "Documents/Work/2026", "Library/Mobile Documents/com~apple~CloudDocs", "Library/Mobile Documents/com~apple~CloudDocs/Bills"])
    func worksInOrdinaryFolders(_ relative: String) async throws {
        try box.file(relative + "/One.pdf")
        try box.file(relative + "/Two.pdf")
        let folder = box.home + "/" + relative
        let plan = try await organizer.plan(for: folder, by: .kind)
        #expect(try await organizer.move(plan.groups, in: folder).moved.count == 2)
        #expect(contents(relative) == ["PDFs"])
    }

    @Test func aStrayProjectFileDoesNotBlockDownloads() async throws {
        try trek()
        try box.file("Downloads/package.json")
        #expect(try await organizer.plan(for: downloads, by: .related).groups.count == 1)
    }

    @Test func refusesALinkToAnotherFolder() async throws {
        try box.file("Library/Mail/One.pdf")
        try box.file("Library/Mail/Two.pdf")
        try box.link("Shortcut", to: box.home + "/Library/Mail")
        await #expect(throws: (any Error).self) { try await organizer.plan(for: box.home + "/Shortcut", by: .kind) }
    }

    // MARK: - Undo

    @Test func undoPutsEverythingBackAndRemovesTheNewFolders() async throws {
        try trek()
        try box.file("Downloads/One.pdf")
        try box.file("Downloads/Two.pdf")
        try box.file("Downloads/PDFs/Older.pdf")
        let before = contents("Downloads")
        let plan = try await organizer.plan(for: downloads, by: .related)
        _ = try await organizer.move(plan.groups, in: downloads)
        try box.file("Downloads/Trek/.DS_Store", kilobytes: 1)

        // A new organizer, as after quitting and opening the app again.
        let later = organizer
        let run = try #require(await later.lastRun(in: downloads))
        let report = await later.undo(run)
        #expect(report.moved.count == 5 && report.failures.isEmpty)
        #expect(contents("Downloads") == before)
        #expect(contents("Downloads/PDFs") == ["Older.pdf"])
        #expect(await later.lastRun(in: downloads) == nil)
    }

    @Test func undoKeepsAFolderThatHasNewThingsInIt() async throws {
        try trek()
        let plan = try await organizer.plan(for: downloads, by: .related)
        _ = try await organizer.move(plan.groups, in: downloads)
        try box.file("Downloads/Trek/Added later.pdf")
        _ = await organizer.undo(try #require(await organizer.lastRun(in: downloads)))
        #expect(contents("Downloads/Trek") == ["Added later.pdf"])
    }

    @Test func undoNeverReplacesAFileAndCanBeTriedAgain() async throws {
        try trek()
        let plan = try await organizer.plan(for: downloads, by: .related)
        _ = try await organizer.move(plan.groups, in: downloads)
        try box.file("Downloads/Trek budget.pdf", kilobytes: 1)
        let report = await organizer.undo(try #require(await organizer.lastRun(in: downloads)))
        #expect(report.moved.count == 2)
        #expect(report.failures.map(\.name) == ["Trek budget.pdf"])
        #expect(try Data(contentsOf: URL(fileURLWithPath: downloads + "/Trek budget.pdf")).count == 1024)

        try FileManager.default.removeItem(atPath: downloads + "/Trek budget.pdf")
        #expect(await organizer.undo(try #require(await organizer.lastRun(in: downloads))).moved.count == 1)
        #expect(contents("Downloads") == ["Trek budget.pdf", "Trek day 1.mov", "Trek day 2.mov"])
    }

    @Test(arguments: [
        ("Library/Mail", "Inbox", "secret.pdf"), ("Downloads", "../Library/Mail/Inbox", "secret.pdf"),
        ("Downloads", "Trek", "../../Library/Mail/Inbox/secret.pdf"),
    ])
    func aForgedUndoFileCannotReachOtherFolders(_ folder: String, _ group: String, _ name: String) async throws {
        try trek()
        try box.file("Library/Mail/Inbox/secret.pdf")
        let plan = try await organizer.plan(for: downloads, by: .related)
        _ = try await organizer.move(plan.groups, in: downloads)
        // Rewrite the saved file the way another program could, down to the file's number on the disk.
        let budget = box.identity(downloads + "/Trek/Trek budget.pdf").inode
        let secret = box.identity(box.home + "/\(folder)/\(group)/\(name)").inode
        let file = URL(fileURLWithPath: box.home + "/support/organized.json")
        let text = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: downloads, with: box.home + "/" + folder)
            .replacingOccurrences(of: "\"Trek\"", with: "\"\(group)\"")
            .replacingOccurrences(of: "Trek budget.pdf", with: name)
            .replacingOccurrences(of: "\(budget)", with: "\(secret)")
        #expect(text.contains("\"\(group)\"") && text.contains("\(secret)"))
        try text.write(to: file, atomically: true, encoding: .utf8)

        _ = await organizer.undo(try #require(await organizer.lastRun(in: box.home + "/" + folder)))
        #expect(contents("Library/Mail/Inbox") == ["secret.pdf"])
    }

    // MARK: - Lists on screen

    @Test func theScanFollowsAFileThatMoved() async throws {
        try box.file("Downloads/Trek.dmg", kilobytes: 3000)
        try box.file("Downloads/Other.dmg", kilobytes: 2000)
        var result = try await box.scan()
        let total = try #require(result.folders.bytes(at: downloads))
        let item = try #require(result.items.first { $0.name == "Trek.dmg" })
        result.move(item.path, to: downloads + "/Installers/Trek.dmg", bytes: item.bytes)
        #expect(result.items.contains { $0.path == downloads + "/Installers/Trek.dmg" && $0.identity == item.identity })
        #expect(!result.items.contains { $0.path == item.path })
        #expect(result.folders.bytes(at: downloads) == total)
        #expect(result.folders.children(of: downloads).map(\.bytes) == [item.bytes])
    }
}
