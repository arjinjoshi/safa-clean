import Foundation
import os

/// A file or folder the user never wants deleted.
public struct KeptFile: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public fileprivate(set) var path: String
    /// The file's number on the disk, which stays the same when it's renamed or moved.
    fileprivate var number: UInt64?

    public var name: String { (path as NSString).lastPathComponent }
}

/// The user's Never Delete list.
///
/// Protects each file, everything inside it, and every folder that contains it. A file stays
/// protected after it's renamed, moved, or replaced by an editor that saves a new copy. If
/// the list can't be read, nothing may be deleted until the user resets it: losing it
/// quietly would be worse.
public final class KeepList: Sendable {
    private struct Place { let path: String; let name: String }
    private struct State {
        var files: [KeptFile] = []
        /// Where the files are now, in lowercase.
        var places: [Place] = []
        var unreadable = false
    }

    private let file: URL
    private let disk: Int32?
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(folder: URL, home: String) {
        file = folder.appendingPathComponent("never-delete.json")
        disk = FileIdentity(path: home)?.device
        state.withLock { state in
            guard access(file.path, F_OK) == 0 else { return }
            do {
                state.files = try JSONDecoder().decode([KeptFile].self, from: Data(contentsOf: file))
            } catch {
                state.unreadable = true
            }
        }
        refresh()
    }

    public var files: [KeptFile] { state.withLock { $0.files } }
    public var isUnreadable: Bool { state.withLock { $0.unreadable } }

    public func add(_ urls: [URL]) throws {
        try change { files in
            for url in urls {
                var info = stat()
                guard stat(url.path, &info) == 0 else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]) }
                // Only this disk's numbers are looked up again, so only those are kept.
                let path = Self.path(of: info.st_ino, on: info.st_dev) ?? url.resolvingSymlinksInPath().path
                guard !files.contains(where: { SafetyPolicy.fold($0.path) == SafetyPolicy.fold(path) }) else { continue }
                files.append(KeptFile(id: UUID(), path: path, number: info.st_dev == disk ? info.st_ino : nil))
            }
        }
    }

    public func remove(_ id: KeptFile.ID) throws { try change { $0.removeAll { $0.id == id } } }

    /// Starts an empty list in place of one that can't be read.
    public func reset() throws {
        try state.withLock { state in
            try save([])
            state = State()
        }
    }

    /// Finds the files again, in case any were moved.
    public func refresh() {
        state.withLock { state in
            guard !state.unreadable else { return }
            let before = state.files
            locate(&state)
            if state.files != before { try? save(state.files) }
        }
    }

    /// Returns the reason a path has to stay, or nil.
    public func refusal(for path: String) -> SafetyPolicy.Refusal? {
        state.withLock { state in
            if state.unreadable {
                return .init(reason: "Your Never Delete list can’t be read, so nothing will be deleted. Open Never Delete to fix this.")
            }
            guard !state.places.isEmpty else { return nil }
            let path = SafetyPolicy.fold(path)
            for place in state.places {
                if path == place.path { return .init(reason: "It’s on your Never Delete list.") }
                if PathTools.isInside(path, place.path) {
                    return .init(reason: "It’s in “\(place.name)”, which is on your Never Delete list.")
                }
                if PathTools.isInside(place.path, path) {
                    return .init(reason: "It contains “\(place.name)”, which is on your Never Delete list.")
                }
            }
            return nil
        }
    }

    // MARK: - Private

    /// Saves before anything changes in memory, so the list on screen is always the real one.
    private func change(_ body: @Sendable (inout [KeptFile]) throws -> Void) throws {
        try state.withLock { state in
            guard !state.unreadable else { throw CocoaError(.fileReadCorruptFile) }
            var new = state
            try body(&new.files)
            locate(&new)
            try save(new.files)
            state = new
        }
    }

    private func locate(_ state: inout State) {
        state.places = []
        for index in state.files.indices {
            let known = state.files[index].path
            let there = FileIdentity(path: known)
            var moved: String?
            if let disk, let number = state.files[index].number, there != FileIdentity(device: disk, inode: number) {
                moved = Self.path(of: number, on: disk)
            }
            if let moved, there == nil {
                state.files[index].path = moved
            } else if moved == nil, let there, there.device == disk {
                state.files[index].number = there.inode
            }
            // When something new took the old name, both are kept.
            for path in Set([state.files[index].path, moved].compactMap { $0 }) {
                state.places.append(Place(path: SafetyPolicy.fold(path), name: (path as NSString).lastPathComponent))
            }
        }
    }

    /// Asks the disk where the file with this number is.
    static func path(of number: UInt64, on disk: Int32) -> String? {
        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(ATTR_CMN_FULLPATH)
        return SecureRemover.text(capacity: 4 * Int(MAXPATHLEN)) { buffer, size in
            getattrlist("/.vol/\(disk)/\(number)", &wanted, buffer, size, UInt32(FSOPT_NOFOLLOW))
        }
    }

    private func save(_ files: [KeptFile]) throws {
        let manager = FileManager.default
        try manager.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(files).write(to: file, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
