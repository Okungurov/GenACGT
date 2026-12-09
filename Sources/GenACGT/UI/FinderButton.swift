import AppKit
import SwiftUI

/// The one way a page links to a folder or file on disk (9 December 2026, the person's rule): Finder's own icon,
/// which shows it in the Finder, always at the start of its row; its name or path is its help, shown on hover.
/// Menus keep their words (Show in Finder); a button on a page wears this icon.
struct FinderButton: View {
    let url: URL?
    /// Opens the folder instead of selecting it (a folder inside the app bundle, where Finder selects nothing).
    var opens = false
    var help: String? = nil

    static let icon: NSImage = NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")

    var body: some View {
        let exists = url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        Button {
            guard let url else { return }
            if opens { NSWorkspace.shared.open(url) } else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        } label: {
            Image(nsImage: Self.icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 20, height: 20)
        }
        .buttonStyle(.borderless)
        .disabled(!exists)
        .help(help ?? url.map { "\(($0.path as NSString).abbreviatingWithTildeInPath)\n\(exists ? "Click to show it in the Finder" : "Not on disk now")" } ?? "")
        .accessibilityLabel("Show in Finder")
    }
}
