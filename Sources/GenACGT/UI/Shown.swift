import AppKit
import GenACGTKit
import SwiftUI

// A text the code puts together is said in the person's language wherever a view takes it. SwiftUI does that by itself only for a
// text written in place (`Text("Coverage")`, a LocalizedStringKey); a String it shows as it is. These are SwiftUI's own
// initializers for a String, with `said` between: nearer than SwiftUI's (a String, not any StringProtocol), so every view of GenACGT
// takes them, and no page has to think of it. A name a person gave (a kit, a person, a file) goes in as `verbatim`.

extension Text {
    @_disfavoredOverload init(_ text: String) { self.init(verbatim: said(text)) }
}

extension Label where Title == Text, Icon == Image {
    @_disfavoredOverload init(_ title: String, systemImage: String) { self.init(Substring(said(title)), systemImage: systemImage) }
}

extension Button where Label == Text {
    @_disfavoredOverload init(_ title: String, role: ButtonRole? = nil, action: @escaping @MainActor () -> Void) {
        self.init(role: role, action: action) { Text(title) }
    }
}

extension Button where Label == SwiftUI.Label<Text, Image> {
    @_disfavoredOverload init(_ title: String, systemImage: String, role: ButtonRole? = nil, action: @escaping @MainActor () -> Void) {
        self.init(role: role, action: action) { SwiftUI.Label(title, systemImage: systemImage) }
    }
}

extension Toggle where Label == Text {
    @_disfavoredOverload init(_ title: String, isOn: Binding<Bool>) { self.init(isOn: isOn) { Text(title) } }
}

extension Menu where Label == Text {
    @_disfavoredOverload init(_ title: String, @ViewBuilder content: () -> Content) { self.init(content: content) { Text(title) } }
}

extension Section where Parent == Text, Content: View, Footer == EmptyView {
    @_disfavoredOverload init(_ title: String, @ViewBuilder content: () -> Content) { self.init(content: content) { Text(title) } }
}

extension Picker where Label == Text {
    @_disfavoredOverload init(_ title: String, selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content) {
        self.init(selection: selection, content: content) { Text(title) }
    }
}

extension TextField where Label == Text {
    @_disfavoredOverload init(_ title: String, text: Binding<String>) { self.init(text: text) { Text(title) } }
}

extension LabeledContent where Label == Text, Content == Text {
    @_disfavoredOverload init(_ title: LocalizedStringKey, value: String) { self.init { Text(value) } label: { Text(title) } }
    @_disfavoredOverload init(_ title: String, value: String) { self.init { Text(value) } label: { Text(title) } }
}

extension LabeledContent where Label == Text, Content: View {
    @_disfavoredOverload init(_ title: String, @ViewBuilder content: () -> Content) { self.init(content: content) { Text(title) } }
}

extension View {
    @_disfavoredOverload func help(_ text: String) -> some View { help(Text(text)) }
    @_disfavoredOverload func navigationTitle(_ title: String) -> some View { navigationTitle(Text(title)) }
    @_disfavoredOverload func accessibilityLabel(_ label: String) -> some View { accessibilityLabel(Text(label)) }
    @_disfavoredOverload func accessibilityValue(_ value: String) -> some View { accessibilityValue(Text(value)) }
    @_disfavoredOverload func accessibilityHint(_ hint: String) -> some View { accessibilityHint(Text(hint)) }
}

/// AppKit's alert, its words said in the person's language. Named as AppKit's, so every alert of GenACGT is this one (as `Link` is).
class NSAlert: AppKit.NSAlert {
    override var messageText: String {
        get { super.messageText }
        set { super.messageText = said(newValue) }
    }

    override var informativeText: String {
        get { super.informativeText }
        set { super.informativeText = said(newValue) }
    }

    @discardableResult override func addButton(withTitle title: String) -> NSButton { super.addButton(withTitle: said(title)) }
}
