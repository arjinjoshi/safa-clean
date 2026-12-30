import CleanCore
import SwiftUI

struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84)
                    .padding(.leading, -8).accessibilityHidden(true)
                Text("Find out what’s filling your Mac").font(.system(size: 34, weight: .bold))
                Text("Clean My App looks through every folder, sorts what it finds, and shows the biggest things first. Nothing is deleted until you confirm it.")
                    .font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if model.hasFullAccess { ready } else { needsAccess }
            VStack(alignment: .leading, spacing: 6) {
                Text("The scan runs on this Mac only. The app has no network features and sends nothing anywhere.")
                HStack(spacing: 4) {
                    Text("Made by \(Credits.developer). By using it, you agree to the")
                    Button("Terms and Conditions") { openWindow(id: TermsView.window) }.buttonStyle(.link)
                }
            }
            .font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: 620, alignment: .leading)
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Notice the switch being turned on without the user having to come back and click.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                if !model.hasFullAccess { model.refreshSystemState() }
            }
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Full Disk Access is on", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.safe)
            Button("Scan This Mac") { model.startScan() }
                .buttonStyle(.borderedProminent).controlSize(.extraLarge).keyboardShortcut(.defaultAction)
        }
    }

    private var needsAccess: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("First, turn on Full Disk Access").font(.title2.weight(.semibold))
            VStack(alignment: .leading, spacing: 8) {
                step(1, "Open System Settings with the button below.")
                step(2, "Turn on Clean My App in the list. If it isn’t there, click + and choose it.")
                step(3, "Come back here and restart the app.")
            }
            HStack(spacing: 12) {
                // These stay in place, so a second click never lands on a different button.
                Button("Open System Settings") { model.openAccessSettings() }.buttonStyle(.borderedProminent)
                Button("Restart Clean My App") { model.relaunch() }
                Button("Scan Without It") { model.startScan() }
            }
            .controlSize(.large)
            Text("Without it, the scan skips the Trash and data that macOS keeps private to each app.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number).").monospacedDigit().foregroundStyle(.secondary)
            Text(text)
        }
    }
}

struct ScanningView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(model.progress.bytes.size)
                .font(.system(size: 56, weight: .bold)).monospacedDigit().contentTransition(.numericText())
            ProgressView(value: fraction).tint(Theme.safe)
            Text("\(model.progress.files.formatted()) files checked").monospacedDigit()
            Text(model.progress.currentPath.abbreviated(home: model.services.home))
                .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Button("Stop") { model.stopScan() }.controlSize(.large).keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: 620, alignment: .leading)
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }

    /// Measured against space in use, which also covers macOS, so it stays below full.
    private var fraction: Double {
        guard let used = model.disk?.used, used > 0 else { return 0 }
        return min(0.97, Double(model.progress.bytes) / Double(used))
    }
}
