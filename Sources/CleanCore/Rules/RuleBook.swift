import Foundation

/// Decides what every folder and file on the Mac is.
///
/// To support a new tool, add a line to `makeExactRules`. Anything that isn't recognised
/// falls through to view-only, never to "safe".
public struct RuleBook: Sendable {
    public let home: String
    public let roots: [String]
    private let apps: InstalledApps
    /// False when Full Disk Access is missing. Other apps' data is then skipped, because
    /// opening it would raise one permission prompt per app.
    private let fullAccess: Bool
    private let exact: [String: FolderDecision]

    public init(home: String, roots: [String], apps: InstalledApps, fullAccess: Bool = true) {
        self.home = home
        self.roots = roots
        self.apps = apps
        self.fullAccess = fullAccess
        self.exact = Self.makeExactRules(home: home)
    }

    /// The top-level folders that hold data, leaving out macOS itself and other disks.
    public static func systemRoots() -> [String] {
        let skipped: Set<String> = ["System", "Volumes", "dev", "bin", "sbin", "cores", "usr", "home", "net", "Network"]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/")) ?? []
        let found = names.filter { !$0.hasPrefix(".") && !skipped.contains($0) }.map { "/" + $0 }
        return (found + ["/usr/local"]).sorted()
    }

    func zone(forRoot path: String) -> Zone {
        switch path {
        case "/Users": Zone(policy: .usersFolder)
        case "/Applications": Zone(findsApps: true)
        case "/Library": Zone(policy: .systemLibrary)
        case "/private": Zone(policy: .fixed(Self.macOS("System files that macOS manages itself.")))
        case "/opt", "/usr/local":
            Zone(policy: .fixed(Self.appData("Command-line tools", "Installed by Homebrew or another package manager. Remove it there.")))
        case home: Zone(policy: .home)
        default: Zone(policy: .fixed(Self.appData("Other", "Outside the usual folders, so it’s left alone.")))
        }
    }

    // MARK: - Folders

    func decide(folder path: String, name: String, zone: Zone) -> FolderDecision {
        // 1. A rule for this exact folder, unless it sits inside an item that is already whole.
        if zone.claim < 0 || zone.carvable, let decision = exact[path] {
            if case .enter(var next) = decision {
                next.claim = -1
                next.cloud = zone.cloud
                return !fullAccess && Self.needsFullAccess(next.policy) ? .skip : .enter(next)
            }
            return decision
        }
        // 2. Inside another item: list known caches separately, count the rest towards it.
        if zone.claim >= 0 {
            if zone.carvable, let cache = nestedCache(path: path, name: name) { return .claim(cache) }
            return .enter(zone)
        }
        // 3. A folder whose children are each one item.
        if let policy = zone.policy { return apply(policy, path: path, name: name) }
        // 4. The user's own folders, recognised by name.
        return ordinary(path: path, name: name, zone: zone)
    }

    private static func needsFullAccess(_ policy: ChildPolicy?) -> Bool {
        policy == .containers || policy == .groupContainers || policy == .trash
    }

    private func apply(_ policy: ChildPolicy, path: String, name: String) -> FolderDecision {
        switch policy {
        case .usersFolder:
            if path == home { return .enter(Zone(policy: .home)) }
            if name == "Shared" { return .enter(Zone(itemizes: true, findsApps: true)) }
            return .claim(Self.appData("Other people’s files", "Belongs to another account on this Mac."))

        case .home:
            if name.hasPrefix(".") {
                return .claim(Self.appData("Tools and settings", "Settings and data for a command-line tool or app.")
                    .with { $0.carvable = true })
            }
            if name == "Applications" { return .enter(Zone(findsApps: true)) }
            return ordinary(path: path, name: name, zone: Zone(itemizes: true, findsApps: true))

        case .userLibrary:
            if !fullAccess, Self.privateLibraryFolders.contains(name) { return .skip }
            return .claim(Self.appData("Library", "Data that macOS or your apps rely on.").with { $0.carvable = true })

        case .systemLibrary:
            return .claim(Self.appData("Shared by all users", "Support files for macOS or installed apps."))

        case .caches: return .claim(cache(name))
        case .logs: return .claim(Self.logs.with { $0.name = apps.name(for: name) })
        case .trash: return .claim(Self.trash)
        case .toolCache: return .claim(toolCache(name))

        case .appSupport, .containers:
            if apps.looksAbandoned(name) {
                return .claim(ClaimTemplate(
                    .leftovers, "From apps you removed", .review,
                    "No app matching this name is installed. It may hold settings or saved work."))
            }
            return .claim(Self.appData("App data", "Used by an app. Uninstall the app to remove it.").with {
                $0.name = apps.name(for: name)
                $0.ownerBundleID = InstalledApps.bundleID(from: name)
                $0.carvable = true
            })

        case .groupContainers:
            return .claim(Self.appData("App data", "Shared between apps from the same developer.").with { $0.carvable = true })

        case .cloudRoot:
            return .enter(Zone(itemizes: true, findsApps: false, cloud: true))

        case .fixed(let template): return .claim(template)
        }
    }

