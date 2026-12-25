import SwiftUI

/// "Y" and "mtDNA" as titles: each with its mark. The Y's mark is the letter itself, so it stands for it.
struct LineageTitle: View {
    let isY: Bool

    var body: some View {
        HStack(spacing: isY ? 0 : Space.xs / 2) {
            SignView(sign: .mark(isY ? .y : .mt), side: 10)
            // The letter unseen: both titles as high, so what stands under them lines up.
            if isY { Text("Y").hidden().frame(width: 0) } else { Text("mtDNA") }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isY ? "Y" : "mtDNA")
    }
}
