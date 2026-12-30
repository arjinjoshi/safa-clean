import CoreServices
import Foundation

public enum AppCatalog {
    /// Reads the apps in the usual places. Quick, because it never looks inside an app.
    public static func installed(
        home: String, isRegistered: @escaping @Sendable (String) -> Bool = { _ in false }
    ) -> InstalledApps {
        var names: [String: String] = [:]
        for folder in ["/Applications", home + "/Applications", "/System/Applications", "/System/Library/CoreServices"] {
            for app in apps(in: folder, depth: 2) {
                guard let info = infoPlist(app), let id = info["CFBundleIdentifier"] as? String else { continue }
                names[id] = displayName(app, info)
            }
        }
        return InstalledApps(namesByID: names, isRegistered: isRegistered)
    }

    private static func apps(in folder: String, depth: Int) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.flatMap { name -> [String] in
            let path = folder + "/" + name
            if name.hasSuffix(".app") { return [path] }
            return depth > 0 && !name.contains(".") || name.hasSuffix(".localized") ? apps(in: path, depth: depth - 1) : []
        }
    }

    /// Fills in the name, version, kind and last-opened date of a scanned app.
    static func describe(_ item: CleanItem) -> CleanItem {
        var item = item
        let info = item.path.hasSuffix(".app") ? infoPlist(item.path) ?? [:] : [:]
        let id = info["CFBundleIdentifier"] as? String
        let kind = item.app?.kind == .game ? .game : kind(id: id, info: info)
        item.app = AppInfo(
            bundleID: id, version: info["CFBundleShortVersionString"] as? String, kind: kind,
            lastUsed: lastUsed(item.path))
        item.ownerBundleID = id
        if item.path.hasSuffix(".app") { item.name = displayName(item.path, info) }
        item.group = switch kind {
        case .macApp: "Mac apps"
        case .webApp: "Web apps"
        case .game: "Games"
        }
        return item
    }

    static func kind(id: String?, info: [String: Any]) -> AppKind {
        let webPrefixes = [
            "com.google.chrome.app.", "com.brave.browser.app.", "com.microsoft.edgemac.app.",
            "com.vivaldi.vivaldi.app.", "org.chromium.chromium.app.", "com.apple.safari.webapp.",
        ]
        if info["CrAppModeShortcutID"] != nil { return .webApp }
        if let id = id?.lowercased(), webPrefixes.contains(where: id.hasPrefix) { return .webApp }
        let category = (info["LSApplicationCategoryType"] as? String ?? "").lowercased()
        return category.hasSuffix("games") ? .game : .macApp
    }

    private static func infoPlist(_ app: String) -> [String: Any]? {
        if let info = plist(app + "/Contents/Info.plist") { return info }
        // iPhone and iPad apps keep the real app inside a wrapper.
        let wrapper = app + "/Wrapper"
        let inner = (try? FileManager.default.contentsOfDirectory(atPath: wrapper))?.first { $0.hasSuffix(".app") }
        return inner.flatMap { plist(wrapper + "/" + $0 + "/Info.plist") }
    }

    private static func plist(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    private static func displayName(_ path: String, _ info: [String: Any]) -> String {
        let file = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return file.isEmpty ? info["CFBundleName"] as? String ?? path : file
    }

    private static func lastUsed(_ path: String) -> Date? {
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }
}

/// Finds the files an app keeps outside its own bundle.
public struct RelatedFiles: Sendable {
    private let home: String
    private let policy: SafetyPolicy
    private let copies: @Sendable (String) -> [String]

    /// - Parameter copies: Asks the system for every app with a bundle ID.
    public init(home: String, policy: SafetyPolicy, copies: @escaping @Sendable (String) -> [String] = { _ in [] }) {
        self.home = home
        self.policy = policy
        self.copies = copies
    }

    /// Another app that uses the same files. Folders are named after an app's bundle ID or its
    /// name, and an app chooses both itself, so one app's name can be the other's ID.
    public func sharesFiles(_ app: CleanItem, with others: [CleanItem], removing: Set<String>) -> String? {
        let names = Self.folderNames(app)
        let known = names.flatMap(copies)
        let same = others.filter { !names.isDisjoint(with: Self.folderNames($0)) }
        return (known + same.map(\.path)).first { path in
            path != app.path && !removing.contains(path) && access(path, F_OK) == 0
                && !path.hasPrefix("/Volumes/") && !PathTools.names(path).contains(".Trash")
        }
    }

    private static func folderNames(_ app: CleanItem) -> Set<String> {
        Set([app.app?.bundleID, app.name].compactMap { $0 }.map(SafetyPolicy.fold))
    }

    /// Whether folders with this app's name are its own. "Google" belongs to Chrome, and a
    /// bundle ID belongs to the app that has it, whatever another app calls itself.
    private static func ownsItsName(_ app: CleanItem, id: String) -> Bool {
        let name = SafetyPolicy.fold(app.name), id = SafetyPolicy.fold(id)
        guard app.name.count >= 3, !name.utf8.contains(UInt8(ascii: "/")), !name.hasPrefix(".") else { return false }
        if let owner = knownOwners[name] { return owner == id }
        return name == id || InstalledApps.bundleID(from: app.name) == nil
    }

    private static let knownOwners = Dictionary(
        RuleBook.cacheOwners.map { (SafetyPolicy.fold($0.key), SafetyPolicy.fold($0.value)) },
        uniquingKeysWith: { first, _ in first })

    /// Matches the exact bundle ID, or the exact app name where apps use that. Similar names
    /// are left out, because folders like "Google" are shared by several apps.
    public func find(for app: CleanItem) -> [CleanItem] {
        guard let id = app.app?.bundleID, InstalledApps.bundleID(from: id) != nil || id.contains("."),
              !id.utf8.contains(UInt8(ascii: "/")), !id.hasPrefix(".") else { return [] }
        let library = home + "/Library/"
        var candidates = [
            "Application Support/\(id)", "Caches/\(id)", "Containers/\(id)", "HTTPStorages/\(id)",
            "WebKit/\(id)", "Logs/\(id)", "Application Scripts/\(id)", "Preferences/\(id).plist",
            "Saved Application State/\(id).savedState", "LaunchAgents/\(id).plist",
        ]
        if Self.ownsItsName(app, id: id) {
            candidates += ["Application Support/\(app.name)", "Caches/\(app.name)", "Logs/\(app.name)"]
        }
        return candidates.compactMap { relative in
            var path = library + relative
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else { return nil }
            // The folder may be spelled with other capitals than the app uses.
            guard let name = SecureRemover.realName(of: path, in: AT_FDCWD) else { return nil }
            path = (path as NSString).deletingLastPathComponent + "/" + name
            guard policy.refusal(for: path) == nil else { return nil }
            let size = SizeMeter.measure(path)
            return CleanItem(
                path: path, category: .leftovers, group: "Support files", safety: .review,
                note: "Belongs to \(app.name).", bytes: size.bytes, fileCount: size.files,
                isDirectory: info.st_mode & S_IFMT == S_IFDIR,
                identity: FileIdentity(device: info.st_dev, inode: info.st_ino), ownerBundleID: id)
        }
        .sorted { $0.bytes > $1.bytes }
    }
}
