import Foundation

/// Why a message could not be decoded. The receiver drops it and counts it (§1B.9).
public enum CodecError: Error, Sendable, Equatable {
    /// The buffer ends before the field does.
    case truncated
    /// Bytes are left after the last field.
    case trailingBytes
    case unknownType(UInt8)
    /// A field holds a value it may not have: an unknown enum case, NaN, a player id over 9.
    case invalidValue
    case invalidString
    /// The TCP length field does not match the frame.
    case badLength
}

/// Appends fields little-endian with no padding (PLAN.md §12).
public struct ByteWriter: Sendable {
    public private(set) var bytes: [UInt8] = []

    public init(capacity: Int = 64) {
        bytes.reserveCapacity(capacity)
    }

    public mutating func write<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
    }

    public mutating func write(_ value: Float) { write(value.bitPattern) }
    public mutating func write(_ value: Double) { write(value.bitPattern) }
    public mutating func write(_ value: Bool) { write(UInt8(value ? 1 : 0)) }

    public mutating func write<E: RawRepresentable>(_ value: E) where E.RawValue == UInt8 {
        write(value.rawValue)
    }

    /// 12 bytes: 3 x Float32.
    public mutating func write(_ v: Vec3) {
        write(v.x)
        write(v.y)
        write(v.z)
    }

    /// 6 bytes: 3 x Int16 centimetres, clamped to +/- 327.67 m.
    public mutating func writeCentimetres(_ v: Vec3) {
        for metres in [v.x, v.y, v.z] {
            let cm = metres.isFinite ? (metres * 100).rounded() : 0
            write(Int16(min(max(cm, -32767), 32767)))
        }
    }

    public mutating func write(_ id: UUID) {
        withUnsafeBytes(of: id.uuid) { bytes.append(contentsOf: $0) }
    }

    public mutating func write(raw: some Sequence<UInt8>) {
        bytes.append(contentsOf: raw)
    }

    /// `UInt8` length, then UTF-8, cut at a character boundary to at most `maxBytes`.
    public mutating func write(_ text: String, maxBytes: Int) {
        let utf8 = Array(text.limited(toUTF8Bytes: min(maxBytes, 255)).utf8)
        write(UInt8(utf8.count))
        bytes.append(contentsOf: utf8)
    }
}

/// Reads what `ByteWriter` wrote. Every read is bounds-checked and throws; none can crash.
public struct ByteReader: Sendable {
    private let bytes: ArraySlice<UInt8>
    private var index: Int

    public init(_ bytes: ArraySlice<UInt8>) {
        self.bytes = bytes
        index = bytes.startIndex
    }

    public init(_ bytes: [UInt8]) {
        self.init(bytes[...])
    }

    public var remaining: Int { bytes.endIndex - index }

    public mutating func readBytes(_ count: Int) throws(CodecError) -> ArraySlice<UInt8> {
        guard count >= 0, count <= remaining else { throw .truncated }
        defer { index += count }
        return bytes[index..<(index + count)]
    }

    public mutating func readInteger<T: FixedWidthInteger & UnsignedInteger>(_: T.Type) throws(CodecError) -> T {
        var value: T = 0
        for (i, byte) in try readBytes(MemoryLayout<T>.size).enumerated() {
            value |= T(byte) << T(8 * i)
        }
        return value
    }

    public mutating func readUInt8() throws(CodecError) -> UInt8 { try readInteger(UInt8.self) }
    public mutating func readUInt16() throws(CodecError) -> UInt16 { try readInteger(UInt16.self) }
    public mutating func readUInt32() throws(CodecError) -> UInt32 { try readInteger(UInt32.self) }
    public mutating func readInt16() throws(CodecError) -> Int16 { Int16(bitPattern: try readUInt16()) }

    /// NaN and infinity are refused, so no message can poison a filter or a formula.
    public mutating func readFloat() throws(CodecError) -> Float {
        let value = Float(bitPattern: try readUInt32())
        guard value.isFinite else { throw .invalidValue }
        return value
    }

    public mutating func readDouble() throws(CodecError) -> Double {
        let value = Double(bitPattern: try readInteger(UInt64.self))
        guard value.isFinite else { throw .invalidValue }
        return value
    }

    public mutating func readBool() throws(CodecError) -> Bool {
        switch try readUInt8() {
        case 0: return false
        case 1: return true
        default: throw .invalidValue
        }
    }

    public mutating func readEnum<E: RawRepresentable>(_: E.Type) throws(CodecError) -> E where E.RawValue == UInt8 {
        guard let value = E(rawValue: try readUInt8()) else { throw .invalidValue }
        return value
    }

    public mutating func readVec3() throws(CodecError) -> Vec3 {
        Vec3(try readFloat(), try readFloat(), try readFloat())
    }

    public mutating func readCentimetres() throws(CodecError) -> Vec3 {
        Vec3(Float(try readInt16()) / 100, Float(try readInt16()) / 100, Float(try readInt16()) / 100)
    }

    public mutating func readUUID() throws(CodecError) -> UUID {
        let b = Array(try readBytes(16))
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    public mutating func readString(maxBytes: Int) throws(CodecError) -> String {
        let count = Int(try readUInt8())
        guard count <= maxBytes else { throw .invalidString }
        // `String(validating:as:)` would need iOS 18; this also returns nil on bad UTF-8.
        guard let text = String(bytes: try readBytes(count), encoding: .utf8) else { throw .invalidString }
        return text
    }

    /// A slot 0–9, or `noPlayer` (255) where the message allows it.
    public mutating func readPlayerId(allowNone: Bool = false) throws(CodecError) -> UInt8 {
        let id = try readUInt8()
        guard id < 10 || (allowNone && id == noPlayer) else { throw .invalidValue }
        return id
    }
}

/// "No player": a miss in `ShotMsg`, no killer in `LifeStateMsg`.
public let noPlayer: UInt8 = 255

extension String {
    /// The longest prefix of whole characters that fits in `limit` UTF-8 bytes.
    func limited(toUTF8Bytes limit: Int) -> String {
        guard utf8.count > limit else { return self }
        var result = ""
        var used = 0
        for character in self {
            used += character.utf8.count
            if used > limit { break }
            result.append(character)
        }
        return result
    }
}
