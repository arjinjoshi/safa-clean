import Foundation

public enum RemovalError: Error, Equatable, LocalizedError {
    case missing
    case changed
    case throughLink
    case otherDisk
    case needsAdmin
    case needsFullAccess
    case nameTaken
    case locked
    case systemFile
    case swapped
    case system(Int32)

    public var errorDescription: String? {
        switch self {
        case .missing: "It was already gone."
        case .changed: "It changed after the scan. Scan again to see what’s there now."
        case .throughLink: "Its folder is a link to somewhere else, so it was left alone."
        case .otherDisk: "It contains another disk, so that part was left alone."
        case .needsAdmin: "It needs an administrator’s permission."
        case .needsFullAccess: "macOS keeps this folder private. Turn on Full Disk Access and try again."
        case .nameTaken: "Something with the same name is already in its original folder."
        case .locked: "It’s locked. To delete it, unlock it in Finder’s Get Info window first."
        case .systemFile: "macOS protects this, so it was left alone."
        case .swapped: "It couldn’t be confirmed that this is what went to the Trash. Another program may have changed it at the last moment. Look in the Trash in Finder, and use Put Back if something else is there."
        case .system(let code): "macOS reported: \(String(cString: strerror(code)))."
        }
    }

    init(errno code: Int32) {
        switch code {
        case ENOENT: self = .missing
        case ELOOP: self = .throughLink
        case EACCES, EPERM: self = .needsAdmin
        default: self = .system(code)
        }
    }
}

/// Deletes for good, without ever following a symbolic link.
///
/// This app may hold Full Disk Access, which makes it a target: another process could swap a
/// cache folder for a link to Messages between the scan and the click. So paths are opened
/// once with links refused at every level, compared with the file that was scanned, and
/// everything below is deleted relative to open folders instead of by path.
public enum SecureRemover {
    public struct Outcome: Sendable {
        public var freed: Int64 = 0
        /// The first thing that couldn't be deleted. The rest is still attempted.
        public var problem: RemovalError?
    }

    /// Confirms the path still names the scanned file, reached without links.
    public static func verify(_ path: String, identity: FileIdentity?) throws(RemovalError) {
        let parent = try openParent(of: path)
        defer { close(parent) }
        _ = try inspect((path as NSString).lastPathComponent, in: parent, identity: identity)
    }

    public static func remove(_ path: String, identity: FileIdentity?, contentsOnly: Bool = false) throws(RemovalError) -> Outcome {
        let parent = try openParent(of: path)
        defer { close(parent) }
        let name = (path as NSString).lastPathComponent
        let info = try inspect(name, in: parent, identity: identity)
        var outcome = Outcome()

        guard info.st_mode & S_IFMT == S_IFDIR else {
            guard unlinkat(parent, name, 0) == 0 else { throw RemovalError(errno: errno) }
            outcome.freed = size(info)
            return outcome
        }
        let folder = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { throw RemovalError(errno: errno) }
        defer { close(folder) }
        var opened = stat()
        guard fstat(folder, &opened) == 0, opened.st_ino == info.st_ino, opened.st_dev == info.st_dev else {
            throw .changed
        }
        empty(folder, device: info.st_dev, &outcome)
        if !contentsOnly, outcome.problem == nil, unlinkat(parent, name, AT_REMOVEDIR) != 0 {
            outcome.problem = RemovalError(errno: errno)
        }
        return outcome
    }

    /// Moves without following links, and without ever replacing an existing file.
    static func move(_ path: String, identity: FileIdentity?, to destination: String) throws(RemovalError) {
        let from = try openParent(of: path)
        defer { close(from) }
        let name = (path as NSString).lastPathComponent
        _ = try inspect(name, in: from, identity: identity)
        let to = try openFolder((destination as NSString).deletingLastPathComponent, creating: true)
        defer { close(to) }
        guard renameatx_np(from, name, to, (destination as NSString).lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? .nameTaken : RemovalError(errno: errno)
        }
    }

    struct Entry {
        let name: String
        let identity: FileIdentity
        let isFile: Bool
        let isFolder: Bool
        let isLocked: Bool
        let size: Int64
        /// What it takes up on the disk.
        let bytes: Int64
    }

    /// Lists a folder reached without links. A link in it is neither a file nor a folder.
    static func entries(of path: String) throws(RemovalError) -> [Entry] {
        let folder = try openFolder(path, creating: false)
        defer { close(folder) }
        return names(in: folder).compactMap { name in
            var info = stat()
            guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
            let type = info.st_mode & S_IFMT
            return Entry(
                name: name, identity: FileIdentity(device: info.st_dev, inode: info.st_ino), isFile: type == S_IFREG,
                isFolder: type == S_IFDIR, isLocked: info.st_flags & (systemFlags | UInt32(UF_IMMUTABLE)) != 0,
                size: Int64(info.st_size), bytes: Int64(info.st_blocks) * 512)
        }
    }

    /// Removes a folder that holds nothing, or only the settings file Finder leaves in it.
    static func removeIfEmpty(_ path: String) {
        guard let folder = try? openFolder(path, creating: false) else { return }
        defer { close(folder) }
        guard names(in: folder).allSatisfy({ $0 == ".DS_Store" }), let parent = try? openParent(of: path) else { return }
        defer { close(parent) }
        _ = unlinkat(folder, ".DS_Store", 0)
        // Fails if something was added in the meantime, which is what should happen.
        _ = unlinkat(parent, (path as NSString).lastPathComponent, AT_REMOVEDIR)
    }

