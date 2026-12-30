import Foundation
import Testing
@testable import CleanCore

@Suite struct SafetyPolicyTests {
    let home = "/Users/tester"
    var policy: SafetyPolicy {
        SafetyPolicy(home: home, ownBundlePath: "/Applications/Safa Clean.app", ownBundleID: "io.example.Clean")
    }

    @Test(arguments: [
        "/", "/System", "/System/Library/CoreServices", "/usr/bin/ls", "/bin/sh", "/etc/hosts",
        "/private/var/db/x", "/private/etc/hosts", "/Library/Keychains/System.keychain",
        "/Library/Application Support/Foo", "/Library/LaunchDaemons/x.plist", "/Users", "/Users/tester",
        "/Users/other/Documents/a.txt", "/Applications", "/Applications/Utilities",
        "/Applications/Foo.app/Contents/MacOS/Foo", "/Volumes/Backup/file", "/Library/Caches",
        "/Library/Caches/com.apple.iconservices.store", "/opt/homebrew/bin",
    ])
    func refusesSystemLocations(_ path: String) { #expect(policy.refusal(for: path) != nil) }

    @Test(arguments: [
        "Library", "Library/Caches", "Library/Mail", "Library/Mail/V10/x.mbox", "Library/Messages/chat.db",
        "Library/Keychains/login.keychain-db", "Library/Safari/History.db", "Library/Preferences",
        "Library/Preferences/com.apple.finder.plist", "Library/Preferences/.GlobalPreferences.plist",
        "Library/Application Support", "Library/Application Support/AddressBook",
        "Library/Application Support/com.apple.TCC", "Library/Application Support/MobileSync",
        "Library/Application Support/Google/Chrome/Default", "Library/Containers",
        "Library/Containers/com.apple.Notes", "Library/Containers/com.foo.bar/Data",
        "Library/Containers/com.foo.bar/Data/Documents/x", "Library/Group Containers/group.com.foo",
        "Library/Caches/CloudKit", "Library/Caches/com.apple.bird", "Library/Mobile Documents",
        "Library/Mobile Documents/com~apple~CloudDocs", "Library/Mobile Documents/com~apple~CloudDocs/Documents",
        "Documents", "Desktop", "Downloads", "Movies", "Music", "Pictures", "Applications",
        ".ssh", ".ssh/id_ed25519", ".gnupg", ".aws/credentials", ".config/gh/hosts.yml", ".zshrc",
        ".Trash", ".npm", ".gradle", ".cache", ".cache/huggingface/hub", ".docker/config.json",
        "Pictures/Photos Library.photoslibrary", "Pictures/Photos Library.photoslibrary/originals/a.heic",
        "Movies/Trip.fcpbundle/Original Media/a.mov", "code/app/.git", "code/app/.git/objects/pack/x.pack",
        "Applications/Foo.app/Contents/Info.plist", "Library/Application Support/SafaClean",
        "Library/Application Support/CleanMyApp",
        "Library/Containers/io.example.Clean",
    ])
    func refusesPrivateAndSharedFolders(_ relative: String) {
        #expect(policy.refusal(for: home + "/" + relative) != nil)
    }

    @Test(arguments: [
        "Documents/../Library/Mail", "Documents/./x", "Documents//x", "Library/Caches/../Mail", "Documents/",
    ])
    func refusesPathsThatAreNotCanonical(_ relative: String) {
        #expect(policy.refusal(for: home + "/" + relative) != nil)
    }

    @Test func refusesNulBytesAndRelativePaths() {
        #expect(policy.refusal(for: home + "/Documents/a\0b") != nil)
        #expect(policy.refusal(for: "Documents/a") != nil)
        #expect(policy.refusal(for: "") != nil)
    }

    @Test func doesNotConfuseSimilarHomeNames() {
        #expect(policy.refusal(for: "/Users/tester2/Downloads/a.zip") != nil)
    }

    @Test func refusesItselfAndItsParents() {
        #expect(policy.refusal(for: "/Applications/Safa Clean.app") != nil)
        let inDownloads = SafetyPolicy(home: home, ownBundlePath: home + "/Downloads/Tools/Safa Clean.app")
        #expect(inDownloads.refusal(for: home + "/Downloads/Tools") != nil)
        #expect(inDownloads.refusal(for: home + "/Downloads/Other") == nil)
    }

    @Test(arguments: [
        "/Applications/Foo.app", "/Applications/Adobe/Bar.app", "/Users/Shared/old.zip", "/Library/Caches/com.foo",
    ])
    func allowsAppsAndSharedFiles(_ path: String) { #expect(policy.refusal(for: path) == nil) }

    @Test(arguments: [
        "Downloads/big.dmg", "Movies/clip.mov", "Desktop/shot.png", "old-project", "Trip.fcpbundle",
        "code/app/node_modules", "Library/Caches/com.spotify.client", "Library/Caches/Google",
        "Library/Logs/Foo", ".Trash/old.zip", "Library/Containers/com.gone.app",
        "Library/Containers/com.foo.app/Data/Library/Caches",
        "Library/Application Support/Google/Chrome/Default/Code Cache",
        "Library/Mobile Documents/com~apple~CloudDocs/film.mov", "Applications/Chrome Apps.localized/Docs.app",
    ])
    func allowsWhatTheAppOffers(_ relative: String) {
        #expect(policy.refusal(for: home + "/" + relative) == nil)
    }

    /// If a rule offers something the policy refuses, the button would always fail.
    @Test func everyRuleThatOffersDeletionIsAllowed() {
        let rules = RuleBook(home: home, roots: [], apps: InstalledApps(namesByID: [:]))
        #expect(rules.deletableExactPaths.count > 20)
        for path in rules.deletableExactPaths { #expect(policy.refusal(for: path) == nil, "\(path)") }
    }
}
