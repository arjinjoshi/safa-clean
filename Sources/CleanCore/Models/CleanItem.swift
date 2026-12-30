import Foundation

/// The section of the app an item appears in.
public enum CleanCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case caches, logs, developer, trash, installers, media
    case applications, leftovers, backups, largeFiles, appData

    public var id: String { rawValue }
}

/// How much thought deleting an item needs. This drives colour, preselection, and
/// which deletion modes are offered.
public enum Safety: Int, Codable, Sendable, Comparable {
    /// Rebuilt or downloaded again automatically. Holds nothing personal.
    case safe
    /// Only the user can say whether it is still wanted.
    case review
    /// Shown so the numbers add up, but the app never deletes it.
    case protected

    public static func < (a: Safety, b: Safety) -> Bool { a.rawValue < b.rawValue }
}

public enum MediaKind: String, Codable, Sendable { case video, photo, audio, library }

public enum AppKind: String, Codable, Sendable { case macApp, webApp, game }

/// Which file on disk a path referred to when it was scanned. Checked again right before
/// deletion, so a path that was swapped for something else in between is refused.
public struct FileIdentity: Hashable, Codable, Sendable {
    public let device: Int32
    public let inode: UInt64

    public init(device: Int32, inode: UInt64) {
        self.device = device
        self.inode = inode
    }

    /// The file at this path now. A symbolic link is described itself, not what it points to.
    public init?(path: String) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        self.init(device: info.st_dev, inode: info.st_ino)
    }
}

/// One thing the user can act on: a file, or a folder treated as a unit.
public struct CleanItem: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public internal(set) var path: String
    public var name: String
    public var category: CleanCategory
    public var group: String
    public var safety: Safety
    /// One sentence on what this is and what deleting it means.
    public var note: String
    public var bytes: Int64
    public var fileCount: Int
    public var modified: Date?
    public var isDirectory: Bool
    public var identity: FileIdentity?
    /// Remove what is inside but keep the folder itself.
    public var contentsOnly: Bool
    public var ownerBundleID: String?
    public var needsAdmin: Bool
    public var inCloud: Bool
    public var mediaKind: MediaKind?
    public var app: AppInfo?
    /// Where something in the Trash came from, if that's known.
    public var originalPath: String?

    public init(
        path: String, name: String? = nil, category: CleanCategory, group: String,
        safety: Safety, note: String = "", bytes: Int64, fileCount: Int = 1,
        modified: Date? = nil, isDirectory: Bool = false, identity: FileIdentity? = nil,
        contentsOnly: Bool = false, ownerBundleID: String? = nil, needsAdmin: Bool = false,
        inCloud: Bool = false, mediaKind: MediaKind? = nil, app: AppInfo? = nil,
        originalPath: String? = nil
    ) {
        self.path = path
        self.name = name ?? (path as NSString).lastPathComponent
        self.category = category
        self.group = group
        self.safety = safety
        self.note = note
        self.bytes = bytes
        self.fileCount = fileCount
        self.modified = modified
        self.isDirectory = isDirectory
        self.identity = identity
        self.contentsOnly = contentsOnly
        self.ownerBundleID = ownerBundleID
        self.needsAdmin = needsAdmin
        self.inCloud = inCloud
        self.mediaKind = mediaKind
        self.app = app
        self.originalPath = originalPath
    }

    public var url: URL { URL(fileURLWithPath: path, isDirectory: isDirectory) }
    public var folder: String { (path as NSString).deletingLastPathComponent }

    /// Whether this belongs in a list searched for `text`. Looks at the name and the place its row shows,
    /// where the home folder is ~: otherwise your own user name would match every file you have.
    public func matches(_ text: String, home: String) -> Bool {
        if name.localizedCaseInsensitiveContains(text) { return true }
        let place = category == .trash ? originalPath : path
        return place?.abbreviated(home: home).localizedCaseInsensitiveContains(text.abbreviated(home: home)) ?? false
    }
}

extension String {
    /// Shortens the home folder to ~, the way Terminal does.
    public func abbreviated(home: String) -> String {
        self == home ? "~" : hasPrefix(home + "/") ? "~" + dropFirst(home.count) : self
    }
}

public struct AppInfo: Hashable, Sendable {
    public var bundleID: String?
    public var version: String?
    public var kind: AppKind
    public var lastUsed: Date?

    public init(bundleID: String?, version: String?, kind: AppKind, lastUsed: Date?) {
        self.bundleID = bundleID
        self.version = version
        self.kind = kind
        self.lastUsed = lastUsed
    }
}
