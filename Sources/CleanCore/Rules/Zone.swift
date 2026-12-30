import Foundation

/// How a claimed folder or file should appear as an item.
public struct ClaimTemplate: Sendable, Equatable {
    public var category: CleanCategory
    public var group: String
    public var safety: Safety
    public var note: String
    /// Shown instead of the file name.
    public var name: String?
    public var contentsOnly = false
    /// Keep looking inside for caches that can be listed on their own.
    public var carvable = false
    public var ownerBundleID: String?
    public var mediaKind: MediaKind?
    public var appKind: AppKind?

    public init(_ category: CleanCategory, _ group: String, _ safety: Safety, _ note: String) {
        self.category = category
        self.group = group
        self.safety = safety
        self.note = note
    }

    func with(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }
}

/// What the scanner knows about the folder it is in.
struct Zone: Equatable {
    /// Index of the item that this folder's size counts towards, or -1.
    var claim: Int32 = -1
    /// Inside a claim, whether nested caches may still be listed separately.
    var carvable = false
    /// Large files and media here are the user's own and can be listed.
    var itemizes = false
    /// Apps here are listed.
    var findsApps = false
    /// Stored in iCloud Drive, Dropbox or similar.
    var cloud = false
    /// Every child of this folder is one item, described by this policy.
    var policy: ChildPolicy?
}

enum ChildPolicy: Equatable {
    case usersFolder
    case home
    case userLibrary
    case systemLibrary
    case caches
    case logs
    case trash
    case appSupport
    case containers
    case groupContainers
    case toolCache
    case cloudRoot
    case fixed(ClaimTemplate)
}

enum FolderDecision: Equatable {
    case skip
    case enter(Zone)
    case claim(ClaimTemplate)
}
