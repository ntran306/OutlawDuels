import Testing
@testable import Core

@Suite struct JoinCodeTests {
    @Test func roundTrip() throws {
        let code = try #require(JoinCode(host: IPv4(192, 168, 1, 20), port: 7777, matchId: 305_419_896))
        #expect(code.text == "OD1|192.168.1.20|7777|305419896")
        #expect(try JoinCode.parse(code.text) == code)
    }

    @Test func longestCodeFitsTheLimit() throws {
        let code = try #require(JoinCode(host: IPv4(255, 255, 255, 254), port: 65535, matchId: UInt32.max))
        #expect(code.text.count <= JoinCode.maxLength)
        #expect(try JoinCode.parse(code.text) == code)
    }

    @Test func hotspotHostAddressIsAccepted() throws {
        let code = try JoinCode.parse("OD1|172.20.10.1|7777|1")
        #expect(code.host == IPv4(172, 20, 10, 1))
    }

    @Test(arguments: ["https://example.com", "", "hello|world", "1|2|3|4"])
    func otherCodesAreNotOurs(text: String) {
        #expect(throws: JoinCodeError.notOurs) { try JoinCode.parse(text) }
    }

    @Test func newerFormatIsReported() {
        #expect(throws: JoinCodeError.unsupportedVersion("OD2")) { try JoinCode.parse("OD2|192.168.1.20|7777|5") }
    }

    @Test(arguments: [
        "OD1|192.168.1.20|7777",                // 3 fields
        "OD1|192.168.1.20|7777|5|extra",        // 5 fields
        "OD1|192.168.1|7777|5",                 // 3 octets
        "OD1|192.168.1.256|7777|5",             // octet > 255
        "OD1|192.168.1.0020|7777|5",            // 4 digits
        "OD1|192.168.-1.20|7777|5",             // sign
        "OD1|127.0.0.1|7777|5",                 // loopback
        "OD1|169.254.3.4|7777|5",               // link-local
        "OD1|0.0.0.0|7777|5",
        "OD1|192.168.1.20|0|5",                 // port 0
        "OD1|192.168.1.20|65536|5",             // port too big
        "OD1|192.168.1.20|7777|0",              // match 0
        "OD1|192.168.1.20|7777|4294967296",     // match too big
        "OD1|192.168.1.20| 7777|5",             // space
        "OD1|192.168.1.20|7777|+5",
        "OD1|192.168.100.200|65535|4294967295x",
    ])
    func malformedCodesAreRejected(text: String) {
        #expect(throws: JoinCodeError.malformed) { try JoinCode.parse(text) }
    }

    @Test func randomMatchIdIsNeverZero() {
        for _ in 0..<1000 { #expect(JoinCode.randomMatchId() != 0) }
    }

    @Test func ipv4Text() {
        #expect(IPv4("10.0.0.7")?.description == "10.0.0.7")
        #expect(IPv4("10.0.0") == nil)
        #expect(IPv4("10..0.7") == nil)
    }
}
