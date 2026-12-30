import Foundation

public struct ScanProgress: Sendable {
    public var files: Int
    public var bytes: Int64
    public var currentPath: String

    public init(files: Int = 0, bytes: Int64 = 0, currentPath: String = "") {
        self.files = files
        self.bytes = bytes
        self.currentPath = currentPath
    }
}

public struct ScanResult: Sendable {
    /// Every item, largest first.
    public private(set) var items: [CleanItem]
    public private(set) var folders: FolderIndex
    public let scannedBytes: Int64
    public let fileCount: Int
    /// Folders macOS would not let the scan open.
    public let unreadable: [String]
    public let duration: TimeInterval
    public let finishedAt: Date

    public init(
        items: [CleanItem], folders: FolderIndex, scannedBytes: Int64, fileCount: Int,
        unreadable: [String], duration: TimeInterval, finishedAt: Date = .now
    ) {
        self.items = items.sorted(by: Self.largestFirst)
        self.folders = folders
        self.scannedBytes = scannedBytes
        self.fileCount = fileCount
        self.unreadable = unreadable
        self.duration = duration
        self.finishedAt = finishedAt
    }

    public func items(in category: CleanCategory) -> [CleanItem] {
        items.filter { $0.category == category }
    }

    /// Drops what was deleted, and anything that lived inside it. Returns the items that went.
    @discardableResult
    public mutating func remove(_ deleted: [CleanItem]) -> [CleanItem] {
        let gone = Set(deleted.map(\.path))
        guard !gone.isEmpty else { return [] }
        for item in deleted {
            // A folder's own total includes caches that are listed separately.
            let bytes = item.contentsOnly ? item.bytes : folders.bytes(at: item.path) ?? item.bytes
            folders.subtract(bytes, at: item.path, removed: !item.contentsOnly)
        }
        let dropped = items.filter { gone.contains($0.path) || PathTools.hasAncestor($0.path, in: gone) }
        let paths = Set(dropped.map(\.path))
        items.removeAll { paths.contains($0.path) }
        return dropped
    }

    /// Replaces what's listed in the Trash, without a new scan.
    public mutating func setTrash(_ trash: [CleanItem], folder: String) {
        let change = trash.reduce(0) { $0 + $1.bytes } - items(in: .trash).reduce(0) { $0 + $1.bytes }
        items.removeAll { $0.category == .trash }
        items = (items + trash).sorted(by: Self.largestFirst)
        folders.add(change, at: folder)
    }

    /// Adds something that was put back, along with the items to list for it.
    public mutating func restore(_ path: String, bytes: Int64, isDirectory: Bool, listing listed: [CleanItem]) {
        folders.add(bytes, at: (path as NSString).deletingLastPathComponent)
        if isDirectory { folders.insert(path, bytes: bytes) }
        let paths = Set(listed.map(\.path))
        items.removeAll { paths.contains($0.path) }
        items = (items + listed).sorted(by: Self.largestFirst)
    }

    /// Follows a file to another folder, without a new scan.
    public mutating func move(_ path: String, to newPath: String, bytes: Int64) {
        let folder = (newPath as NSString).deletingLastPathComponent
        folders.add(-bytes, at: (path as NSString).deletingLastPathComponent)
        if folders.bytes(at: folder) == nil { folders.insert(folder, bytes: 0) }
        folders.add(bytes, at: folder)
        for index in items.indices where items[index].path == path { items[index].path = newPath }
    }

    static func largestFirst(_ a: CleanItem, _ b: CleanItem) -> Bool {
        a.bytes != b.bytes ? a.bytes > b.bytes : a.path < b.path
    }
}

/// Folder sizes for the drill-down view. Folders below a size floor are left out.
public struct FolderIndex: Sendable {
    public struct Folder: Identifiable, Hashable, Sendable {
        public var id: String { path }
        public let path: String
        public let name: String
        public let bytes: Int64
    }

    static let smallestShown: Int64 = 1024 * 1024
    private var bytesByPath: [String: Int64]
    private var childrenByPath: [String: [String]]

    public init(bytesByPath: [String: Int64] = [:], childrenByPath: [String: [String]] = [:]) {
        self.bytesByPath = bytesByPath
        self.childrenByPath = childrenByPath
    }

    public func bytes(at path: String) -> Int64? { bytesByPath[path] }

    public func children(of path: String) -> [Folder] {
        (childrenByPath[path] ?? []).compactMap { child in
            bytesByPath[child].map {
                Folder(path: child, name: (child as NSString).lastPathComponent, bytes: $0)
            }
        }
        .filter { $0.bytes >= Self.smallestShown }
        .sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.path < $1.path }
    }

    mutating func subtract(_ bytes: Int64, at path: String, removed: Bool) {
        if removed { bytesByPath[path] = nil }
        adjust(from: removed ? (path as NSString).deletingLastPathComponent : path, by: -bytes)
    }

    mutating func add(_ bytes: Int64, at folder: String) { adjust(from: folder, by: bytes) }

    mutating func insert(_ path: String, bytes: Int64) {
        bytesByPath[path] = bytes
        let parent = (path as NSString).deletingLastPathComponent
        if childrenByPath[parent]?.contains(path) != true { childrenByPath[parent, default: []].append(path) }
    }

    /// Changes a folder's size, and the size of everything above it.
    private mutating func adjust(from path: String, by change: Int64) {
        var current = path
        while !current.isEmpty {
            if let old = bytesByPath[current] { bytesByPath[current] = max(0, old + change) }
            if current == "/" { break }
            current = (current as NSString).deletingLastPathComponent
        }
    }
}

/// Splits and compares paths byte by byte. Swift treats "/" and a combining mark after it as
/// one character, so ordinary string functions can miss where a folder ends.
public enum PathTools {
    private static let slash = UInt8(ascii: "/")

    /// True when any strict ancestor of `path` is in `set`.
    public static func hasAncestor(_ path: String, in set: Set<String>) -> Bool {
        let bytes = path.utf8
        var end = bytes.endIndex
        while let next = bytes[..<end].lastIndex(of: slash), next > bytes.startIndex {
            if set.contains(String(path[..<next])) { return true }
            end = next
        }
        return false
    }

    public static func isInside(_ path: String, _ folder: String) -> Bool {
        let path = path.utf8, folder = folder.utf8
        if folder.elementsEqual([slash]) { return path.first == slash && path.count > 1 }
        guard path.count > folder.count, path.starts(with: folder) else { return false }
        return path[path.index(path.startIndex, offsetBy: folder.count)] == slash
    }

    /// The names between the slashes, including empty ones.
    static func names(_ path: String) -> [String] {
        path.utf8.split(separator: slash, omittingEmptySubsequences: false).map { String(Substring($0)) }
    }

    /// The names below a folder that is known to contain `path`.
    static func names(_ path: String, below folder: String) -> [String] {
        names(String(Substring(path.utf8.dropFirst(folder.utf8.count + 1))))
    }
}