    private func ordinary(path: String, name: String, zone: Zone) -> FolderDecision {
        let ext = FileTypes.fileExtension(name)
        if ext == "app" {
            guard zone.findsApps else { return .enter(zone) }
            return .claim(ClaimTemplate(.applications, "Apps", .review, "").with { $0.appKind = .macApp })
        }
        guard zone.itemizes else { return .enter(zone) }
        if let package = FileTypes.packages[ext] { return .claim(package) }
        if let project = projectJunk(path: path, name: name) { return .claim(project) }
        if name == "CacheClip" {
            return .claim(ClaimTemplate(.caches, "Video editing", .review,
                "Playback cache from DaVinci Resolve. It’s rendered again when you open the project."))
        }
        // Hidden folders such as .git belong to a tool. Count them, but list nothing inside.
        if name.hasPrefix(".") { return .enter(Zone(cloud: zone.cloud)) }
        return .enter(zone)
    }

    // MARK: - Files

    func classify(file name: String, bytes: Int64, zone: Zone, options: ScanOptions) -> ClaimTemplate? {
        switch zone.policy {
        case .caches: return cache(name)
        case .logs: return Self.logs
        case .trash: return name == ".DS_Store" ? nil : Self.trash
        case .home, .cloudRoot: break
        case nil where zone.itemizes: break
        default: return nil
        }
        guard !name.hasPrefix(".") else { return nil }

        let ext = FileTypes.fileExtension(name)
        func media(_ group: String, _ kind: MediaKind) -> ClaimTemplate? {
            bytes >= options.smallestMedia
                ? ClaimTemplate(.media, group, .review, "").with { $0.mediaKind = kind } : nil
        }
        if FileTypes.video.contains(ext) { return media("Videos", .video) }
        if FileTypes.photo.contains(ext) { return media("Photos and images", .photo) }
        if FileTypes.audio.contains(ext) { return media("Audio", .audio) }
        if bytes >= options.smallestInstaller {
            if FileTypes.installer.contains(ext) {
                return ClaimTemplate(.installers, "Installers and disk images", .review,
                                     "Not needed once the app is installed.")
            }
            if FileTypes.archive.contains(ext) {
                return ClaimTemplate(.installers, "Archives", .review,
                                     "Check that you’ve unpacked it, or no longer need it.")
            }
        }
        // Program libraries belong to whatever is installed around them.
        guard bytes >= options.smallestLargeFile, !FileTypes.code.contains(ext) else { return nil }
        return ClaimTemplate(.largeFiles, "Files", .review, "")
    }

    // MARK: - Caches

    private func cache(_ name: String) -> ClaimTemplate {
        if Self.essentialCaches.contains(name) {
            return Self.macOS("macOS keeps sync and account state here.")
        }
        if let note = Self.downloadedTools[name] {
            return ClaimTemplate(.caches, "Downloaded tools", .review, note)
        }
        if name.hasPrefix("com.apple.") || Self.appleCaches.contains(name) {
            return ClaimTemplate(.caches, "macOS", .review, "Usually rebuilt by macOS when it’s needed.")
        }
        let id = InstalledApps.bundleID(from: name)
        return ClaimTemplate(.caches, "App caches", .safe, "The app rebuilds this as you use it.").with {
            let owner = id ?? Self.cacheOwners[name]
            $0.name = owner.flatMap(apps.name)
            $0.ownerBundleID = owner
        }
    }

    private func toolCache(_ name: String) -> ClaimTemplate {
        if Self.rebuildableToolCaches.contains(name) {
            return ClaimTemplate(.developer, "Package caches", .safe, "Downloaded again when the tool needs it.")
        }
        if let note = Self.downloadedTools[name] {
            return ClaimTemplate(.developer, "Downloaded tools", .review, note)
        }
        return ClaimTemplate(.developer, "Package caches", .review, "Kept by a command-line tool, probably to save time.")
    }

