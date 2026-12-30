import CleanCore
import Foundation

// Prints totals from a read-only scan. Pass --top to also list the largest items, or --check
// to ask the safety checks about every item. Nothing is ever deleted.
let home = NSHomeDirectory()
let access = FullDiskAccess.isGranted(home: home)
let rules = RuleBook(
    home: home, roots: RuleBook.systemRoots(), apps: AppCatalog.installed(home: home), fullAccess: access)
let result = try await DiskScanner(rules: rules).scan()

func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

print("Full Disk Access: \(access ? "yes" : "no")")
print("\(result.fileCount) files, \(size(result.scannedBytes)), \(String(format: "%.1f", result.duration)) s, \(result.unreadable.count) unreadable folders")
for category in CleanCategory.allCases {
    let items = result.items(in: category)
    let safe = items.filter { $0.safety == .safe }.reduce(Int64(0)) { $0 + $1.bytes }
    print("\(category.rawValue): \(items.count) items, \(size(items.reduce(0) { $0 + $1.bytes })), safe \(size(safe))")
    guard CommandLine.arguments.contains("--top") else { continue }
    for item in items.prefix(8) { print("    \(size(item.bytes))  [\(item.safety)] \(item.name) (\(item.group))") }
}

if CommandLine.arguments.contains("--check") {
    let policy = SafetyPolicy(home: home)
    let cleanup = CleanupService(policy: policy)
    let offered = result.items.filter { $0.safety != .protected }
    let refused = offered.filter { !cleanup.canDelete($0) }
    let skipsTrash = offered.filter { cleanup.mode(for: $0) == .permanent }
    let mislabelled = offered.filter { $0.safety == .safe && !$0.needsAdmin && !policy.rebuildsItself($0.path) }
    var stopped: [String: Int] = [:]
    for item in offered where cleanup.canDelete(item) {
        do { try SecureRemover.verify(item.path, identity: item.identity) } catch {
            stopped[error.localizedDescription, default: 0] += 1
        }
    }
    print("\nOffered: \(offered.count). View-only: \(result.items.count - offered.count).")
    print("Deleted without the Trash: \(skipsTrash.count). Called safe in the wrong place: \(mislabelled.count).")
    print("Refused by location: \(refused.count). Refused by looking at the file: \(stopped)")
    for item in (refused + mislabelled).prefix(20) { print("    [\(item.safety)] \(item.path)") }
}
