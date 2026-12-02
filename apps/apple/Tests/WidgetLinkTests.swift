import Foundation
import Testing
@testable import Couchjet

@MainActor
struct WidgetLinkTests {
    @Test func linkNameIsTrimmedAndBounded() throws {
        func name(_ link: String) -> String? { Library.linkedName(URL(string: link)!) }
        #expect(name("couchjet-hardened://play") == "")
        #expect(name("couchjet-hardened://play?name=%20Living%20Room%20") == "Living Room")
        #expect(name("couchjet-hardened://play?name=\(String(repeating: "a", count: 64))")?.count == 64)
        #expect(name("couchjet-hardened://play?name=\(String(repeating: "a", count: 65))") == nil)
        #expect(name("couchjet-hardened://play?name=a%0Ab") == nil)
    }

    private func console(_ id: String, _ name: String, address: String = "192.168.1.2") -> Console {
        Console(id: id, name: name, model: .ps5, address: address, firmware: "1",
                state: .ready, runningApp: nil, isPaired: true, link: nil, internet: nil)
    }

    @Test func lastPlayedFollowsAConsoleToItsNewID() {
        let manual = console("manual-1", "PS5", address: "192.168.1.9")
        let found = console("CONSOLE-1", "PS5", address: "192.168.1.9")
        #expect(Library.remapped("manual-1", before: [manual], after: [found]) == "CONSOLE-1")
        let away = console(Console.internetOnlyID("p1"), "Ann’s PS5")
        let home = console("CONSOLE-2", "ann's ps5", address: "192.168.1.5")
        #expect(Library.remapped(away.id, before: [away], after: [home]) == "CONSOLE-2")
    }

    @Test func lastPlayedIsNeverClearedByARemap() {
        let away = console(Console.internetOnlyID("p1"), "Ann’s PS5")
        let other = console("CONSOLE-3", "Den")
        // Not in the new list yet (the account's consoles come later): kept as it was.
        #expect(Library.remapped(away.id, before: [away], after: [other]) == away.id)
        // Not in the old list at all: kept too.
        #expect(Library.remapped("never-seen", before: [other], after: []) == "never-seen")
    }
}