    /// Caches buried inside an app's data folder.
    private func nestedCache(path: String, name: String) -> ClaimTemplate? {
        let owner = owner(of: path)
        if name == "Caches" {
            let parts = path.dropFirst(home.count + 1).split(separator: "/")
            // Library/Containers/<app>/Data/Library/Caches
            if parts.count == 6, parts[1] == "Containers", parts[3] == "Data", parts[4] == "Library" {
                let apple = parts[2].hasPrefix("com.apple.")
                return ClaimTemplate(.caches, apple ? "macOS" : "App caches", apple ? .review : .safe,
                    apple ? "Usually rebuilt by macOS when it’s needed." : "The app rebuilds this as you use it.").with {
                    $0.name = owner.name
                    $0.ownerBundleID = owner.bundleID
                    $0.contentsOnly = true
                }
            }
            return nil
        }
        let known = Self.chromiumCaches.contains(name)
            || (name == "Cache" && access(path + "/Cache_Data", F_OK) == 0)
        guard known, path.hasPrefix(home + "/Library/Application Support/") else { return nil }
        return ClaimTemplate(.caches, "App caches", .safe, "The app rebuilds this as you use it.").with {
            $0.name = owner.name
            $0.ownerBundleID = owner.bundleID
        }
    }

    /// The app a path under Application Support or Containers belongs to.
    private func owner(of path: String) -> (name: String?, bundleID: String?) {
        let parts = path.dropFirst(home.count + 1).split(separator: "/").map(String.init)
        guard parts.count >= 3 else { return (nil, nil) }
        let folder = parts[2]
        if let id = InstalledApps.bundleID(from: folder) { return (apps.name(for: id) ?? folder, id) }
        if parts.count >= 4, let id = Self.cacheOwners[folder + "/" + parts[3]] {
            return (apps.name(for: id) ?? parts[3], id)
        }
        return (folder, Self.cacheOwners[folder])
    }

    // MARK: - Developer projects

    /// Build output and installed packages, recognised only when the project file that can
    /// recreate them is right next to the folder.
    private func projectJunk(path: String, name: String) -> ClaimTemplate? {
        guard let markers = Self.projectFolders[name] else { return nil }
        let parent = (path as NSString).deletingLastPathComponent
        let found = markers.first { marker in
            let file = marker.hasPrefix("./") ? path + marker.dropFirst() : parent + "/" + marker
            return access(file, F_OK) == 0
        }
        guard found != nil else { return nil }
        let project = (parent as NSString).lastPathComponent
        return ClaimTemplate(.developer, "Project files you can rebuild", .review,
            "Created by a build or package install in \(project). Run that again to bring it back.").with {
            $0.name = "\(project)/\(name)"
        }
    }

    // MARK: - Tables

    private static func appData(_ group: String, _ note: String) -> ClaimTemplate {
        ClaimTemplate(.appData, group, .protected, note)
    }
    private static func macOS(_ note: String) -> ClaimTemplate { appData("macOS", note) }

    private static let logs = ClaimTemplate(.logs, "Logs and crash reports", .safe,
        "A record of past activity. Only useful when tracking down a problem.")
    private static let trash = ClaimTemplate(.trash, "In the Trash", .review,
        "Already in the Trash. Deleting it here can’t be undone.")

    private static let privateLibraryFolders: Set<String> = [
        "Mail", "Messages", "Safari", "Calendars", "Reminders", "HomeKit", "Suggestions", "Cookies",
        "Metadata", "Accounts", "Biome", "IdentityServices", "Sharing", "PersonalizationPortrait",
        "Photos", "CoreFollowUp", "StatusKit", "DuetExpertCenter", "Autosave Information", "Trial",
        "IntelligencePlatform", "ContainerManager", "Daemon Containers", "Shortcuts", "AppleMediaServices",
    ]

    static let essentialCaches: Set<String> = [
        "CloudKit", "com.apple.bird", "com.apple.cloudd", "com.apple.HomeKit", "com.apple.homed",
        "com.apple.nsurlsessiond", "com.apple.containermanagerd", "com.apple.akd", "FamilyCircle",
        "com.apple.ap.adprivacyd", "com.apple.Safari", "com.apple.accountsd", "PassKit", "TemporaryItems",
    ]

    /// Apple caches whose names don't say so.
    private static let appleCaches: Set<String> = [
        "SiriTTS", "GeoServices", "AssistantServices", "Maps", "Music", "PhotosUpgrade", "GameKit",
        "AppleMediaServices", "familycircled", "knowledge-agent", "sharedfilelist",
    ]

