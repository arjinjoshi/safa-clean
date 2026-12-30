import Foundation

/// A file directly in the folder being organized.
public struct LooseFile: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let bytes: Int64
    public let identity: FileIdentity
    public var name: String { (path as NSString).lastPathComponent }
}

public struct OrganizeGroup: Identifiable, Sendable {
    public let id: Int
    public var folderName: String
    public var files: [LooseFile]
}

/// What Organize suggests for a folder. Making one never changes anything.
public struct OrganizePlan: Sendable {
    public struct Staying: Identifiable, Sendable {
        public var id: String { name }
        public let name: String
        public let reason: String
    }

    public let folder: String
    public var groups: [OrganizeGroup]
    public let staying: [Staying]
    let folders: Set<String>

    /// Whether a folder with this name is already there.
    public func hasFolder(named name: String) -> Bool { folders.contains(SafetyPolicy.fold(name)) }
}

public struct OrganizeReport: Sendable {
    public struct Moved: Sendable {
        public let from: String
        public let to: String
        public let bytes: Int64
    }

    public struct Failure: Identifiable, Sendable {
        public var id: String { name }
        public let name: String
        public let reason: String
    }

    public var moved: [Moved] = []
    public var failures: [Failure] = []
}

/// One use of Organize, saved so it can be undone later.
public struct OrganizeRun: Codable, Identifiable, Sendable {
    struct Move: Codable, Sendable {
        let name: String
        let group: String
        let bytes: Int64
        let identity: FileIdentity
    }

    public let id: UUID
    public let date: Date
    public let folder: String
    /// Folders that weren't there before.
    let created: [String]
    var moves: [Move]

    public var fileCount: Int { moves.count }
    public var folderCount: Int { Set(moves.map(\.group)).count }
}

