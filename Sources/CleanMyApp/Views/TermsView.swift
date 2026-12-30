import SwiftUI

/// Who made the app. Shown in the About window and on the welcome screen.
enum Credits {
    static let developer = "Arjin Joshi"

    @MainActor static func showAbout() {
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(
            string: "Designed and developed by \(developer)",
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .paragraphStyle: centered,
                .foregroundColor: NSColor.labelColor,
            ])])
        NSApp.activate()
    }
}

/// Shows TERMS.md, the same file people see on GitHub.
struct TermsView: View {
    static let window = "terms"

    private let lines: [String] = {
        guard let url = Bundle.main.url(forResource: "TERMS", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return ["# Terms and Conditions", "The terms are missing from this copy of the app. You can read them at https://github.com/arjinjoshi/clean-my-app."]
        }
        return text.split(separator: "\n").map(String.init)
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(lines.indices, id: \.self) { line(lines[$0]) }
            }
            .frame(maxWidth: 580, alignment: .leading).padding(32).frame(maxWidth: .infinity)
            .textSelection(.enabled)
        }
        .frame(minWidth: 480, minHeight: 400)
    }

    @ViewBuilder private func line(_ text: String) -> some View {
        if text.hasPrefix("# ") {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56).accessibilityHidden(true)
                Text(text.dropFirst(2)).font(.title.weight(.bold)).accessibilityAddTraits(.isHeader)
            }
        } else if text.hasPrefix("## ") {
            Text(text.dropFirst(3)).font(.headline).padding(.top, 10).accessibilityAddTraits(.isHeader)
        } else if text.hasPrefix("- ") {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(text.dropFirst(2)).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text(text).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
    }
}
