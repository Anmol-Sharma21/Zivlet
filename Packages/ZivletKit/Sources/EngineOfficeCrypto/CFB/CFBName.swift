/// The name of a directory entry ([MS-CFB] 2.6.1): 1 to 31 UTF-16 units. Names order by length first, then by their
/// units after simple upper-casing (2.6.4), so two names that differ only in case are the same name.
struct CFBName: Sendable {
    static let maximumUnits = 31
    private static let forbidden = Set("/\\:!\0".utf16)

    let units: [UInt16]
    private let folded: [UInt16]

    init(_ text: String) throws(CFBError) {
        try self.init(units: Array(text.utf16))
    }

    init(units: [UInt16]) throws(CFBError) {
        guard (1...Self.maximumUnits).contains(units.count), Self.forbidden.isDisjoint(with: units) else {
            throw .name
        }
        self.units = units
        folded = units.map(Self.upperCased)
    }

    var text: String { String(decoding: units, as: UTF16.self) }

    func matches(_ other: CFBName) -> Bool { folded == other.folded }

    /// A unit's capital when that is one unit too; otherwise (and for half a surrogate pair) the unit itself.
    private static func upperCased(_ unit: UInt16) -> UInt16 {
        guard let scalar = Unicode.Scalar(unit) else { return unit }
        let capital = Array(scalar.properties.uppercaseMapping.utf16)
        return capital.count == 1 ? capital[0] : unit
    }
}

extension CFBName: Comparable {
    static func < (lhs: CFBName, rhs: CFBName) -> Bool {
        guard lhs.folded.count == rhs.folded.count else { return lhs.folded.count < rhs.folded.count }
        return lhs.folded.lexicographicallyPrecedes(rhs.folded)
    }

    static func == (lhs: CFBName, rhs: CFBName) -> Bool { lhs.matches(rhs) }
}
