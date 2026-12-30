import Foundation
import Testing
@testable import CleanCore

/// Tries to delete what must never be deleted. The first suite looks at the real Mac the
/// tests run on, but only asks for permission; it never calls anything that deletes.
@Suite struct SystemProtectionTests {
    let policy = SafetyPolicy(home: "/Users/tester")

    /// macOS publishes the files it protects from everyone. None of them may be allowed here.
    @Test func refusesEverythingMacOSProtects() throws {
        let list = try String(contentsOfFile: "/System/Library/Sandbox/rootless.conf", encoding: .utf8)
        let paths = list.split(separator: "\n").filter { !$0.hasPrefix("#") }.compactMap { line in
            line.firstIndex(of: "/").map { String(line[$0...]).trimmingCharacters(in: .whitespaces) }
        }
        #expect(paths.count > 50)
        for path in paths {
            #expect(policy.refusal(for: path) != nil, "\(path)")
            #expect(policy.refusal(for: path + "/anything") != nil, "\(path)/anything")
        }
    }

    @Test func refusesEveryRealSystemFolder() throws {
        let folders = [
            "/", "/System", "/System/Library", "/System/Library/CoreServices", "/System/Applications",
            "/System/Applications/Utilities", "/System/Volumes", "/usr", "/usr/bin", "/usr/lib", "/usr/local", "/bin",
            "/sbin", "/Library", "/Library/LaunchDaemons", "/Library/Extensions", "/Library/Keychains",
            "/Library/Preferences", "/Library/Application Support", "/private", "/private/etc", "/private/var",
            "/private/var/db", "/dev", "/opt", "/Volumes", "/Users",
        ]
        var checked = 0
        for folder in folders {
            #expect(policy.refusal(for: folder) != nil, "\(folder)")
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
                let path = folder == "/" ? "/" + name : folder + "/" + name
                #expect(policy.refusal(for: path) != nil, "\(path)")
                #expect(policy.refusal(for: path.uppercased()) != nil, "\(path) in capitals")
                checked += 1
            }
        }
        #expect(checked > 1_000)
    }

    /// The second layer: even with the policy out of the way, macOS's own marks are respected.
    /// `verify` only looks.
    @Test(arguments: ["/usr/bin/true", "/bin/ls", "/System/Library/CoreServices", "/Applications/Safari.app"])
    func theRemoverRecognisesSystemFiles(_ path: String) throws {
        try #require(access(path, F_OK) == 0)
        #expect(throws: RemovalError.systemFile) { try SecureRemover.verify(path, identity: nil) }
    }

    @Test(arguments: ["/", "/Users", "", "Users/tester"])
    func anOddHomeFolderNeverUnlocksTheDisk(_ home: String) {
        let policy = SafetyPolicy(home: home)
        for path in ["/System/x", "/usr/bin/ls", "/Users/tester/Documents/a.txt", "/etc/hosts", "/Library/x"] {
            #expect(policy.refusal(for: path) != nil, "\(path)")
        }
    }
}

/// Fills a throwaway home folder with important files, calls all of them safe to delete, and
/// asks for everything to be deleted.
@Suite struct ImportantFilesTests {
    let box: Sandbox
    init() throws { box = try Sandbox() }

    static let important = [
        "Library/Keychains/login.keychain-db", "Library/Mail/V10/inbox.mbox", "Library/Messages/chat.db",
        "Library/Safari/History.db", "Library/Calendars/Calendar.sqlitedb", "Library/Accounts/Accounts4.sqlite",
        "Library/Cookies/Cookies.binarycookies", "Library/Preferences/com.apple.finder.plist",
        "Library/Preferences/loginwindow.plist", "Library/Preferences/.GlobalPreferences.plist",
        "Library/Application Support/AddressBook/AddressBook.sqlitedb", "Library/Application Support/Music/Cache",
        "Library/Application Support/com.apple.TCC/TCC.db", "Library/Application Support/Xcode/data",
        "Library/Application Support/CloudDocs/session/db", "Library/Application Support/default.store",
        "Library/Application Support/Google/Chrome/Default/Login Data",
        "Library/Group Containers/group.com.apple.notes/NoteStore.sqlite",
        "Library/Group Containers/243LU875E5.groups.com.apple.podcasts/db",
        "Library/Containers/com.apple.Notes/Data/x", "Library/Containers/com.foo.app/Data/Documents/work.doc",
        "Library/Application Scripts/243LU875E5.com.apple.x/run", "Library/Caches/CloudKit/db",
        "Library/Fonts/Mine.ttf", "Library/Photos/x.db", "Library/Biome/x", "Library/HomeKit/core.sqlite",
        "Library/Mobile Documents/.Trash/x", "Library/Mobile Documents/com~apple~CloudDocs/.Trash/x",
        "Pictures/Photos Library.photoslibrary/originals/a.heic", "Music/Music/Music Library.musiclibrary/Library.musicdb",
        ".ssh/id_ed25519", ".gnupg/key", ".aws/credentials", ".config/gh/hosts.yml", ".zshrc", ".gitconfig",
        "code/app/.git/HEAD", "Dropbox/x", "OneDrive - Work/x", "Documents/x", "Desktop/x",
    ]

