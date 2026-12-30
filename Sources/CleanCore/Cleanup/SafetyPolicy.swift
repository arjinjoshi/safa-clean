import Foundation

/// The last word on whether a path may be deleted.
///
/// This is deliberately separate from `RuleBook`. The rule book suggests; this refuses. It
/// is an allowlist, looks only at the path, and trusts nothing the scan said, so a mistake
/// in a rule can't turn into a deleted Mail folder.
///
/// Mac disks usually ignore letter case, so "~/library/mail" opens the real Mail folder.
/// Every comparison here is made in lowercase for that reason.
public struct SafetyPolicy: Sendable {
    public struct Refusal: Error, Equatable, LocalizedError {
        public let reason: String
        public var errorDescription: String? { reason }
    }

    private let home: String
    private let ownBundlePath: String?
    private let ownBundleID: String?

    public init(home: String, ownBundlePath: String? = nil, ownBundleID: String? = nil) {
        self.home = Self.fold(home)
        self.ownBundlePath = ownBundlePath.map(Self.fold)
        self.ownBundleID = ownBundleID.map(Self.fold)
    }

    /// Returns nil when deletion is allowed, or the reason it isn't.
    public func refusal(for path: String) -> Refusal? {
        guard Self.isCanonical(path) else { return Refusal(reason: "The path isn’t valid.") }
        let path = Self.fold(path)
        if let own = ownBundlePath, path == own || PathTools.isInside(own, path) {
            return Refusal(reason: "This is Safa Clean itself. Quit it and drag it to the Trash instead.")
        }
        let allowed: Bool
        if let parts = homeParts(path) {
            allowed = allowsInHome(parts)
        } else if PathTools.isInside(path, "/applications") {
            allowed = Self.isWholeApp(PathTools.names(path, below: "/applications"))
        } else if PathTools.isInside(path, "/users/shared") {
            allowed = Self.allowsOrdinary(PathTools.names(path, below: "/users/shared"))
        } else if PathTools.isInside(path, "/library/caches") || PathTools.isInside(path, "/library/logs") {
            let parts = PathTools.names(path, below: "/library")
            allowed = parts.count == 2 && !Self.isApple(parts[1])
        } else {
            allowed = false
        }
        return allowed ? nil : Refusal(reason: "This location is protected.")
    }

    /// Whether this is an item in the Trash.
    public func isInTrash(_ path: String) -> Bool {
        guard refusal(for: path) == nil, let parts = homeParts(Self.fold(path)) else { return false }
        return parts[0] == ".trash"
    }

    /// Whether this is directly in the Trash, where Finder puts things. Disks other than the
    /// one with the home folder have a Trash of their own.
    func isWhereFinderPutsTrash(_ path: String) -> Bool {
        if isInTrash(path) { return homeParts(Self.fold(path))?.count == 2 }
        guard Self.isCanonical(path) else { return false }
        var names = PathTools.names(path).dropFirst()
        if names.starts(with: ["System", "Volumes", "Data"]) { names = names.dropFirst(3) }
        if names.first == "Volumes" { names = names.dropFirst(2) }
        return names.count == 3 && names.starts(with: [".Trashes", String(getuid())])
    }

    /// Whether what's here comes back by itself, so deleting it can skip the Trash. Anything
    /// else is moved to the Trash first, even if the scan called it safe.
    public func rebuildsItself(_ path: String) -> Bool {
        guard refusal(for: path) == nil else { return false }
        let path = Self.fold(path)
        guard let parts = homeParts(path) else {
            return PathTools.isInside(path, "/library/caches") || PathTools.isInside(path, "/library/logs")
        }
        if parts[0] == ".cache" || Self.packageCaches.contains(parts.joined(separator: "/")) { return true }
        guard parts[0] == "library" else { return false }
        switch parts[1] {
        case "caches", "logs", "pnpm": return true
        case "application support": return parts.count >= 4 && Self.isAppCache(parts[parts.count - 1])
        case "containers": return parts.count == 6
        case "developer": return parts[2] == "coresimulator" || parts[3] != "archives"
        default: return false
        }
    }

    // MARK: - Organizing

