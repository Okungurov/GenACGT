import Testing
@testable import GenACGTKit

@Suite("A menu command's own keys") struct MenuKeyTests {
    @Test func keysAreKeptAsMacOSWritesThem() {
        let key = MenuKey("i", shift: true, control: true)
        #expect(key.stored == "@$^i")
        #expect(key.glyphs == "⌃⇧⌘I")
        #expect(MenuKey(stored: "@$^i") == key)
        #expect(MenuKey(stored: "@$") == MenuKey("$"))
        #expect(MenuKey(stored: "") == nil)
        #expect(MenuKey(stored: "word") == nil)
    }

    @Test func appKitsUpperCaseMeansShift() {
        #expect(MenuKey("Z") == MenuKey("z", shift: true))
        #expect(MenuKey("\u{7F}") == MenuKey(MenuKey.delete))
        #expect(MenuKey("\u{7F}", option: true).glyphs == "⌥⌘⌫")
    }

    @Test func someKeysAreRefused() {
        #expect(MenuKey("d").refusal == nil)
        #expect(MenuKey("8", option: true).refusal == nil)
        #expect(MenuKey(MenuKey.delete).refusal == nil)
        #expect(MenuKey("d", command: false).refusal != nil)
        #expect(MenuKey("ш").refusal != nil)
        #expect(MenuKey(" ").refusal != nil)
        #expect(MenuKey("`").refusal != nil)
        #expect(MenuKey("/", shift: true).refusal != nil)
        #expect(MenuKey("/").refusal == nil)
    }

    private var book: MenuKeyBook { MenuKeyBook(defaults: ["Open": MenuKey("o"), "Header": MenuKey("d"), "New": MenuKey("n")]) }

    @Test func aChoiceStandsAndGoesBack() {
        var book = book
        book.set(MenuKey("j"), for: "Header")
        #expect(book.keys(of: "Header") == MenuKey("j"))
        #expect(book.holder(of: MenuKey("j"), besides: "Open") == "Header")
        #expect(book.holder(of: MenuKey("d"), besides: "Open") == nil)
        let changed = book.reset("Header")
        #expect(changed)
        #expect(book.keys(of: "Header") == MenuKey("d"))
        #expect(book.own.isEmpty)
    }

    @Test func genACGTsOwnKeysAreNoChoice() {
        var book = book
        book.set(MenuKey("j"), for: "Header")
        book.set(MenuKey("d"), for: "Header")
        #expect(book.own.isEmpty)
    }

    @Test func keysGivenAwayDoNotComeBackByThemselves() {
        var book = book
        book.set(MenuKey("j"), for: "Header")
        book.set(MenuKey("d"), for: "Open")
        let changed2 = book.reset("Header")
        #expect(!changed2)
        #expect(book.keys(of: "Header") == MenuKey("j"))
        let changed3 = book.reset("Open")
        #expect(changed3)
        let changed4 = book.reset("Header")
        #expect(changed4)
        book.set(MenuKey("j"), for: "Header")
        book.resetAll()
        #expect(book == self.book)
    }

    @Test func aNewCommandNeverTakesThePersonsKeys() {
        let book = MenuKeyBook(defaults: ["Open": MenuKey("o"), "Later": MenuKey("j")], own: ["Open": MenuKey("j")])
        #expect(book.keys(of: "Open") == MenuKey("j"))
        #expect(book.keys(of: "Later") == nil)
    }
}
