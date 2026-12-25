import GenACGTKit
import SwiftUI

/// The type GenACGT is set in: Jost, or the Mac's own (Settings › General › Appearance › Font; 23 December 2026, the
/// person: "my font in the whole app, and let the user choose the system's"). Every text asks for its font here,
/// `.font(.own(.caption))`, never `.font(.caption)`, so the switch reaches all of them at once.
///   APP_TYPE=system|jost GenACGT   run with that type, whatever Settings says (snapshots in both)
/// macOS draws its menus, alerts, confirmation dialogs, window titles, and file panels itself, in its own type; the Live
/// Activity stays in it too, among macOS's own (the person, 22 and 23 December). Monospaced text is SF Mono in both.
@Observable
final class TypeStore {
    static let shared = TypeStore()
    nonisolated static let key = "type.own"

    /// The person's choice: Jost (true, the default) or the Mac's own type.
    var wantsOwn: Bool {
        didSet { UserDefaults.standard.set(wantsOwn, forKey: Self.key) }
    }

    /// Jost is chosen and here: a build without the font files stays in the Mac's own type.
    var isOwn: Bool { wantsOwn && available }

    @ObservationIgnored private let available: Bool

    private init() {
        // Registered here, so no view can ask for a face before it is.
        BrandFont.register(bundledResources: Bundle.main.resourceURL?.appending(path: "BundledResources", directoryHint: .isDirectory))
        available = BrandFont.isAvailable && BrandFont.hasTextFaces
        wantsOwn = switch ProcessInfo.processInfo.environment["APP_TYPE"] {
        case "system": false
        case "jost": true
        default: UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true
        }
    }
}

extension Font {
    /// A text style in the chosen type, regular: what every text is set in. Jost is asked one point larger: its small letters
    /// are lower, and at +1 pt it is as wide as the system font (within 3%) and, in GenACGT's own files (tools/make_jost.py),
    /// its lines stand as far apart.
    static func own(_ style: Font.TextStyle) -> Font {
        TypeStore.shared.isOwn ? .custom("JostGenACGT-Regular", fixedSize: size(of: style) + 1) : .system(style)
    }

    /// The same style heavier: the only heavier type in the app, for three jobs (the person, 23 December 2026: "where is bold
    /// really needed? It makes it look dirty"; a fifth of the texts were bold, so none stood out):
    /// - a heading: the one line that names the block under it (a card, a sheet, a form's section, a finding, the open kit);
    /// - a verdict to be read before anything else (a sample of two people, a test copy): none on a healthy kit;
    /// - a tag: a coloured mark of two to five letters (WGS, 37, T2T); thinner, too little of its colour is seen.
    /// Never a button, a row, a column's title, a badge, a number, a state, a file's or a kit's name in a list: size, colour,
    /// and space tell those apart. Jost's Medium: its SemiBold and Bold are heavier than the system's and aren't in the app.
    static func strong(_ style: Font.TextStyle) -> Font {
        TypeStore.shared.isOwn ? .custom("JostGenACGT-Medium", fixedSize: size(of: style) + 1) : .system(style).weight(.semibold)
    }

    /// macOS's own sizes of the text styles, in points.
    fileprivate static func size(of style: Font.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: 26
        case .title: 22
        case .title2: 17
        case .title3: 15
        case .callout: 12
        case .subheadline: 11
        case .footnote, .caption, .caption2: 10
        default: 13
        }
    }
}

/// The chosen type for every text below that names no font of its own. On every scene's root (`themed`).
struct OwnBody: ViewModifier {
    private var type = TypeStore.shared

    func body(content: Content) -> some View {
        content.font(type.isOwn ? .own(.body) : nil)
    }
}

/// A bordered button's title in the chosen type: macOS draws it in its own whatever font is set round the button, and only a
/// font on the label itself is taken (measured 23 December 2026). The button stays macOS's own, its height too. `OwnButton()`
/// is every scene's default (`themed`), and every sheet's and popover's, where a style set outside does not reach; the one to press
/// is `.buttonStyle(OwnButton(prominent: true))`.
struct OwnButton: PrimitiveButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        let button = Button(role: configuration.role, action: configuration.trigger) { OwnButtonLabel(label: configuration.label) }
        if prominent { button.buttonStyle(.borderedProminent) } else { button.buttonStyle(.automatic) }
    }
}