    /// Why the files in a folder can't be sorted into new folders, or nil. Only folders people keep
    /// their own files in are allowed: apps look for their files in the exact place they left them.
    func organizingRefusal(for folder: String) -> Refusal? {
        let refusal = Refusal(reason: "Organize works in your own folders, such as Downloads, Desktop and Documents.")
        guard Self.isCanonical(folder), var parts = homeParts(Self.fold(folder)) else { return refusal }
        if parts.starts(with: ["library", "mobile documents", "com~apple~clouddocs"]) {
            parts.removeFirst(3)
        } else if ["library", "applications"].contains(parts[0]) {
            return refusal
        }
        let isOrdinary = parts.allSatisfy { part in
            let ext = FileTypes.fileExtension(part)
            return !part.hasPrefix(".") && ext != "app" && FileTypes.packages[ext] == nil
        }
        return isOrdinary ? nil : refusal
    }

    /// Whether this is one of the folders macOS makes for everyone, such as Downloads.
    func isStandardFolder(_ path: String) -> Bool {
        guard let parts = homeParts(Self.fold(path)) else { return false }
        return parts.count == 1 && Self.standardFolders.contains(parts[0])
    }

    // MARK: - Home folder

    /// The path below the home folder, or nil when it's somewhere else. A home folder right
    /// under "/" would make the whole disk count as personal files, so that is refused.
    private func homeParts(_ path: String) -> [String]? {
        guard PathTools.names(home).count >= 3, PathTools.isInside(path, home) else { return nil }
        return PathTools.names(path, below: home)
    }

    private func allowsInHome(_ parts: [String]) -> Bool {
        switch parts[0] {
        case ".trash":
            return parts.count == 2 && parts[1] != ".ds_store"
        case "library":
            return allowsInLibrary(Array(parts.dropFirst()))
        case "applications":
            return Self.isWholeApp(Array(parts.dropFirst()))
        case let first where first.hasPrefix("."):
            let relative = parts.joined(separator: "/")
            if Self.packageCaches.contains(relative) || Self.downloadedTools.contains(relative) { return true }
            return parts.count == 2 && first == ".cache"
                || parts.count == 3 && parts[0] == ".android" && parts[1] == "avd"
        default:
            if parts.count == 1, Self.standardFolders.contains(parts[0]) || Self.isSyncedFolder(parts[0]) { return false }
            return Self.allowsOrdinary(parts)
        }
    }

    private func allowsInLibrary(_ parts: [String]) -> Bool {
        guard parts.count >= 2 else { return false }
        let name = parts[1]
        if let own = ownBundleID, name == own || Self.ownFolders.contains(name) { return false }
        switch parts[0] {
        case "caches":
            return parts.count == 2 && !Self.essentialCaches.contains(name)
        case "logs":
            return parts.count == 2
        case "application support":
            if parts.count == 4, parts[1] == "mobilesync", parts[2] == "backup" { return true }
            if Self.isApple(name) || Self.isSystemSupport(name) { return false }
            if parts.count == 2 { return true }
            if parts.count == 5, parts[1...3] == ["steam", "steamapps", "common"] { return true }
            return Self.isAppCache(parts[parts.count - 1])
        case "containers":
            if parts.count == 2 { return Self.isOtherApp(name) }
            return parts.count == 5 && parts[2...4] == ["data", "library", "caches"]
        case "httpstorages", "webkit", "saved application state", "application scripts":
            return parts.count == 2 && Self.isOtherApp(name)
        case "preferences", "launchagents":
            return parts.count == 2 && name.hasSuffix(".plist") && Self.isOtherApp(String(name.dropLast(6)))
        case "developer":
            if parts == ["developer", "coresimulator", "caches"] { return true }
            guard parts.count == 4, name == "xcode" else { return false }
            return ["deriveddata", "archives"].contains(parts[2]) || parts[2].hasSuffix(" devicesupport")
        case "android":
            return parts == ["android", "sdk"]
        case "pnpm":
            return parts == ["pnpm", "store"]
        case "mobile documents", "cloudstorage":
            guard parts.count >= 3, !name.hasPrefix("."), !parts[2].hasPrefix(".") else { return false }
            if parts.count == 3, Self.standardFolders.contains(parts[2]) { return false }
            return Self.allowsOrdinary(Array(parts.dropFirst(2)))
        default:
            return false
        }
    }

    // MARK: - Checks

    /// A file or folder the user made. Refuses parts of apps, libraries, and Git repositories.
    private static func allowsOrdinary(_ parts: [String]) -> Bool {
        let last = parts[parts.count - 1]
        if last == ".git" || lockedLibraries.contains(FileTypes.fileExtension(last)) { return false }
        return !parts.dropLast().contains { part in
            let ext = FileTypes.fileExtension(part)
            return part == ".git" || ext == "app" || FileTypes.packages[ext] != nil
        }
    }

