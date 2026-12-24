/// The name a player chooses (PLAN.md §10.8). It comes from another phone, so the host cleans
/// whatever arrives before it shows it to anyone.
public enum PlayerName {
    public static let maxCharacters = 12

    /// One line without invisible characters, at most 12 characters and 16 UTF-8 bytes. May be
    /// empty.
    public static func clean(_ text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).compactMap { word -> String? in
            var kept = String.UnicodeScalarView()
            kept.append(contentsOf: word.unicodeScalars.filter(isVisible))
            return kept.isEmpty ? nil : String(kept)
        }
        let line = String(words.joined(separator: " ").prefix(maxCharacters))
        return trimmed(line.limited(toUTF8Bytes: HelloMsg.maxNameBytes))
    }

    /// What the host calls a player: the cleaned name, "PLAYER 2" without one, and with a
    /// number behind it when `others` has it already.
    public static func forRoster(_ text: String, slot: UInt8, others: [String]) -> String {
        var name = clean(text)
        if name.isEmpty { name = "PLAYER \(slot + 1)" }
        let taken = Set(others.map { $0.lowercased() })
        var candidate = name
        var number = 2
        while taken.contains(candidate.lowercased()) {
            let end = " \(number)"
            let room = String(name.prefix(maxCharacters - end.count))
            candidate = trimmed(room.limited(toUTF8Bytes: HelloMsg.maxNameBytes - end.utf8.count)) + end
            number += 1
        }
        return candidate
    }

    /// Something to start from, so nobody has to type.
    public static func suggestion(using random: inout some RandomNumberGenerator) -> String {
        "\(first.randomElement(using: &random)!) \(second.randomElement(using: &random)!)"
    }

    static let first = ["Dusty", "Rusty", "Lucky", "Quick", "Sly", "Wild", "Silver", "Smoky"]
    static let second = ["Kid", "Jack", "Belle", "Fox", "Hawk", "Ace", "Colt", "Duke"]

    private static func isVisible(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isDefaultIgnorableCodePoint { return false }
        switch scalar.properties.generalCategory {
        case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator: return false
        default: return true
        }
    }

    private static func trimmed(_ text: String) -> String {
        var text = text
        while text.last?.isWhitespace == true { text.removeLast() }
        return text
    }
}
