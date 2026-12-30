import CleanCore
import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let quick = model.quickCleanItems
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if !model.hasFullAccess { accessNotice }
                VStack(alignment: .leading, spacing: 18) {
                    Text(headline(quick))
                        .font(.system(size: 34, weight: .bold))
                    HStack(spacing: 12) {
                        Button("Clean My Cache") { model.requestClean(quick, title: "Clean My Cache") }
                            .buttonStyle(.borderedProminent).disabled(quick.isEmpty)
                        Button("Clean Up Media") { model.destination = .category(.media) }
                            .disabled(model.items(.media).isEmpty)
                    }
                    .controlSize(.large)
                    let open = openApps
                    if !open.isEmpty {
                        Text("Leaves out \(open.formatted(.list(type: .and))), which \(open.count == 1 ? "is" : "are") open. Quit first to include more.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                DiskStrip()
                VStack(alignment: .leading, spacing: 4) {
                    Text("What’s using space").font(.title2.weight(.semibold)).padding(.bottom, 8)
                    ForEach(ranked) { CategoryRow(category: $0, largest: model.bytes(ranked[0])) }
                }
                if let result = model.result {
                    Text("Checked \(result.fileCount.formatted()) files in \(result.duration.formatted(.number.precision(.fractionLength(1)))) seconds, \(result.finishedAt.formatted(.relative(presentation: .named))).")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(32)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Overview")
    }

    private func headline(_ quick: [CleanItem]) -> String {
        if !quick.isEmpty { return "\(quick.total.size) is safe to clean" }
        return openApps.isEmpty ? "Your caches are clean" : "Only open apps have caches left"
    }

    private var ranked: [CleanCategory] {
        CleanCategory.allCases.filter { model.bytes($0) > 0 }.sorted { model.bytes($0) > model.bytes($1) }
    }

    private var openApps: [String] {
        let skipped = model.items(.caches).filter { $0.safety == .safe && model.isRunning($0) && $0.bytes > 50_000_000 }
        return Array(Set(skipped.map(\.name)).sorted().prefix(4))
    }

    private var accessNotice: some View {
        HStack(alignment: .firstTextBaseline) {
            Label("This scan skipped the Trash and private app data, because Full Disk Access is off.", systemImage: "lock")
            Spacer()
            Button("Open System Settings") { model.openAccessSettings() }
        }
        .padding(14)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
    }
}

/// The whole disk as one strip. Each band is a section you can open, coloured by whether
/// it's safe to delete.
struct DiskStrip: View {
    @Environment(AppModel.self) private var model
    @State private var hovered: String?

    private struct Band: Identifiable {
        let id: String
        let bytes: Int64
        let color: Color
        var destination: Destination?
    }

    var body: some View {
        let bands = bands
        VStack(alignment: .leading, spacing: 12) {
            GeometryReader { space in
                let total = max(1, bands.reduce(0) { $0 + $1.bytes })
                let width = space.size.width - CGFloat(bands.count - 1) * 2
                HStack(spacing: 2) {
                    ForEach(bands) { band in
                        Rectangle().fill(band.color)
                            .opacity(hovered == nil || hovered == band.id ? 1 : 0.45)
                            .frame(width: max(3, width * CGFloat(band.bytes) / CGFloat(total)))
                            .onHover { inside in hovered = inside ? band.id : (hovered == band.id ? nil : hovered) }
                            .onTapGesture { if let destination = band.destination { model.destination = destination } }
                            .accessibilityLabel("\(band.id), \(band.bytes.size)")
                            .accessibilityAddTraits(band.destination == nil ? [] : .isButton)
                    }
                }
            }
            .frame(height: 52)
            .clipShape(.rect(cornerRadius: 10))

            if let band = bands.first(where: { $0.id == hovered }) {
                Text("\(band.id): \(band.bytes.size)").monospacedDigit().frame(height: 18)
            } else {
                HStack(spacing: 20) {
                    ForEach([Safety.safe, .review, .protected], id: \.self) { safety in
                        key(safety.label, bytes(safety), safety.color)
                    }
                    if let free = model.disk?.free { key("Free", free, Color.primary.opacity(0.12)) }
                }
                .frame(height: 18)
            }
        }
    }

    private func key(_ label: String, _ bytes: Int64, _ color: Color) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 12, height: 12)
            Text(label)
            Text(bytes.size).monospacedDigit().foregroundStyle(.secondary)
        }
        .font(.callout).accessibilityElement(children: .combine)
    }

    private func bytes(_ safety: Safety) -> Int64 {
        let listed = (model.result?.items ?? []).filter { $0.safety == safety }.total
        return safety == .protected ? listed + unlisted : listed
    }

    /// Space in use that isn't an item: macOS itself, and small files.
    private var unlisted: Int64 {
        max(0, (model.disk?.used ?? 0) - (model.result?.items.total ?? 0))
    }

    private var bands: [Band] {
        var bands: [Band] = []
        for safety in [Safety.safe, .review, .protected] {
            let shades: [Double] = [1, 0.82, 0.66, 0.9, 0.74, 0.6]
            let found = CleanCategory.allCases
                .map { category in (category, model.items(category).filter { $0.safety == safety }.total) }
                .filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
            for (index, entry) in found.enumerated() {
                let suffix = safety == .safe ? ", safe to clean" : ""
                bands.append(Band(
                    id: entry.0.title + suffix, bytes: entry.1,
                    color: safety.color.opacity(shades[index % shades.count]), destination: .category(entry.0)))
            }
        }
        if unlisted > 0 {
            bands.append(Band(id: "macOS and small files", bytes: unlisted, color: Theme.keep.opacity(0.5), destination: .folders))
        }
        if let free = model.disk?.free { bands.append(Band(id: "Free", bytes: free, color: Color.primary.opacity(0.08))) }
        return bands
    }
}

private struct CategoryRow: View {
    @Environment(AppModel.self) private var model
    let category: CleanCategory
    let largest: Int64
    @State private var hovering = false

    var body: some View {
        let items = model.items(category)
        Button { model.destination = .category(category) } label: {
            HStack(spacing: 14) {
                Image(systemName: category.symbol).font(.title3).frame(width: 26).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(category.title).font(.headline)
                    Text(category.blurb).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 20)
                HStack(spacing: 1) {
                    ForEach([Safety.safe, .review, .protected], id: \.self) { safety in
                        let share = Double(items.filter { $0.safety == safety }.total) / Double(max(1, largest))
                        if share > 0 { Rectangle().fill(safety.color).frame(width: max(2, 150 * share)) }
                    }
                }
                .frame(width: 154, height: 8, alignment: .leading).clipShape(.rect(cornerRadius: 3))
                .accessibilityHidden(true)
                Text(items.total.size).monospacedDigit().font(.headline).frame(width: 84, alignment: .trailing)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 10).padding(.horizontal, 10)
            .contentShape(.rect)
            .background(hovering ? AnyShapeStyle(.quaternary.opacity(0.5)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
        }
        .buttonStyle(.plain).padding(.horizontal, -10)
        .onHover { hovering = $0 }
    }
}
