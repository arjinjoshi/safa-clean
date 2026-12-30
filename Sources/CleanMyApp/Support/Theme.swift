import AppKit
import CleanCore
import SwiftUI

/// Colour has one job in this app: it says whether something is safe to delete.
enum Theme {
    static let safe = dynamic(light: 0x0E7C6B, dark: 0x3FC7AF)
    static let review = dynamic(light: 0xC27803, dark: 0xF2B04A)
    static let keep = dynamic(light: 0x71808F, dark: 0x8793A1)

    private static func dynamic(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(
                srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

extension Safety {
    var color: Color {
        switch self {
        case .safe: Theme.safe
        case .review: Theme.review
        case .protected: Theme.keep
        }
    }

    var label: String {
        switch self {
        case .safe: "Safe to clean"
        case .review: "Your call"
        case .protected: "View only"
        }
    }

    /// Shape as well as colour, for people who can't tell the colours apart.
    var symbol: String {
        switch self {
        case .safe: "checkmark.circle.fill"
        case .review: "questionmark.circle.fill"
        case .protected: "lock.circle.fill"
        }
    }
}

extension CleanCategory {
    var title: String {
        switch self {
        case .caches: "Caches"
        case .logs: "Logs"
        case .developer: "Developer"
        case .trash: "Trash"
        case .installers: "Installers"
        case .media: "Media"
        case .applications: "Applications"
        case .leftovers: "Leftovers"
        case .backups: "Device backups"
        case .largeFiles: "Large files"
        case .appData: "App data"
        }
    }

    var symbol: String {
        switch self {
        case .caches: "bolt.horizontal"
        case .logs: "doc.text"
        case .developer: "hammer"
        case .trash: "trash"
        case .installers: "shippingbox"
        case .media: "photo.on.rectangle"
        case .applications: "square.grid.2x2"
        case .leftovers: "puzzlepiece"
        case .backups: "iphone"
        case .largeFiles: "doc"
        case .appData: "lock"
        }
    }

    var blurb: String {
        switch self {
        case .caches: "Copies of things your apps can fetch or build again."
        case .logs: "Records of past activity and crashes."
        case .developer: "Build output, package caches and models from development tools."
        case .trash: "Still taking up space until you empty it."
        case .installers: "Disk images, installers and compressed files."
        case .media: "Videos, photos and audio of 1 MB or more. Click a preview to see it in Finder."
        case .applications: "Mac apps, web apps and games. Uninstalling also finds an app’s support files."
        case .leftovers: "Data named after apps that are no longer installed."
        case .backups: "Backups of your iPhone and iPad."
        case .largeFiles: "Other files of 50 MB or more."
        case .appData: "Data that macOS, your apps and your tools rely on. Shown so you can see where space goes."
        }
    }

    var emptyMessage: String {
        switch self {
        case .trash: "The Trash is empty."
        case .leftovers: "Nothing left behind by apps you’ve removed."
        default: "Nothing to show here."
        }
    }
}

extension Int64 {
    var size: String { formatted(.byteCount(style: .file, spellsOutZero: false)) }
}

extension String {
    /// The folder a file is in, in words that fit after "From".
    func folderInWords(home: String) -> String {
        let folder = (self as NSString).deletingLastPathComponent
        return folder == home ? "your home folder" : folder.abbreviated(home: home)
    }

    /// Shortens the home folder to ~, the way Terminal does.
    func abbreviated(home: String) -> String {
        self == home ? "~" : hasPrefix(home + "/") ? "~" + dropFirst(home.count) : self
    }
}
