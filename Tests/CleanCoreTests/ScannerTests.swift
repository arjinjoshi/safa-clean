import Foundation
import Testing
@testable import CleanCore

@Suite struct ScannerTests {
    let box: Sandbox
    init() throws { box = try Sandbox() }

    private func paths(_ result: ScanResult, _ category: CleanCategory) -> [String] {
        result.items(in: category).map(box.relative)
    }

    @Test func sortsLargestFirstAndMatchesDiskUsage() async throws {
        try box.file("Movies/small.mov", kilobytes: 1500)
        try box.file("Movies/deep/er/big.mp4", kilobytes: 5000)
        try box.file("Pictures/mid.jpg", kilobytes: 3000)
        try box.file("Pictures/icon.png", kilobytes: 20)
        let result = try await box.scan()
        #expect(paths(result, .media) == ["Movies/deep/er/big.mp4", "Pictures/mid.jpg", "Movies/small.mov"])
        #expect(result.fileCount == 4)
        #expect(result.scannedBytes == SizeMeter.measure(box.home).bytes)
    }

    @Test func groupsCachesByAppAndNamesThem() async throws {
        try box.file("Library/Caches/com.foo.player/a/b.bin", kilobytes: 300)
        try box.file("Library/Caches/CloudKit/x.bin", kilobytes: 300)
        try box.file("Library/Caches/com.apple.thing/x.bin", kilobytes: 300)
        let result = try await box.scan(apps: ["com.foo.player": "Foo Player"])
        let player = try #require(result.items.first { $0.path.hasSuffix("com.foo.player") })
        #expect(player.name == "Foo Player")
        #expect(player.safety == .safe)
        #expect(result.items.first { $0.path.hasSuffix("CloudKit") }?.safety == .protected)
        #expect(result.items.first { $0.path.hasSuffix("com.apple.thing") }?.safety == .review)
    }