/// SwiftUI's `Link`, a link as before: it takes the button style around it, and `OwnButton` made each a grey button (23 December
/// 2026). Named as SwiftUI's, so every link here is this one.
struct Link<Label: View>: View {
    let destination: URL
    let label: Label

    init(destination: URL, @ViewBuilder label: () -> Label) {
        self.destination = destination
        self.label = label()
    }

    var body: some View { SwiftUI.Link(destination: destination) { label }.buttonStyle(.automatic) }
}

extension Link where Label == Text {
    init(_ title: String, destination: URL) { self.init(destination: destination) { Text(title) } }
}

private struct OwnButtonLabel<Label: View>: View {
    private var type = TypeStore.shared
    @Environment(\.controlSize) private var size
    let label: Label

    init(label: Label) { self.label = label }

    var body: some View {
        if type.isOwn {
            label.font(.ownAgain(size == .mini ? .caption : size == .small ? .subheadline : .body))
        } else {
            label
        }
    }
}

private extension Font {
    /// `own(style)` a hundredth of a point larger. SwiftUI drops a font equal to the one set above, though a List or a button
    /// in between has put the Mac's own there; one that differs is taken.
    static func ownAgain(_ style: Font.TextStyle) -> Font {
        .custom("JostGenACGT-Regular", fixedSize: size(of: style) + 1.01)
    }
}

/// `controlSize(.small)` or `.mini`, its text small in Jost too: a font set above (`OwnBody`) otherwise wins over the control's size.
private struct SmallControls: ViewModifier {
    private var type = TypeStore.shared
    let size: ControlSize

    init(size: ControlSize) { self.size = size }

    func body(content: Content) -> some View {
        let body: Font? = type.isOwn ? .own(.body) : nil
        let small: Font? = type.isOwn ? .own(size == .mini ? .caption : .subheadline) : nil
        content.controlSize(size).transformEnvironment(\.font) { font in
            if let body, font == body { font = small }
        }
    }
}

private struct OwnLabel: ViewModifier {
    private var type = TypeStore.shared

    func body(content: Content) -> some View { content.font(type.isOwn ? .ownAgain(.body) : nil) }
}

/// A title in Jost Light at `size`, or in the system's `system` with the Mac's own type chosen. Jost Light is thin: never
/// under 18 pt.
private struct OwnTitle: ViewModifier {
    private var type = TypeStore.shared
    let size: CGFloat
    let system: Font

    init(size: CGFloat, system: Font) {
        self.size = size
        self.system = system
    }

    func body(content: Content) -> some View {
        content.font(type.isOwn ? .custom(BrandFont.lightName, fixedSize: size) : system)
    }
}

extension View {
    func ownTitle(_ size: CGFloat = 22, system: Font = .title3.weight(.semibold)) -> some View {
        modifier(OwnTitle(size: size, system: system))
    }

    /// On a List's row, and on a text inside a control: a pop-up's option, a menu's label, a toggle that is a button, an empty
    /// window's words. macOS sets those in its own type again, whatever font is set round them, and takes only one on the text
    /// itself (measured 23 December 2026). tools/font_audit.sh lists every text of every window that still comes out otherwise.
    func ownLabel() -> some View { modifier(OwnLabel()) }

    func smallControls(_ size: ControlSize = .small) -> some View { modifier(SmallControls(size: size)) }
}

extension Text {
    /// Words with keys among them. Jost has no ⌘ ⌥ ⇧ ⌃, and macOS took them from Lucida Grande: they come from the Mac's own type
    /// at the size of the words, as its menus draw them.
    static func withKeys(_ words: String, _ style: Font.TextStyle) -> Text {
        var text = AttributedString(said(words))
        for index in text.characters.indices where "⌘⌥⇧⌃".contains(text.characters[index]) {
            text[index..<text.characters.index(after: index)].font = .system(style)
        }
        return Text(text)
    }
}