    /// How macOS marks its own files. Apps can't set most of these.
    private static let systemFlags = UInt32(SF_RESTRICTED | SF_NOUNLINK | SF_IMMUTABLE | UF_DATAVAULT)

    private static func openParent(of path: String) throws(RemovalError) -> Int32 {
        try openFolder((path as NSString).deletingLastPathComponent, creating: false)
    }

    /// Opens a folder, refusing links anywhere in its path. Missing folders are created one
    /// at a time inside the open folder above, so a link can't redirect those either.
    private static func openFolder(_ path: String, creating: Bool) throws(RemovalError) -> Int32 {
        var fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        if fd < 0, errno == ENOENT, creating, path != "/" {
            let parent = try openFolder((path as NSString).deletingLastPathComponent, creating: true)
            defer { close(parent) }
            let name = (path as NSString).lastPathComponent
            guard mkdirat(parent, name, 0o755) == 0 || errno == EEXIST else { throw RemovalError(errno: errno) }
            fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        // Privacy protection answers EPERM. Ordinary file permissions answer EACCES.
        guard fd >= 0 else { throw errno == EPERM ? .needsFullAccess : RemovalError(errno: errno) }
        guard realPath(of: fd) == path else {
            close(fd)
            throw .changed
        }
        return fd
    }

    /// `SafetyPolicy` judges names, and disks that ignore letter case can open one folder by
    /// many names. So the name that was judged has to be the one the disk uses.
    private static func realPath(of fd: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) == 0 else { return nil }
        return buffer.withUnsafeBufferPointer { $0.baseAddress.map { String(cString: $0) } }
    }

    static func realName(of name: String, in parent: Int32) -> String? {
        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(ATTR_CMN_NAME)
        return text(capacity: 2048) { getattrlistat(parent, name, &wanted, $0, $1, UInt(FSOPT_NOFOLLOW)) }
    }

    /// Reads one text attribute. The answer is a length, then an offset and a size that say
    /// where the text is, then the text.
    static func text(capacity: Int, _ read: (UnsafeMutableRawPointer, Int) -> Int32) -> String? {
        var buffer = [UInt32](repeating: 0, count: capacity / 4)
        guard buffer.withUnsafeMutableBytes({ read($0.baseAddress!, capacity) }) == 0 else { return nil }
        let start = 4 + Int(buffer[1]), length = Int(buffer[2])
        guard start < capacity, start + length <= capacity, length > 1 else { return nil }
        return buffer.withUnsafeBytes { String(decoding: $0[start..<start + length].prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static func inspect(_ name: String, in parent: Int32, identity: FileIdentity?) throws(RemovalError) -> stat {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw RemovalError(errno: errno) }
        if let identity, identity != FileIdentity(device: info.st_dev, inode: info.st_ino) { throw .changed }
        guard realName(of: name, in: parent) == name else { throw .changed }
        if info.st_flags & systemFlags != 0 { throw .systemFile }
        if info.st_flags & UInt32(UF_IMMUTABLE) != 0 { throw .locked }
        return info
    }

    private static func empty(_ folder: Int32, device: dev_t, _ outcome: inout Outcome) {
        // Package managers mark some caches read-only. Restore write access on folders we own.
        var own = stat()
        if fstat(folder, &own) == 0, own.st_uid == getuid(), own.st_mode & S_IRWXU != S_IRWXU {
            _ = fchmod(folder, own.st_mode & 0o7777 | S_IRWXU)
        }
        for name in names(in: folder) {
            var info = stat()
            guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            guard info.st_mode & S_IFMT == S_IFDIR else {
                if unlinkat(folder, name, 0) == 0 {
                    outcome.freed += size(info)
                } else if errno != ENOENT {
                    outcome.problem = outcome.problem ?? RemovalError(errno: errno)
                }
                continue
            }
            guard info.st_dev == device else {
                outcome.problem = outcome.problem ?? .otherDisk
                continue
            }
            var child = openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if child < 0, errno == EACCES, info.st_uid == getuid(),
               fchmodat(folder, name, S_IRWXU, AT_SYMLINK_NOFOLLOW) == 0 {
                child = openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            guard child >= 0 else {
                outcome.problem = outcome.problem ?? RemovalError(errno: errno)
                continue
            }
            empty(child, device: device, &outcome)
            close(child)
            if unlinkat(folder, name, AT_REMOVEDIR) != 0, errno != ENOENT {
                outcome.problem = outcome.problem ?? RemovalError(errno: errno)
            }
        }
    }

    private static func names(in folder: Int32) -> [String] {
        let copy = dup(folder)
        guard copy >= 0, let stream = fdopendir(copy) else {
            if copy >= 0 { close(copy) }
            return []
        }
        defer { closedir(stream) }
        rewinddir(stream)
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    /// A file with other hard links frees nothing until the last one goes.
    private static func size(_ info: stat) -> Int64 {
        info.st_nlink > 1 && info.st_mode & S_IFMT != S_IFDIR ? 0 : Int64(info.st_blocks) * 512
    }
}

extension FileIdentity {
    /// Asks the disk where this file is now. Nil when it's gone.
    var currentPath: String? {
        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(ATTR_CMN_FULLPATH)
        return SecureRemover.text(capacity: 4 * Int(MAXPATHLEN)) { buffer, size in
            getattrlist("/.vol/\(device)/\(inode)", &wanted, buffer, size, UInt32(FSOPT_NOFOLLOW))
        }
    }
}
