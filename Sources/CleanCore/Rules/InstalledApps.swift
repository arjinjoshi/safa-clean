import Foundation

/// The apps on this Mac, used to name caches and to spot files left by apps that are gone.
public struct InstalledApps: Sendable {
    private let namesByID: [String: String]
    private let vendors: Set<String>
    private let isRegistered: @Sendable (String) -> Bool

    /// - Parameter isRegistered: Asks the system whether an app with this bundle ID exists
    ///   anywhere, so apps outside the Applications folder still count as installed.
    public init(namesByID: [String: String], isRegistered: @escaping @Sendable (String) -> Bool = { _ in false }) {
        self.namesByID = Dictionary(
            namesByID.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        self.vendors = Set(namesByID.keys.compactMap { Self.vendor(of: $0.lowercased()) })
        self.isRegistered = isRegistered
    }

    public func name(for bundleID: String) -> String? {
        let id = bundleID.lowercased()
        if let name = namesByID[id] { return name }
        // "com.example.app.helper" belongs to "com.example.app".
        var parts = id.split(separator: ".")
        while parts.count > 3 {
            parts.removeLast()
            if let name = namesByID[parts.joined(separator: ".")] { return name }
        }
        return nil
    }

    /// True only when the folder is named after a bundle ID, and neither that app nor any
    /// other app from the same developer is installed. When unsure this answers false: a
    /// missed leftover costs disk space, while a wrong one costs someone their data.
    public func looksAbandoned(_ folderName: String) -> Bool {
        guard let id = Self.bundleID(from: folderName) else { return false }
        if id.hasPrefix("com.apple.") || id.hasPrefix("systemgroup.") { return false }
        guard let vendor = Self.vendor(of: id), !vendors.contains(vendor) else { return false }
        return name(for: id) == nil && !isRegistered(id)
    }

    static func vendor(of id: String) -> String? {
        let parts = id.split(separator: ".")
        return parts.count >= 2 ? parts[0] + "." + parts[1] : nil
    }

    private static let topLevel: Set<String> = [
        "com", "org", "net", "io", "co", "app", "dev", "me", "ai", "us", "uk", "de", "fr", "jp",
        "cn", "ru", "in", "np", "ch", "nl", "se", "tv", "info", "edu", "gg", "so", "sh", "xyz", "tech",
    ]

    /// Accepts "com.vendor.app" and "TEAMID1234.com.vendor.app". Needs at least three parts.
    static func bundleID(from name: String) -> String? {
        var parts = name.split(separator: ".", omittingEmptySubsequences: false).map { $0.lowercased() }
        if let first = parts.first, first.count == 10, !topLevel.contains(first) { parts.removeFirst() }
        guard parts.count >= 3, topLevel.contains(parts[0]) else { return nil }
        guard parts.allSatisfy({ part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        }) else { return nil }
        return parts.joined(separator: ".")
    }
}
