import Testing
@testable import Core

@Suite struct PlayerNameTests {
    @Test func cleans() {
        #expect(PlayerName.clean("  Dusty   Kid \n") == "Dusty Kid")
        #expect(PlayerName.clean("a\tb\nc") == "a b c")
        #expect(PlayerName.clean("\u{200B}\u{202E}Jo\u{0007}e\u{3164}") == "Joe")
        #expect(PlayerName.clean(" \u{200B} \u{2060}") == "")
        #expect(PlayerName.clean("Åsa 🤠") == "Åsa 🤠")
    }

    @Test func fitsTheScreenAndTheWire() {
        #expect(PlayerName.clean("ABCDEFGHIJKLMNOP") == "ABCDEFGHIJKL")
        #expect(PlayerName.clean("ABCDEFGHIJK LMN") == "ABCDEFGHIJK")
        for text in ["🤠🤠🤠🤠🤠🤠", "ééééééééééééé", "Z" + String(repeating: "\u{0301}", count: 40)] {
            let name = PlayerName.clean(text)
            #expect(name.utf8.count <= 16 && name.count <= 12)
            #expect(PlayerName.clean(name) == name)
        }
    }

    @Test func everyoneInAMatchHasAnotherName() {
        #expect(PlayerName.forRoster("Joe", slot: 1, others: ["Kid"]) == "Joe")
        #expect(PlayerName.forRoster("joe", slot: 1, others: ["Joe"]) == "joe 2")
        #expect(PlayerName.forRoster("Joe", slot: 2, others: ["Joe", "Joe 2"]) == "Joe 3")
        #expect(PlayerName.forRoster("ABCDEFGHIJKL", slot: 1, others: ["ABCDEFGHIJKL"]) == "ABCDEFGHIJ 2")
        #expect(PlayerName.forRoster(" ", slot: 1, others: []) == "PLAYER 2")
        let long = PlayerName.forRoster("🤠🤠🤠🤠", slot: 1, others: ["🤠🤠🤠🤠"])
        #expect(long == "🤠🤠🤠 2")
    }

    @Test func suggestionsNeedNoCleaning() {
        for a in PlayerName.first { for b in PlayerName.second { #expect(PlayerName.clean("\(a) \(b)") == "\(a) \(b)") } }
    }
}

@Suite struct HandRateTests {
    @Test func looksOftenOnlyWhenItMatters() {
        #expect(HandRate.hz(gunIsUp: true, sinceHandSec: 0, heat: .nominal, full: true) == 60)
        #expect(HandRate.hz(gunIsUp: true, sinceHandSec: 0, heat: .nominal, full: false) == 30)
        #expect(HandRate.hz(gunIsUp: false, sinceHandSec: 0.2, heat: .fair, full: true) == 30)
        #expect(HandRate.hz(gunIsUp: false, sinceHandSec: 1.1, heat: .nominal, full: true) == 15)
    }

    @Test func aHotPhoneSlowsDown() {
        #expect(HandRate.hz(gunIsUp: true, sinceHandSec: 0, heat: .serious, full: true) == 20)
        #expect(HandRate.hz(gunIsUp: true, sinceHandSec: 0, heat: .critical, full: true) == 15)
        #expect(HandRate.hz(gunIsUp: false, sinceHandSec: 9, heat: .serious, full: true) == 15)
    }
}
