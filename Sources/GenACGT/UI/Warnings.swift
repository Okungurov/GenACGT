import SwiftUI

/// What stands in the way is read at a glance (23 December 2026, the person: "yellow is hard to read, the letters stand too
/// close; problems must be read at lightning speed"): the sign alone is coloured, bright yellow with a black mark as on a
/// road, red for an error; the words are in the text's own colour, their letters a little apart. Never yellow or red words.
struct WarningLabelStyle: LabelStyle {
    var isError = false

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            configuration.icon.modifier(WarningSign(isError: isError))
            configuration.title.foregroundStyle(.primary).tracking(0.2)
        }
    }
}

/// A symbol as a warning's sign, the same in light and dark: filled, yellow with a black mark; an error's red with a white one.
struct WarningSign: ViewModifier {
    var isError = false

    func body(content: Content) -> some View {
        content.symbolVariant(.fill).symbolRenderingMode(.palette)
            .foregroundStyle(isError ? .white : .black, isError ? .red : .yellow)
    }
}

extension View {
    /// A `Label` that warns: `Label("Not enough room", systemImage: "exclamationmark.triangle").warning(strong: true)`.
    /// `strong` for a few words that are the verdict itself; a whole sentence stays regular (`Font.strong` says why).
    func warning(_ style: Font.TextStyle = .callout, strong: Bool = false) -> some View {
        labelStyle(WarningLabelStyle()).font(strong ? .strong(style) : .own(style))
    }

    /// A `Label` that says what failed, its sign the red octagon.
    func failure(_ style: Font.TextStyle = .callout, strong: Bool = false) -> some View {
        labelStyle(WarningLabelStyle(isError: true)).font(strong ? .strong(style) : .own(style))
    }

    /// The pastel plaque of a warning of one word in a row ("Problem", "Unusable").
    func warningPlaque(isError: Bool = false) -> some View {
        padding(.horizontal, Space.sm).padding(.vertical, 1).background(Capsule().fill((isError ? Color.red : .yellow).opacity(isError ? 0.18 : 0.28)))
    }
}

/// A line that is grey while all is well and a warning when it isn't ("about 90 GB · 40 GB free").
struct NoteText: View {
    let text: String
    let warns: Bool
    var style: Font.TextStyle = .caption

    init(_ text: String, warns: Bool, _ style: Font.TextStyle = .caption) {
        (self.text, self.warns, self.style) = (text, warns, style)
    }

    var body: some View {
        if warns {
            Label(text, systemImage: "exclamationmark.triangle").warning(style)
        } else {
            Text(text).font(.own(style)).foregroundStyle(.secondary)
        }
    }
}
