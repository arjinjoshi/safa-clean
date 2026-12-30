import CleanCore
import SwiftUI

@main
struct CleanMyAppMain: App {
    @State private var model = AppModel()
    @Environment(\.openWindow) private var openWindow

    init() { ProcessLimits.raiseOpenFiles() }

    var body: some Scene {
        Window("Clean My App", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1080, height: 720)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Clean My App") { Credits.showAbout() }
                Button("Terms and Conditions") { openWindow(id: TermsView.window) }
            }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .help) {
                Button("Terms and Conditions") { openWindow(id: TermsView.window) }
            }
            CommandGroup(after: .toolbar) {
                AppearancePicker()
                Divider()
                Button("Scan This Mac") { model.startScan() }
                    .keyboardShortcut("r")
                    .disabled(model.isBusy)
            }
        }

        Window("Terms and Conditions", id: TermsView.window) { TermsView() }
            .defaultSize(width: 640, height: 680)
            .commandsRemoved()

        Settings {
            Form { AppearancePicker().pickerStyle(.inline) }
                .formStyle(.grouped).frame(width: 360).tint(Theme.safe)
        }
    }
}