/// A section's heading: its own A, C, G, T in their bases' colours with either type (the person's wish, 23 December 2026).
struct Heading: View {
    private var type = TypeStore.shared
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        let text = Text(Palette.bases(in: title))
        // With the Mac's own type a form's header keeps the font macOS gives it.
        if type.isOwn { text.font(.strong(.body)) } else { text }
    }
}

/// The small text under a form's section. macOS sets it at the subheadline's size, but a font set above wins over that:
/// in Jost it came as large as the rows (23 December 2026).
struct SectionNote<Content: View>: View {
    private var type = TypeStore.shared
    let content: Content

    init(_ content: Content) { self.content = content }

    var body: some View {
        if type.isOwn { content.font(.own(.subheadline)) } else { content }
    }
}

extension Section where Parent: View, Content: View {
    init<Note: View>(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Parent, @ViewBuilder note: () -> Note)
    where Footer == SectionNote<Note> {
        self.init(content: content, header: header, footer: { SectionNote(note()) })
    }
}

extension Section where Parent == EmptyView, Content: View {
    init<Note: View>(@ViewBuilder content: () -> Content, @ViewBuilder note: () -> Note) where Footer == SectionNote<Note> {
        self.init(content: content, footer: { SectionNote(note()) })
    }
}

/// A heading with its symbol, in the font around it.
struct HeadingLabel: View {
    let title: String
    let symbol: String

    init(_ title: String, systemImage: String) {
        self.title = title
        symbol = systemImage
    }

    var body: some View {
        Label { Text(Palette.bases(in: title)) } icon: { Image(systemName: symbol) }
    }
}

/// An empty window's title over its symbol, for `ContentUnavailableView`'s label.
struct NothingHereTitle: View {
    private var type = TypeStore.shared
    let title: String
    let symbol: String
    private var sign: SignView.Sign?

    init(_ title: String, systemImage: String) {
        self.title = title
        symbol = systemImage
    }

    /// With one of GenACGT's own signs over it.
    init(_ title: String, sign: SignView.Sign) {
        self.title = title
        symbol = ""
        self.sign = sign
    }

    var body: some View {
        if let sign {
            VStack(spacing: Space.md) {
                SignView(sign: sign, side: 48)
                if type.isOwn { Heading(title).ownTitle() } else { Heading(title) }
            }
        // With the Mac's own type the title keeps the font macOS gives it.
        } else if type.isOwn { HeadingLabel(title, systemImage: symbol).ownTitle() } else { HeadingLabel(title, systemImage: symbol) }
    }
}

/// An empty window: `ContentUnavailableView` with a `NothingHereTitle`.
struct NothingHere: View {
    let title: String
    let symbol: String
    let description: Text?

    init(_ title: String, systemImage: String, description: Text? = nil) {
        self.title = title
        symbol = systemImage
        self.description = description
    }

    var body: some View {
        // In the middle of a page that starts at the left too.
        ContentUnavailableView { NothingHereTitle(title, systemImage: symbol) } description: { description.ownLabel() }.frame(maxWidth: .infinity)
    }
}

extension Section where Parent == Heading, Content: View, Footer == EmptyView {
    /// `Section("Reads") { … }` with a `Heading`.
    init(own title: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { Heading(title) })
    }
}

/// GenACGT's name over the start window's kits.
struct OwnName: View {
    var body: some View {
        Text(Palette.bases(in: "GenACGT")).foregroundStyle(.secondary).ownTitle(48, system: .largeTitle.weight(.semibold))
    }
}

/// A first launch's words: GenACGT's name as it writes it over the title; in the Mac's own type, a symbol as macOS has it.
struct OwnEmptyLabel: View {
    private var type = TypeStore.shared
    let title: String
    let symbol: String

    init(title: String, symbol: String) {
        self.title = title
        self.symbol = symbol
    }

    var body: some View {
        if type.isOwn {
            VStack(spacing: Space.sm) {
                OwnName()
                Text(Palette.bases(in: title)).ownTitle().foregroundStyle(.primary)
            }
        } else {
            HeadingLabel(title, systemImage: symbol)
        }
    }
}
