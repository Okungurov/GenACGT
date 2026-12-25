import SwiftUI

/// A line that says the main thing, and a "?" that opens the rest (23 December 2026: long explanations stood under every
/// setting, and the setting itself was lost among them). Never for a warning: what may lose data, or needs a yes, is said in full.
struct MoreText: View {
    let short: String
    let more: String

    @State private var isShown = false

    init(_ short: String, more: String) { (self.short, self.more) = (short, more) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            Text(short).fixedSize(horizontal: false, vertical: true)
            Button { isShown.toggle() } label: {
                Image(systemName: "questionmark.circle").foregroundStyle(.secondary).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("More about this")
            .accessibilityLabel("More")
            .accessibilityHint(more)
            .popover(isPresented: $isShown, arrowEdge: .bottom) {
                Text(more).font(.own(.callout)).foregroundStyle(.primary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 360, alignment: .leading).padding(Space.lg)
            }
        }
    }
}
