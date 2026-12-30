import AppKit
// Xcode 16 doesn't know yet that previews can be passed between threads.
@preconcurrency import QuickLookThumbnailing
import SwiftUI

@MainActor
final class ThumbnailStore {
    static let shared = ThumbnailStore()
    private let cache = NSCache<NSString, NSImage>()

    private init() { cache.countLimit = 600 }

    func cached(_ path: String) -> NSImage? { cache.object(forKey: path as NSString) }

    func load(_ path: String, side: CGFloat, scale: CGFloat) async -> NSImage? {
        if let image = cached(path) { return image }
        let request = QLThumbnailGenerator.Request(
            fileAt: URL(fileURLWithPath: path), size: CGSize(width: side, height: side), scale: scale,
            representationTypes: .thumbnail)
        guard let image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage else {
            return nil
        }
        cache.setObject(image, forKey: path as NSString)
        return image
    }
}

/// A preview of a file, or its Finder icon when it has none.
struct Thumbnail: View {
    let path: String
    var side: CGFloat = 220
    @State private var image: NSImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        Group {
            if let image = image ?? ThumbnailStore.shared.cached(path) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable()
                    .aspectRatio(contentMode: .fit).frame(maxWidth: 48).opacity(0.6)
            }
        }
        .task(id: path) { image = await ThumbnailStore.shared.load(path, side: side, scale: scale) }
        .accessibilityHidden(true)
    }
}