    @Test func carvesCachesOutOfAppData() async throws {
        let chrome = "Library/Application Support/Google/Chrome/Default/"
        try box.file(chrome + "Code Cache/js/x", kilobytes: 400)
        try box.file(chrome + "Bookmarks", kilobytes: 200)
        try box.file("Library/Containers/com.foo.bar/Data/Library/Caches/x", kilobytes: 400)
        try box.file("Library/Containers/com.foo.bar/Data/Documents/novel.txt", kilobytes: 200)
        let result = try await box.scan(apps: ["com.foo.bar": "Bar", "com.google.Chrome": "Google Chrome"])
        #expect(Set(paths(result, .caches)) == [
            chrome + "Code Cache", "Library/Containers/com.foo.bar/Data/Library/Caches",
        ])
        let data = result.items(in: .appData)
        #expect(data.allSatisfy { $0.safety == .protected })
        #expect(data.first { $0.path.hasSuffix("/Google") }?.bytes == Int64(200 * 1024))
        #expect(result.items.first { $0.path.contains("com.foo.bar/Data") }?.contentsOnly == true)
    }

    @Test func onlyCallsClearlyAbandonedDataLeftovers() async throws {
        for name in ["com.gone.app", "com.foo.other", "com.apple.Notes", "Some Folder"] {
            try box.file("Library/Application Support/\(name)/x.bin", kilobytes: 200)
        }
        let result = try await box.scan(apps: ["com.foo.player": "Foo"])
        #expect(paths(result, .leftovers) == ["Library/Application Support/com.gone.app"])
        #expect(result.items(in: .leftovers).first?.safety == .review)
    }

    @Test func findsProjectFilesOnlyNextToTheirProject() async throws {
        try box.file("code/web/node_modules/a/index.js", kilobytes: 300)
        try box.file("code/web/package.json", kilobytes: 1)
        try box.file("code/other/node_modules/a/index.js", kilobytes: 300)
        try box.file("code/other/target/keep.bin", kilobytes: 300)
        try box.file(".vscode/extensions/x/node_modules/a.js", kilobytes: 300)
        try box.file(".vscode/extensions/x/package.json", kilobytes: 1)
        let result = try await box.scan()
        #expect(paths(result, .developer) == ["code/web/node_modules"])
        #expect(result.items(in: .developer).first?.name == "web/node_modules")
    }

    @Test func leavesGitAndHiddenFoldersAlone() async throws {
        try box.file("code/app/.git/objects/pack/big.zip", kilobytes: 3000)
        try box.file(".secret-tool/data.zip", kilobytes: 3000)
        let result = try await box.scan()
        #expect(result.items.filter { $0.safety != .protected }.isEmpty)
    }

    @Test func treatsLibrariesAsOneItem() async throws {
        try box.file("Pictures/Photos Library.photoslibrary/originals/a.jpg", kilobytes: 2000)
        try box.file("Movies/Trip.imovielibrary/Media/a.mov", kilobytes: 2000)
        let media = try await box.scan().items(in: .media)
        #expect(media.count == 2)
        #expect(media.first { $0.name.hasPrefix("Photos") }?.safety == .protected)
        #expect(media.first { $0.name.hasPrefix("Trip") }?.safety == .review)
    }

    @Test func sortsAppsByKind() async throws {
        func app(_ name: String, _ info: [String: Any]) throws {
            try box.file("Applications/\(name).app/Contents/MacOS/bin", kilobytes: 300)
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try data.write(to: URL(fileURLWithPath: box.home + "/Applications/\(name).app/Contents/Info.plist"))
        }
        try app("Editor", ["CFBundleIdentifier": "com.foo.editor", "CFBundleShortVersionString": "2.1"])
        try app("Chess", ["CFBundleIdentifier": "com.foo.chess", "LSApplicationCategoryType": "public.app-category.board-games"])
        try app("Docs", ["CFBundleIdentifier": "com.google.Chrome.app.abc", "CrAppModeShortcutID": "abc"])
        try box.file("Library/Application Support/Steam/steamapps/common/Portal/data.bin", kilobytes: 300)
        let apps = try await box.scan().items(in: .applications)
        let kinds = Dictionary(uniqueKeysWithValues: apps.map { ($0.name, $0.app?.kind) })
        #expect(kinds == ["Editor": .macApp, "Chess": .game, "Docs": .webApp, "Portal": .game])
        #expect(apps.first { $0.name == "Editor" }?.app?.version == "2.1")
    }

    @Test func countsHardLinksOnceAndIgnoresLinks() async throws {
        let original = try box.file("Downloads/a.zip", kilobytes: 2000)
        Darwin.link(original, box.home + "/Downloads/b.zip")
        try box.link("Downloads/c.zip", to: original)
        let result = try await box.scan()
        #expect(result.scannedBytes == 2000 * 1024)
    }

    @Test func skipsOtherAppsDataWithoutFullAccess() async throws {
        try box.file("Library/Containers/com.gone.app/x.bin", kilobytes: 200)
        try box.file("Library/Mail/x.bin", kilobytes: 200)
        try box.file("Library/Caches/com.foo.bar/x.bin", kilobytes: 200)
        let result = try await box.scan(fullAccess: false)
        #expect(result.items.map(box.relative) == ["Library/Caches/com.foo.bar"])
    }

    @Test func buildsFolderSizes() async throws {
        try box.file("Movies/2024/a.mov", kilobytes: 3000)
        try box.file("Movies/2025/b.mov", kilobytes: 5000)
        var result = try await box.scan()
        let years = result.folders.children(of: box.home + "/Movies")
        #expect(years.map(\.name) == ["2025", "2024"])
        #expect(result.folders.bytes(at: box.home + "/Movies") == Int64(8000 * 1024))
        result.remove(result.items.filter { $0.name == "b.mov" })
        #expect(result.folders.bytes(at: box.home + "/Movies") == Int64(3000 * 1024))
        #expect(result.items(in: .media).count == 1)
    }

    @Test func movingToTheTrashMovesTheSizeToo() async throws {
        let clip = try box.file("Movies/a.mov", kilobytes: 3000)
        try box.file(".Trash/old.zip", kilobytes: 2000)
        var result = try await box.scan()
        let before = result.folders.bytes(at: box.home)
        try FileManager.default.moveItem(atPath: clip, toPath: box.home + "/.Trash/a.mov")
        result.remove(result.items.filter { $0.path == clip })
        result.setTrash(await box.trash().items(), folder: box.home + "/.Trash")
        #expect(result.items(in: .trash).map(\.name) == ["a.mov", "old.zip"])
        #expect(result.folders.bytes(at: box.home + "/.Trash") == Int64(5000 * 1024))
        #expect(result.folders.bytes(at: box.home) == before)
        #expect(!result.folders.children(of: box.home).contains { $0.name == "Movies" })
    }

    /// Folders chosen in the Folders list aren't items the scan listed itself.
    @Test func aPlainFolderLeavesAndComesBackWithItsSize() async throws {
        try box.file("Projects/film/a.mov", kilobytes: 3000)
        try box.file("Projects/notes.txt", kilobytes: 2000)
        try box.file("Movies/b.mov", kilobytes: 4000)
        var result = try await box.scan()
        let before = result.folders
        let total = try #require(before.bytes(at: box.home))
        let folder = box.home + "/Projects"

        let dropped = result.remove([CleanItem(
            path: folder, category: .largeFiles, group: "", safety: .review, bytes: Int64(5000 * 1024), isDirectory: true)])
        #expect(dropped.map(\.name) == ["a.mov"])
        #expect(result.folders.children(of: box.home).map(\.name) == ["Movies"])
        #expect(result.folders.bytes(at: box.home) == total - Int64(5000 * 1024))

        result.restore(folder, bytes: Int64(5000 * 1024), isDirectory: true, listing: dropped)
        #expect(result.folders.children(of: box.home) == before.children(of: box.home))
        #expect(result.folders.children(of: folder) == before.children(of: folder))
        #expect(result.folders.bytes(at: box.home) == total)
        #expect(result.items(in: .media).map(\.name) == ["b.mov", "a.mov"])
    }

    @Test func canBeCancelled() async throws {
        for index in 0..<300 { try box.file("many/\(index)/f.bin", kilobytes: 1) }
        let scanner = DiskScanner(rules: box.rules())
        let task = Task { try await scanner.scan() }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func removingAFolderRemovesWhatWasInside() {
        func item(_ path: String) -> CleanItem {
            CleanItem(path: path, category: .largeFiles, group: "", safety: .review, bytes: 1)
        }
        var result = ScanResult(
            items: [item("/a/b"), item("/a/b/c"), item("/a/bc")], folders: FolderIndex(), scannedBytes: 0,
            fileCount: 0, unreadable: [], duration: 0)
        #expect(result.remove([item("/a/b")]).count == 2)
        #expect(result.items.map(\.path) == ["/a/bc"])
    }
}