    private static func isWholeApp(_ parts: [String]) -> Bool {
        guard let last = parts.last, FileTypes.fileExtension(last) == "app", last != "safari.app" else { return false }
        return !parts.dropLast().contains { FileTypes.fileExtension($0) == "app" }
    }

    /// Apple's names also turn up after a team prefix, as in "243LU875E5.groups.com.apple.podcasts".
    private static func isApple(_ name: String) -> Bool {
        name.contains("com.apple.") || name.hasPrefix("apple")
    }

    /// Named after an app that isn't Apple's. macOS uses plain words, such as "loginwindow".
    private static func isOtherApp(_ name: String) -> Bool {
        !isApple(name) && !name.hasPrefix(".") && name.contains(".")
    }

    private static func isAppCache(_ name: String) -> Bool { name == "cache" || chromiumCaches.contains(name) }

    private static func isSystemSupport(_ name: String) -> Bool {
        systemSupport.contains(name) || name.hasPrefix("default.store")
    }

    /// Deleting one of these here would delete it on every synced computer.
    private static func isSyncedFolder(_ name: String) -> Bool {
        ["dropbox", "onedrive", "google drive", "icloud drive", "box", "box sync", "mega", "pcloud drive", "creative cloud files"]
            .contains { name == $0 || name.hasPrefix($0 + " ") }
    }

    static func isCanonical(_ path: String) -> Bool {
        guard path.utf8.first == UInt8(ascii: "/"), path.utf8.count > 1, !path.utf8.contains(0) else { return false }
        return PathTools.names(path).dropFirst().allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// Lowercase, with accents always stored the same way.
    static func fold(_ text: String) -> String {
        text.folding(options: .caseInsensitive, locale: nil).decomposedStringWithCanonicalMapping
    }

    // MARK: - Tables (all lowercase)

    private static let ownFolders = Set([SupportFolder.name, SupportFolder.oldName].map(fold))
    private static let essentialCaches = Set(RuleBook.essentialCaches.map(fold))
    private static let chromiumCaches = Set(RuleBook.chromiumCaches.map(fold))

    private static let standardFolders: Set<String> = [
        "applications", "desktop", "documents", "downloads", "library", "movies", "music",
        "pictures", "public", "sites",
    ]

    private static let lockedLibraries: Set<String> = [
        "photoslibrary", "musiclibrary", "tvlibrary", "aplibrary", "theater",
    ]

    /// Folders in Application Support that belong to macOS or an app that comes with it.
    private static let systemSupport: Set<String> = [
        "accountsd", "addressbook", "animoji", "app store", "appplaceholdersyncd", "automator", "books",
        "caches", "calculator", "calendar", "callhistorydb", "callhistorytransactions", "campouiinternal",
        "categories", "chess", "clock", "clouddocs", "contacts", "contactsd", "controlcenter",
        "crashreporter", "dictionary", "differentialprivacy", "diskimages", "dock", "facetime",
        "fileprovider", "find my", "findmy", "finder", "font book", "freeform", "games", "home",
        "homeenergyd", "icdd", "icloud", "icloudmailagent", "identityservicesd", "image capture",
        "instruments", "intelligenceflow", "iphone mirroring", "journal", "knowledge", "launchpad",
        "locationaccessstored", "logs", "mail", "maps", "messages", "mission control", "mobilesync",
        "music", "networkserviceproxy", "news", "notes", "passwords", "phone", "photo booth", "photos",
        "podcasts", "preview", "privatecloudcomputed", "quicktime player", "reminders", "safari",
        "shortcuts", "siri", "spotlight", "stickersd", "stickies", "stocks", "syncservices",
        "system preferences", "system settings", "textedit", "time machine", "tips", "tipsd", "translate",
        "transparencyd", "trustedpeershelper", "tv", "videosubscriptionsd", "voice memos", "voicememos",
        "weather", "xcode",
    ]

    /// Downloaded again by the tool that made them.
    private static let packageCaches: Set<String> = [
        ".npm/_cacache", ".npm/_npx", ".npm/_logs", ".gradle/caches", ".gradle/wrapper/dists",
        ".cargo/registry", ".yarn/berry/cache", ".bun/install/cache", ".cocoapods/repos", ".android/cache",
    ]

    private static let downloadedTools: Set<String> = [
        ".m2/repository", ".pub-cache/hosted", ".ollama/models", ".lmstudio/models",
    ]
}
