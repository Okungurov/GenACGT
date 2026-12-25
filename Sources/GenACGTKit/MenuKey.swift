import Foundation

/// The keys of a menu command, and how they are kept: in macOS's own notation ("@$i" is ⇧⌘I), as
/// System Settings › Keyboard Shortcuts writes them.
public struct MenuKey: Hashable, Sendable {
    /// Lower-case, as the keyboard gives it without ⇧; ⌫ is U+0008.
    public let key: Character
    public let command: Bool, shift: Bool, option: Bool, control: Bool

    public static let delete: Character = "\u{8}"

    public init(_ key: Character, command: Bool = true, shift: Bool = false, option: Bool = false, control: Bool = false) {
        // AppKit writes ⇧⌘Z as "Z"; both of its delete characters are the one key.
        let lower = Character(key.lowercased())
        self.key = key == "\u{7F}" ? Self.delete : lower
        self.command = command
        self.shift = shift || lower != key
        self.option = option
        self.control = control
    }

    public init?(stored: String) {
        guard let key = stored.last else { return nil }
        let marks = stored.dropLast()
        guard marks.allSatisfy({ "@$~^".contains($0) }) else { return nil }
        self.init(key, command: marks.contains("@"), shift: marks.contains("$"), option: marks.contains("~"), control: marks.contains("^"))
    }

    public var stored: String {
        (command ? "@" : "") + (shift ? "$" : "") + (option ? "~" : "") + (control ? "^" : "") + String(key)
    }

    /// "⌃⌥⇧⌘I", in the order macOS writes them.
    public var glyphs: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + name
    }

    private var name: String {
        switch key {
        case Self.delete: "⌫"
        case "\r": "↩"
        case "\u{1B}": "⎋"
        case " ": "Space"
        default: key.uppercased()
        }
    }

    /// Why no command may have these keys, or nil. A key without ⌘ would be taken from typing; macOS keeps two for itself.
    public var refusal: String? {
        let printable = key.unicodeScalars.count == 1 && key.unicodeScalars.allSatisfy { (33...126).contains($0.value) }
        guard printable || key == Self.delete else { return "Use ⌘ with a letter, a digit, a sign, or ⌫." }
        guard command else { return "Keys need ⌘." }
        let kept: [MenuKey: String] = [MenuKey("`"): "macOS’s next window", MenuKey("/", shift: true): "macOS’s Help search"]
        return kept[self].map { "\(glyphs) is \($0)." }
    }
}

/// Every command's own keys over GenACGT's, and who has which.
public struct MenuKeyBook: Equatable, Sendable {
    /// What GenACGT gives, by command.
    public var defaults: [String: MenuKey]
    /// What the person chose instead.
    public private(set) var own: [String: MenuKey]

    public init(defaults: [String: MenuKey] = [:], own: [String: MenuKey] = [:]) {
        self.defaults = defaults
        self.own = own
    }

    /// The person's keys, else GenACGT's; none when the person gave GenACGT's to another command
    /// (a new version may bring a command whose keys are already taken: the person's choice wins).
    public func keys(of command: String) -> MenuKey? {
        if let mine = own[command] { return mine }
        guard let standard = defaults[command] else { return nil }
        return own.contains { $0.key != command && $0.value == standard } ? nil : standard
    }

    /// The other command that has `key` now.
    public func holder(of key: MenuKey, besides command: String) -> String? {
        Set(defaults.keys).union(own.keys).filter { $0 != command && keys(of: $0) == key }.min()
    }

    /// Gives `command` these keys; GenACGT's own are not kept as a choice, so a later version may improve them.
    public mutating func set(_ key: MenuKey, for command: String) {
        own[command] = key == defaults[command] ? nil : key
    }

    /// Back to GenACGT's keys. False, and nothing changed, when another command has them now.
    @discardableResult public mutating func reset(_ command: String) -> Bool {
        if let standard = defaults[command], holder(of: standard, besides: command) != nil { return false }
        own[command] = nil
        return true
    }

    public mutating func resetAll() { own = [:] }
}