@Suite struct InstalledAppsTests {
    @Test(arguments: [
        ("com.foo.bar", "com.foo.bar"), ("ABCDE12345.com.foo.Bar", "com.foo.bar"), ("Slack", nil),
        ("com.foo", nil), ("My.Notes.Folder", nil), ("com..bar", nil), ("com.foo.b/r", nil),
    ] as [(String, String?)])
    func readsBundleIDs(_ name: String, _ expected: String?) {
        #expect(InstalledApps.bundleID(from: name) == expected)
    }

    @Test func helpersBelongToTheirApp() {
        let apps = InstalledApps(namesByID: ["com.foo.Player": "Foo"])
        #expect(apps.name(for: "com.foo.player.helper") == "Foo")
        #expect(!apps.looksAbandoned("com.foo.somethingelse"))
        #expect(apps.looksAbandoned("com.gone.app"))
    }

    @Test func appsRegisteredElsewhereAreNotAbandoned() {
        let apps = InstalledApps(namesByID: [:]) { $0 == "com.gone.app" }
        #expect(!apps.looksAbandoned("com.gone.app"))
    }
}

@Suite struct RelatedFilesTests {
    @Test func findsOnlyExactMatches() throws {
        let box = try Sandbox()
        try box.file("Library/Caches/com.foo.editor/x", kilobytes: 100)
        try box.file("Library/Preferences/com.foo.editor.plist", kilobytes: 4)
        try box.file("Library/Application Support/Editor/x", kilobytes: 100)
        try box.file("Library/Application Support/Editor Pro/x", kilobytes: 100)
        try box.file("Library/Caches/com.foo.editor2/x", kilobytes: 100)
        let app = CleanItem(
            path: "/Applications/Editor.app", name: "Editor", category: .applications, group: "", safety: .review,
            bytes: 1, app: AppInfo(bundleID: "com.foo.editor", version: nil, kind: .macApp, lastUsed: nil))
        let found = RelatedFiles(home: box.home, policy: SafetyPolicy(home: box.home)).find(for: app)
        #expect(Set(found.map(box.relative)) == [
            "Library/Caches/com.foo.editor", "Library/Preferences/com.foo.editor.plist",
            "Library/Application Support/Editor",
        ])
    }

    @Test func supportFilesStayWhenAnotherAppUsesThem() throws {
        let box = try Sandbox()
        func app(_ folder: String, _ id: String) throws -> CleanItem {
            CleanItem(
                path: try box.folder(folder), category: .applications, group: "", safety: .review, bytes: 1,
                app: AppInfo(bundleID: id, version: nil, kind: .macApp, lastUsed: nil))
        }
        let real = try app("Applications/Editor.app", "com.foo.editor")
        let copy = try app("Downloads/Editor copy.app", "com.foo.Editor")
        let sameName = try app("Tools/Editor.app", "com.other.thing")
        let other = try app("Applications/Player.app", "com.foo.player")
        let policy = SafetyPolicy(home: box.home)
        let finder = RelatedFiles(home: box.home, policy: policy)
        #expect(finder.sharesFiles(copy, with: [real, copy, other], removing: [copy.path]) == real.path)
        #expect(finder.sharesFiles(sameName, with: [real, sameName, other], removing: [sameName.path]) == real.path)
        #expect(finder.sharesFiles(real, with: [real, other], removing: [real.path]) == nil)
        // Removing both copies leaves nobody who needs the files.
        #expect(finder.sharesFiles(real, with: [real, copy], removing: [real.path, copy.path]) == nil)
        // One the scan didn't list, but the system knows.
        let hidden = RelatedFiles(home: box.home, policy: policy) { _ in [copy.path] }
        #expect(hidden.sharesFiles(real, with: [real], removing: [real.path]) == copy.path)
    }

    @Test(arguments: ["Google", "google", "GOOGLE", "com.foo.editor", "COM.Foo.Editor"])
    func anAppCannotClaimAnotherAppsFolderByName(_ name: String) throws {
        let box = try Sandbox()
        try box.file("Library/Application Support/Google/Chrome/x", kilobytes: 100)
        try box.file("Library/Application Support/com.foo.editor/x", kilobytes: 100)
        let impostor = app("/Applications/\(name).app", "com.evil.app")
        #expect(RelatedFiles(home: box.home, policy: SafetyPolicy(home: box.home)).find(for: impostor).isEmpty)
    }

    /// One app's name can be the other's bundle ID. Both would use the same folder.
    @Test func aNameThatIsAnotherAppsIDCountsAsShared() throws {
        let box = try Sandbox()
        let real = app(try box.folder("Applications/Editor.app"), "com.foo.editor")
        let impostor = app(try box.folder("Downloads/COM.foo.editor.app"), "com.evil.app")
        let finder = RelatedFiles(home: box.home, policy: SafetyPolicy(home: box.home))
        #expect(finder.sharesFiles(impostor, with: [real, impostor], removing: [impostor.path]) == real.path)
        #expect(finder.sharesFiles(real, with: [real, impostor], removing: [real.path]) == impostor.path)
        // The scan missed the real one, but the system knows it.
        let system = RelatedFiles(home: box.home, policy: SafetyPolicy(home: box.home)) { id in
            id.lowercased() == "com.foo.editor" ? [real.path] : []
        }
        #expect(system.sharesFiles(impostor, with: [impostor], removing: [impostor.path]) == real.path)
    }

    @Test(arguments: [".", "..", ".hidden", "a/../b.c"])
    func strangeBundleIDsFindNothing(_ id: String) throws {
        let box = try Sandbox()
        try box.file("Library/Application Support/x/y")
        try box.file("Library/Caches/.hidden/y")
        #expect(RelatedFiles(home: box.home, policy: SafetyPolicy(home: box.home)).find(for: app("/Applications/Q.app", id)).isEmpty)
    }

    private func app(_ path: String, _ id: String) -> CleanItem {
        CleanItem(
            path: path, name: ((path as NSString).lastPathComponent as NSString).deletingPathExtension,
            category: .applications, group: "", safety: .review, bytes: 1,
            app: AppInfo(bundleID: id, version: nil, kind: .macApp, lastUsed: nil))
    }
}
