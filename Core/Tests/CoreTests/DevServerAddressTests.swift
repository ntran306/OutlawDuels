import Testing
@testable import Core

@Suite struct DevServerAddressTests {
    @Test(arguments: [
        ("192.168.1.20", "http://192.168.1.20:8765"),
        ("192.168.1.20:8765", "http://192.168.1.20:8765"),
        ("http://192.168.1.20:8765", "http://192.168.1.20:8765"),
        ("http://192.168.1.20:8765/", "http://192.168.1.20:8765"),
        ("  192.168.1.20:9000 \n", "http://192.168.1.20:9000"),
        ("HTTP://192.168.1.20", "http://192.168.1.20:8765"),
        ("laptop.local", "http://laptop.local:8765"),
        ("https://10.0.0.5:443", "https://10.0.0.5:443"),
    ])
    func normalises(typed: String, expected: String) {
        #expect(DevServerAddress.normalize(typed) == expected)
    }

    @Test(arguments: ["", "   ", "ftp://192.168.1.20", "192.168.1.20:8765/tuning.json", "http://a:b@host", "192.168.1.20:99999"])
    func rejects(typed: String) {
        #expect(DevServerAddress.normalize(typed) == nil)
    }
}