/// Moves related files into folders of their own.
///
/// It only takes loose files, one level deep, from folders the user keeps ordinary files in. Like
/// deleting, it never follows a link, never replaces a file, and checks each file again right
/// before it moves. The list for undoing is saved first, so a crash halfway can still be undone.
public actor Organizer {
    public enum Grouping: String, CaseIterable, Sendable { case related, kind }

    private static let runsKept = 50
    private let home: String
    private let policy: SafetyPolicy
    private let keep: KeepList
    private let file: URL
    private let ownNames: [String]

    /// - Parameter ownNames: Names of the user, which shouldn't count as a topic.
    public init(home: String, policy: SafetyPolicy, keep: KeepList, support: URL, ownNames: [String] = []) {
        self.home = home
        self.policy = policy
        self.keep = keep
        self.file = support.appendingPathComponent("organized.json")
        self.ownNames = ownNames + [(home as NSString).lastPathComponent]
    }

    // MARK: - Planning

    public func plan(for folder: String, by grouping: Grouping) throws -> OrganizePlan {
        let entries = try entries(of: folder)
        let names = Set(entries.map(\.name))
        var files: [LooseFile] = [], staying: [OrganizePlan.Staying] = []
        for entry in entries.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        where entry.isFile && !entry.name.hasPrefix(".") {
            let path = folder + "/" + entry.name
            if let reason = reasonToStay(entry, path: path, names: names) {
                staying.append(.init(name: entry.name, reason: reason))
            } else {
                files.append(LooseFile(path: path, bytes: entry.bytes, identity: entry.identity))
            }
        }

        let folders = entries.filter { $0.isFolder && !$0.name.hasPrefix(".") }.map(\.name)
        let usable = folders.filter { refusal(for: folder + "/" + $0) == nil }
        let found = FileGrouping(
            existingFolders: usable, taken: names.subtracting(usable).sorted(), ignoring: ownNames,
            folderName: (folder as NSString).lastPathComponent
        ).groups(files.map(\.name), by: grouping)

        let grouped = Set(found.flatMap(\.members))
        staying += files.indices.filter { !grouped.contains($0) }.map {
            .init(name: files[$0].name, reason: "Nothing else here goes with it.")
        }
        var groups: [OrganizeGroup] = []
        for (id, group) in found.enumerated() {
            var going: [LooseFile] = []
            for file in group.members.map({ files[$0] }) {
                if access(folder + "/" + group.folderName + "/" + file.name, F_OK) == 0 {
                    staying.append(.init(name: file.name, reason: Self.nameTaken(in: group.folderName)))
                } else {
                    going.append(file)
                }
            }
            if !going.isEmpty { groups.append(OrganizeGroup(id: id, folderName: group.folderName, files: going)) }
        }
        return OrganizePlan(
            folder: folder, groups: groups,
            staying: staying.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
            folders: Set(folders.map(SafetyPolicy.fold)))
    }

    private static func nameTaken(in folder: String) -> String { "“\(folder)” already has a file with this name." }

    /// Why a folder can't be organized, or nil.
    public nonisolated func refusal(for folder: String) -> SafetyPolicy.Refusal? {
        if let refusal = policy.organizingRefusal(for: folder) { return refusal }
        let project = SafetyPolicy.Refusal(reason: "This folder belongs to a project, and moving its files could break it.")
        if !policy.isStandardFolder(folder),
           let names = try? FileManager.default.contentsOfDirectory(atPath: folder), names.contains(where: Self.marksProject) {
            return project
        }
        var parent = folder
        while PathTools.isInside(parent, home) {
            if [".git", ".hg", ".svn"].contains(where: { access(parent + "/" + $0, F_OK) == 0 }) { return project }
            if (try? URL(fileURLWithPath: parent).resourceValues(forKeys: [.isPackageKey]))?.isPackage == true {
                return .init(reason: "This folder is really a single document, so its files stay where they are.")
            }
            parent = (parent as NSString).deletingLastPathComponent
        }
        return nil
    }

    private func entries(of folder: String) throws -> [SecureRemover.Entry] {
        if let refusal = refusal(for: folder) { throw refusal }
        return try SecureRemover.entries(of: folder)
    }

    private func reasonToStay(_ entry: SecureRemover.Entry, path: String, names: Set<String>) -> String? {
        let ext = FileTypes.fileExtension(entry.name)
        let unfinished: Set = ["crdownload", "part", "partial", "download", "opdownload"]
        if unfinished.contains(ext) || names.contains(entry.name + ".part") { return "It’s still downloading." }
        if entry.isLocked { return "It’s locked in Finder." }
        if ext == "key", entry.size < 10_000 { return "It looks like a private key, not a Keynote presentation." }
        guard FileKind(name: entry.name) != nil else { return "Organize doesn’t sort this kind of file." }
        return refusal(forFile: path)
    }

    private func refusal(forFile path: String) -> String? { (keep.refusal(for: path) ?? policy.refusal(for: path))?.reason }

    /// Files that only make sense next to the others in their folder.
    private static func marksProject(_ name: String) -> Bool {
        let names: Set = [
            "package.json", "package.swift", "cargo.toml", "go.mod", "pyproject.toml", "requirements.txt", "pom.xml", "build.gradle",
            "makefile", "cmakelists.txt", "gemfile", "composer.json", "node_modules", "index.html",
        ]
        let extensions: Set = [
            "xcodeproj", "xcworkspace", "sln", "prproj", "aep", "drp", "veg", "kdenlive", "blend", "c4d", "als", "flp", "ptx", "rpp",
            "sesx", "indd", "tex",
        ]
        return names.contains(name.lowercased()) || extensions.contains(FileTypes.fileExtension(name))
    }

    // MARK: - Moving

    public func move(_ groups: [OrganizeGroup], in folder: String) throws -> OrganizeReport {
        var report = OrganizeReport()
        let entries = try entries(of: folder)
        keep.refresh()

        var moves: [OrganizeRun.Move] = []
        for group in groups {
            let typed = group.folderName.trimmingCharacters(in: .whitespacesAndNewlines)
            let there = entries.first { SafetyPolicy.fold($0.name) == SafetyPolicy.fold(typed) }
            let name = there?.name ?? typed
            let problem = problem(withFolder: name, in: folder, isFile: there.map { !$0.isFolder } ?? false)
            for file in group.files {
                if let reason = problem ?? refusal(forFile: folder + "/" + file.name) {
                    report.failures.append(.init(name: file.name, reason: reason))
                } else {
                    moves.append(.init(name: file.name, group: name, bytes: file.bytes, identity: file.identity))
                }
            }
        }
        guard !moves.isEmpty else { return report }

        let before = Set(entries.map(\.name))
        var run = OrganizeRun(
            id: UUID(), date: .now, folder: folder, created: Set(moves.map(\.group)).subtracting(before).sorted(), moves: moves)
        try save([run] + runs())
        run.moves = []
        for move in moves {
            let from = folder + "/" + move.name, to = folder + "/" + move.group + "/" + move.name
            do throws(RemovalError) {
                try SecureRemover.move(from, identity: move.identity, to: to)
                run.moves.append(move)
                report.moved.append(.init(from: from, to: to, bytes: move.bytes))
            } catch {
                let reason = error == .nameTaken ? Self.nameTaken(in: move.group) : error.localizedDescription
                report.failures.append(.init(name: move.name, reason: reason))
            }
        }
        removeEmptyFolders(of: run)
        try? replace(run)
        return report
    }

    /// Why files can't go into a folder with this name, or nil.
    private func problem(withFolder name: String, in folder: String, isFile: Bool) -> String? {
        guard Self.isPlainName(name) else { return "“\(name)” can’t be used as a folder name." }
        if isFile { return "Something else here is already named “\(name)”." }
        return refusal(for: folder + "/" + name)?.reason
    }

    private static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 255 && !name.hasPrefix(".")
            && name.unicodeScalars.allSatisfy { $0 != "/" && $0 != ":" && $0.properties.generalCategory != .control }
    }

    // MARK: - Undoing

    /// The last use of Organize in this folder that can still be undone.
    public func lastRun(in folder: String) -> OrganizeRun? {
        runs().first { run in run.folder == folder && run.moves.contains { isStillThere($0, run) } }
    }

    /// Moves files back out, and removes the folders Organize made if nothing else is in them.
    ///
    /// Other programs can write the saved file, so it isn't trusted. It only holds names, and each
    /// has to pass the same checks as when the files were moved in.
    public func undo(_ run: OrganizeRun) -> OrganizeReport {
        var report = OrganizeReport()
        var left: [OrganizeRun.Move] = []
        let refused = refusal(for: run.folder)?.reason
        for move in run.moves {
            let from = run.folder + "/" + move.group + "/" + move.name, to = run.folder + "/" + move.name
            // Moved back by hand already.
            if FileIdentity(path: to) == move.identity { continue }
            if let reason = refused ?? undoRefusal(move, from: from, to: to) {
                report.failures.append(.init(name: move.name, reason: reason))
                continue
            }
            do throws(RemovalError) {
                try SecureRemover.move(from, identity: move.identity, to: to)
                report.moved.append(.init(from: from, to: to, bytes: move.bytes))
            } catch {
                let gone = error == .missing || error == .changed
                report.failures.append(.init(
                    name: move.name, reason: gone ? "It isn’t in “\(move.group)” anymore." : error.localizedDescription))
                if !gone { left.append(move) }
            }
        }
        if refused == nil { removeEmptyFolders(of: run) }
        var run = run
        run.moves = left
        try? replace(run)
        return report
    }

    private func undoRefusal(_ move: OrganizeRun.Move, from: String, to: String) -> String? {
        guard Self.isPlainName(move.name), Self.isPlainName(move.group) else { return "The saved list for undoing is damaged." }
        return policy.organizingRefusal(for: (from as NSString).deletingLastPathComponent)?.reason
            ?? refusal(forFile: from) ?? refusal(forFile: to)
    }

    private func isStillThere(_ move: OrganizeRun.Move, _ run: OrganizeRun) -> Bool {
        FileIdentity(path: run.folder + "/" + move.group + "/" + move.name) == move.identity
    }

    private func removeEmptyFolders(of run: OrganizeRun) {
        for name in run.created where Self.isPlainName(name) { SecureRemover.removeIfEmpty(run.folder + "/" + name) }
    }

    // MARK: - The saved list

    private func runs() -> [OrganizeRun] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([OrganizeRun].self, from: data)) ?? []
    }

    /// Saves what's left of a run, or forgets it when nothing is.
    private func replace(_ run: OrganizeRun) throws {
        try save(runs().compactMap { $0.id != run.id ? $0 : run.moves.isEmpty ? nil : run })
    }

    private func save(_ runs: [OrganizeRun]) throws {
        let files = FileManager.default
        try files.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(Array(runs.prefix(Self.runsKept))).write(to: file, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
