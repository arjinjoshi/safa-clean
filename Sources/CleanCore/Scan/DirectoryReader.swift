import Darwin

/// One directory entry, valid only inside the `read` callback.
struct RawEntry {
    enum Kind { case directory, file, symlink, other }

    var kind: Kind = .other
    var device: Int32 = 0
    var inode: UInt64 = 0
    var flags: UInt32 = 0
    var modified: Int = 0
    var linkCount: UInt32 = 1
    var allocatedBytes: Int64 = 0
    var isMountPoint = false
    var name: UnsafePointer<CChar>

    var nameString: String { String(cString: name) }
    /// The contents live only in iCloud (or another provider), not on this Mac.
    var isDataless: Bool { flags & UInt32(SF_DATALESS) != 0 }
}

/// Lists directories with `getattrlistbulk`, which returns names and sizes for many entries
/// per system call. That is several times faster than calling `stat` on each file.
final class DirectoryReader {
    private static let capacity = 256 * 1024
    private let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
    private var request: attrlist

    init() {
        request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
            | attrgroup_t(bitPattern: ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE)
            | attrgroup_t(bitPattern: ATTR_CMN_MODTIME | ATTR_CMN_FLAGS | ATTR_CMN_FILEID)
            | attrgroup_t(ATTR_CMN_ERROR)
        request.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS)
        request.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE)
    }

    deinit { buffer.deallocate() }

    /// Calls `body` for each entry. Returns 0, or the errno that stopped the listing.
    func read(fd: Int32, _ body: (RawEntry) -> Void) -> Int32 {
        while true {
            let count = getattrlistbulk(fd, &request, buffer, Self.capacity, 0)
            if count == 0 { return 0 }
            if count < 0 {
                if errno == EINTR { continue }
                return errno
            }
            var cursor = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let length = Int(cursor.loadUnaligned(as: UInt32.self))
                if let entry = Self.parse(cursor + 4) { body(entry) }
                cursor += length
            }
        }
    }

    /// Fields arrive in a fixed order, and only those named in the leading set are present.
    private static func parse(_ start: UnsafeRawPointer) -> RawEntry? {
        var field = start
        let returned = field.loadUnaligned(as: attribute_set_t.self)
        field += MemoryLayout<attribute_set_t>.size
        let common = returned.commonattr

        func has(_ bit: Int32) -> Bool { common & attrgroup_t(bitPattern: bit) != 0 }
        func take<T: BitwiseCopyable>(_ type: T.Type) -> T {
            defer { field += MemoryLayout<T>.size }
            return field.loadUnaligned(as: type)
        }

        if common & attrgroup_t(ATTR_CMN_ERROR) != 0, take(UInt32.self) != 0 { return nil }
        guard has(ATTR_CMN_NAME) else { return nil }
        let nameField = field
        let reference = take(attrreference_t.self)
        let name = (nameField + Int(reference.attr_dataoffset)).assumingMemoryBound(to: CChar.self)

        var entry = RawEntry(name: name)
        if has(ATTR_CMN_DEVID) { entry.device = take(dev_t.self) }
        if has(ATTR_CMN_OBJTYPE) {
            switch take(UInt32.self) {
            case 1: entry.kind = .file       // VREG
            case 2: entry.kind = .directory  // VDIR
            case 5: entry.kind = .symlink    // VLNK
            default: entry.kind = .other
            }
        }
        if has(ATTR_CMN_MODTIME) { entry.modified = take(timespec.self).tv_sec }
        if has(ATTR_CMN_FLAGS) { entry.flags = take(UInt32.self) }
        if has(ATTR_CMN_FILEID) { entry.inode = take(UInt64.self) }
        if returned.dirattr & attrgroup_t(ATTR_DIR_MOUNTSTATUS) != 0 {
            entry.isMountPoint = take(UInt32.self) & UInt32(DIR_MNTSTATUS_MNTPOINT) != 0
        }
        if returned.fileattr & attrgroup_t(ATTR_FILE_LINKCOUNT) != 0 {
            entry.linkCount = take(UInt32.self)
        }
        if returned.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 {
            entry.allocatedBytes = take(Int64.self)
        }
        return entry
    }
}