    private static let downloadedTools: [String: String] = [
        "ms-playwright": "Browsers that Playwright downloaded for testing.",
        "ms-playwright-mcp": "Browser profiles used by Playwright.",
        "Cypress": "The Cypress test runner. Cypress needs it until you reinstall.",
        "puppeteer": "Browsers that Puppeteer downloaded for testing.",
        "electron": "Electron builds used when developing desktop apps.",
        "huggingface": "AI models. Large, and slow to download again.",
        "lm-studio": "AI models. Large, and slow to download again.",
        "whisper": "Speech recognition models. Downloaded again when needed.",
        "torch": "AI models. Downloaded again when needed.",
    ]

    private static let rebuildableToolCaches: Set<String> = [
        "pip", "uv", "yarn", "node", "node-gyp", "typescript", "deno", "go-build", "prisma",
        "pre-commit", "pypoetry", "composer", "bazel", "ccache", "sccache", "turbo", "vite", "fontconfig",
    ]

    static let chromiumCaches: Set<String> = [
        "Code Cache", "GPUCache", "ShaderCache", "GrShaderCache", "GraphiteDawnCache", "DawnCache",
        "DawnGraphiteCache", "DawnWebGPUCache", "component_crx_cache", "extensions_crx_cache",
        "CachedData", "CachedExtensionVSIXs",
    ]

    /// Cache folders that aren't named after their app's bundle ID.
    private static let cacheOwners: [String: String] = [
        "Google": "com.google.Chrome", "Google/Chrome": "com.google.Chrome",
        "BraveSoftware": "com.brave.Browser", "BraveSoftware/Brave-Browser": "com.brave.Browser",
        "Firefox": "org.mozilla.firefox", "Microsoft Edge": "com.microsoft.edgemac",
        "Code": "com.microsoft.VSCode", "Slack": "com.tinyspeck.slackmacgap",
        "discord": "com.hnc.Discord", "Postman": "com.postmanlabs.mac",
        "Claude": "com.anthropic.claudefordesktop", "Arc": "company.thebrowser.Browser",
        "Notion": "notion.id", "Figma": "com.figma.Desktop", "Spotify": "com.spotify.client",
    ]

    /// Folder name → files that prove a project can recreate it. "./" means inside the folder.
    static let projectFolders: [String: [String]] = [
        "node_modules": ["package.json"],
        ".next": ["package.json"], ".nuxt": ["package.json"], ".turbo": ["package.json"],
        ".parcel-cache": ["package.json"], ".angular": ["package.json"], ".svelte-kit": ["package.json"],
        ".venv": ["./pyvenv.cfg"], "venv": ["./pyvenv.cfg"],
        "Pods": ["Podfile"], "target": ["Cargo.toml", "pom.xml"],
        ".dart_tool": ["pubspec.yaml"], "build": ["pubspec.yaml", "build.gradle", "build.gradle.kts"],
        ".gradle": ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"],
        ".build": ["Package.swift"],
    ]