    /// The file itself and every folder above it.
    private func chain(_ relative: String) -> [String] {
        let parts = relative.split(separator: "/")
        return (1...parts.count).map { parts.prefix($0).joined(separator: "/") }
    }

    /// Paths in the list that the app may delete, because they're ordinary files or folders
    /// that belong to the person using it. They have to go to the Trash.
    private static let personal: Set<String> = [
        "Documents/x", "Desktop/x", "Dropbox/x", "OneDrive - Work/x", "code", "code/app",
        "Library/Application Support/Google", "Library/Containers/com.foo.app", "Music/Music",
    ]

    @Test func importantFilesSurviveEvenWhenCalledSafe() async throws {
        for path in Self.important { try box.file(path, kilobytes: 4) }
        let targets = Set(Self.important.flatMap(chain)).subtracting(Self.personal)
        // Stands in for the Trash, and fails the test when anything gets that far.
        let service = CleanupService(policy: SafetyPolicy(home: box.home)) { url in
            Issue.record("Tried to delete \(url.path)")
            return nil
        }
        for category in [CleanCategory.caches, .trash, .largeFiles] {
            let items = targets.map { box.item($0, category, .safe) }
            #expect(items.allSatisfy { !service.canDelete($0) })
            let report = await service.clean(items)
            #expect(report.removed.map(\.item.path) == [])
            #expect(report.failures.count == targets.count)
        }
        for path in Self.important { #expect(box.exists(path), "\(path)") }
    }

    /// "~/LIBRARY/mail" opens the same folder as "~/Library/Mail".
    @Test func capitalsMakeNoDifference() {
        let policy = SafetyPolicy(home: box.home)
        for path in Set(Self.important.flatMap(chain)).subtracting(Self.personal) {
            for variant in [path.lowercased(), path.uppercased()] {
                #expect(policy.refusal(for: box.home + "/" + variant) != nil, "\(variant)")
            }
        }
    }

    @Test func personalFilesNeverSkipTheTrash() throws {
        let service = CleanupService(policy: SafetyPolicy(home: box.home))
        for path in ["Documents/thesis.pdf", "code/app", "Library/Containers/com.foo.app", ".ollama/models",
                     "Library/Application Support/MobileSync/Backup/phone", "Library/Developer/Xcode/Archives/a"] {
            try box.file(path + "/data")
            for category in [CleanCategory.caches, .trash, .developer] {
                #expect(service.canDelete(box.item(path, category, .safe)), "\(path)")
                #expect(service.mode(for: box.item(path, category, .safe)) == .trash, "\(path)")
            }
        }
    }

    /// The other direction: what the rules call safe really is a place that rebuilds itself.
    @Test func everySafeRuleIsAboutSomethingThatRebuildsItself() async throws {
        for path in ["Library/Caches/com.foo.app/a", "Library/Logs/Foo/a", ".npm/_cacache/a", ".cache/pip/a",
                     "Library/Developer/Xcode/DerivedData/App/a", "Library/Developer/CoreSimulator/Caches/a",
                     "Library/Developer/Xcode/iOS DeviceSupport/18/a", "Library/pnpm/store/a",
                     "Library/Containers/com.foo.app/Data/Library/Caches/a",
                     "Library/Application Support/Foo/Code Cache/a", "Documents/report.pdf"] {
            try box.file(path, kilobytes: 2_000)
        }
        let policy = SafetyPolicy(home: box.home)
        let safe = try await box.scan(apps: ["com.foo.app": "Foo"]).items.filter { $0.safety == .safe }
        #expect(safe.count >= 9)
        for item in safe { #expect(policy.rebuildsItself(item.path), "\(item.path)") }
    }

    @Test func lockedFilesAreLeftAlone() throws {
        let path = try box.file("Documents/contract.pdf")
        chflags(path, UInt32(UF_IMMUTABLE))
        defer { chflags(path, 0) }
        #expect(throws: RemovalError.locked) { try SecureRemover.verify(path, identity: nil) }
    }

    @Test func theNameHasToMatchTheDisk() throws {
        let path = try box.file("Library/Caches/com.foo.app/a")
        try SecureRemover.verify(path, identity: nil)
        let odd = [box.home + "/library/Caches/com.foo.app/a", box.home + "/Library/Caches/com.foo.app/A"]
        for path in odd where access(path, F_OK) == 0 {
            #expect(throws: RemovalError.changed) { try SecureRemover.verify(path, identity: nil) }
        }
    }
}
