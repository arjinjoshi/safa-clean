import Foundation

public struct DiskSpace: Sendable, Equatable {
    public let total: Int64
    public let free: Int64
    public var used: Int64 { max(0, total - free) }

    public init(total: Int64, free: Int64) {
        self.total = total
        self.free = free
    }

    public static func current(for path: String = "/System/Volumes/Data") -> DiskSpace? {
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacity else { return nil }
        return DiskSpace(total: Int64(total), free: Int64(free))
    }
}

public enum FullDiskAccess {
    /// macOS has no call that answers this, so try to open files that need it. The attempt
    /// also makes the app show up in the Full Disk Access list in System Settings.
    public static func isGranted(home: String) -> Bool {
        let database = home + "/Library/Application Support/com.apple.TCC/TCC.db"
        let fd = open(database, O_RDONLY | O_CLOEXEC)
        if fd >= 0 {
            close(fd)
            return true
        }
        guard let folder = opendir(home + "/Library/Safari") else { return false }
        closedir(folder)
        return true
    }

    public static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!
}

public enum ProcessLimits {
    /// Mac apps start with 256 open files, and deep folders need one each while deleting.
    public static func raiseOpenFiles() {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return }
        limit.rlim_cur = min(limit.rlim_max, 10_240)
        _ = setrlimit(RLIMIT_NOFILE, &limit)
    }
}