    private static func makeExactRules(home: String) -> [String: FolderDecision] {
        func developer(_ group: String, _ safety: Safety, _ note: String) -> ClaimTemplate {
            ClaimTemplate(.developer, group, safety, note)
        }
        let again = "Downloaded again when the tool needs it."
        let packages = developer("Package caches", .safe, again)
        let models = developer("AI models", .review, "Large, and slow to download again.")
        let game = ClaimTemplate(.applications, "Games", .review,
            "Remove it from its launcher if you want save files kept in sync.").with { $0.appKind = .game }
        let xcode = appData("Developer tools", "Xcode settings and support files.")
        let deviceSupport = developer("Xcode", .safe, "Copied again the next time you connect that device.")

        let user: [String: FolderDecision] = [
            "Library": .enter(Zone(policy: .userLibrary)),
            "Library/Caches": .enter(Zone(policy: .caches)),
            "Library/Logs": .enter(Zone(policy: .logs)),
            "Library/Application Support": .enter(Zone(policy: .appSupport)),
            "Library/Containers": .enter(Zone(policy: .containers)),
            "Library/Group Containers": .enter(Zone(policy: .groupContainers)),
            "Library/Mobile Documents": .enter(Zone(policy: .cloudRoot)),
            "Library/CloudStorage": .enter(Zone(policy: .cloudRoot)),
            ".Trash": .enter(Zone(policy: .trash)),

            "Library/Application Support/MobileSync/Backup": .enter(Zone(policy: .fixed(ClaimTemplate(
                .backups, "iPhone and iPad backups", .review,
                "A backup of a device. Keep it if it’s your only copy.")))),
            "Library/Application Support/Steam/steamapps/common": .enter(Zone(policy: .fixed(game))),

            "Library/Developer": .enter(Zone(policy: .fixed(xcode))),
            "Library/Developer/Xcode": .enter(Zone(policy: .fixed(xcode))),
            "Library/Developer/Xcode/DerivedData": .enter(Zone(policy: .fixed(
                developer("Xcode", .safe, "Build output. Xcode recreates it on the next build.")))),
            "Library/Developer/Xcode/Archives": .enter(Zone(policy: .fixed(
                developer("Xcode", .review, "App archives. Needed to read crash reports for released versions.")))),
            "Library/Developer/Xcode/iOS DeviceSupport": .enter(Zone(policy: .fixed(deviceSupport))),
            "Library/Developer/Xcode/watchOS DeviceSupport": .enter(Zone(policy: .fixed(deviceSupport))),
            "Library/Developer/Xcode/tvOS DeviceSupport": .enter(Zone(policy: .fixed(deviceSupport))),
            "Library/Developer/CoreSimulator": .enter(Zone(policy: .fixed(xcode))),
            "Library/Developer/CoreSimulator/Caches": .claim(
                developer("Xcode", .safe, "Simulator caches. Recreated when a simulator starts.").with { $0.name = "Simulator caches" }),
            "Library/Developer/CoreSimulator/Devices": .claim(
                appData("Developer tools", "Delete simulators in Xcode, under Window > Devices and Simulators.").with { $0.name = "iOS simulators" }),
            "Library/Android/sdk": .claim(
                developer("Android", .review, "Android Studio needs this to build apps.").with { $0.name = "Android SDK" }),
            "Library/pnpm/store": .claim(packages.with { $0.name = "pnpm store" }),

            ".cache": .enter(Zone(policy: .toolCache)),
            ".npm/_cacache": .claim(packages.with { $0.name = "npm cache" }),
            ".npm/_npx": .claim(packages.with { $0.name = "npx cache" }),
            ".npm/_logs": .claim(logs.with { $0.name = "npm logs" }),
            ".gradle/caches": .claim(packages.with { $0.name = "Gradle cache" }),
            ".gradle/wrapper/dists": .claim(packages.with { $0.name = "Gradle versions" }),
            ".m2/repository": .claim(developer("Package caches", .review,
                "Maven packages. Any you installed by hand won’t come back.").with { $0.name = "Maven repository" }),
            ".cargo/registry": .claim(packages.with { $0.name = "Cargo registry" }),
            ".yarn/berry/cache": .claim(packages.with { $0.name = "Yarn cache" }),
            ".bun/install/cache": .claim(packages.with { $0.name = "Bun cache" }),
            ".cocoapods/repos": .claim(packages.with { $0.name = "CocoaPods specs" }),
            ".pub-cache/hosted": .claim(developer("Package caches", .review, again).with { $0.name = "Dart and Flutter packages" }),
            "go/pkg/mod": .claim(developer("Package caches", .review, again).with { $0.name = "Go modules" }),
            ".android/cache": .claim(packages.with { $0.name = "Android cache" }),
            ".android/avd": .enter(Zone(policy: .fixed(
                developer("Android", .review, "An Android emulator and everything stored on it.")))),
            ".ollama/models": .claim(models.with { $0.name = "Ollama models" }),
            ".lmstudio/models": .claim(models.with { $0.name = "LM Studio models" }),
        ]
        var rules = Dictionary(uniqueKeysWithValues: user.map { (home + "/" + $0.key, $0.value) })
        rules["/Library/Caches"] = .enter(Zone(policy: .caches))
        rules["/Library/Logs"] = .enter(Zone(policy: .logs))
        rules["/Users/Shared/Epic Games"] = .enter(Zone(policy: .fixed(game)))
        return rules
    }

    /// Home-relative paths of every fixed rule that offers something for deletion.
    /// The tests check each of these against `SafetyPolicy`.
    var deletableExactPaths: [String] {
        exact.compactMap { path, decision in
            switch decision {
            case .claim(let t) where t.safety != .protected: path
            case .enter(let z):
                switch z.policy {
                case .fixed(let t) where t.safety != .protected: path + "/example"
                case .caches, .logs, .trash, .toolCache: path + "/example"
                default: nil
                }
            default: nil
            }
        }
    }
}
