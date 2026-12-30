import Foundation

enum FileTypes {
    static let video: Set<String> = [
        "mp4", "mov", "m4v", "avi", "mkv", "webm", "wmv", "flv", "mpg", "mpeg", "mts", "m2ts",
        "mxf", "3gp", "vob", "ogv", "braw", "r3d", "insv",
    ]
    static let photo: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "webp", "bmp", "psd", "psb",
        "raw", "dng", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf", "avif", "jxl", "exr",
    ]
    static let audio: Set<String> = [
        "mp3", "wav", "aif", "aiff", "m4a", "flac", "aac", "ogg", "opus", "wma", "caf", "alac",
    ]
    static let code: Set<String> = ["dylib", "so", "a", "o", "node", "jar", "wasm", "dll"]
    static let installer: Set<String> = ["dmg", "pkg", "mpkg", "xip", "iso", "ipsw", "ipa", "apk", "exe", "msi"]
    static let archive: Set<String> = ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst", "tbz"]

    /// Folders that Finder shows as a single document. Deleting part of one corrupts it.
    static let packages: [String: ClaimTemplate] = {
        let library = "Managed by its app. Open the app to delete things from it."
        let project = "One project, including the media stored inside it."
        let machine = "A virtual machine and everything on its disk."
        func media(_ safety: Safety, _ note: String) -> ClaimTemplate {
            ClaimTemplate(.media, "Libraries and projects", safety, note).with { $0.mediaKind = .library }
        }
        func large(_ note: String) -> ClaimTemplate { ClaimTemplate(.largeFiles, "Virtual machines and disks", .review, note) }
        return [
            "photoslibrary": media(.protected, library), "musiclibrary": media(.protected, library),
            "tvlibrary": media(.protected, library), "aplibrary": media(.protected, library),
            "imovielibrary": media(.review, project), "fcpbundle": media(.review, project),
            "logicx": media(.review, project), "band": media(.review, project),
            "theater": media(.protected, library),
            "vmwarevm": large(machine), "pvm": large(machine), "utm": large(machine),
            "vbox": large(machine), "sparsebundle": large("A disk image and everything stored on it."),
        ]
    }()

    static func fileExtension(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return name[name.index(after: dot)...].lowercased()
    }
}
