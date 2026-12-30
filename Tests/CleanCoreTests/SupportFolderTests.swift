import Foundation
import Testing
@testable import CleanCore

/// Version 1.1 and earlier were called Clean My App and kept their files in a folder of that name.
@Suite struct SupportFolderTests {
    @Test func startsInTheNewFolder() throws {
        let box = try Sandbox()
        #expect(SupportFolder.locate(home: box.home).path == box.home + "/Library/Application Support/SafaClean")
    }

    @Test func bringsTheNeverDeleteListAlong() throws {
        let box = try Sandbox()
        let kept = try box.file("Documents/will.pdf")
        try KeepList(folder: oldFolder(box), home: box.home).add([URL(fileURLWithPath: kept)])

        let folder = SupportFolder.locate(home: box.home)

        #expect(folder.lastPathComponent == "SafaClean")
        #expect(KeepList(folder: folder, home: box.home).files.map(\.name) == ["will.pdf"])
        #expect(!FileManager.default.fileExists(atPath: oldFolder(box).path))
    }

    @Test func leavesTheNewListAloneWhenBothExist() throws {
        let box = try Sandbox()
        let new = box.home + "/Library/Application Support/SafaClean"
        try write("old", to: "Library/Application Support/CleanMyApp/never-delete.json", in: box)
        try write("new", to: "Library/Application Support/SafaClean/never-delete.json", in: box)

        #expect(SupportFolder.locate(home: box.home).path == new)
        #expect(try String(contentsOfFile: new + "/never-delete.json", encoding: .utf8) == "new")
    }

    /// Losing the list quietly would let kept files be deleted, so the old folder stays in use.
    @Test func keepsUsingTheOldFolderWhenItCannotBeMoved() throws {
        let box = try Sandbox()
        try write("[]", to: "Library/Application Support/CleanMyApp/never-delete.json", in: box)
        let support = box.home + "/Library/Application Support"
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: support)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: support) }

        #expect(SupportFolder.locate(home: box.home).lastPathComponent == "CleanMyApp")
    }

    private func write(_ text: String, to relative: String, in box: Sandbox) throws {
        try box.folder((relative as NSString).deletingLastPathComponent)
        try text.write(toFile: box.home + "/" + relative, atomically: true, encoding: .utf8)
    }

    private func oldFolder(_ box: Sandbox) -> URL {
        URL(fileURLWithPath: box.home + "/Library/Application Support/CleanMyApp")
    }
}
