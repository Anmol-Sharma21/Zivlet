/// The `\u{06}DataSpaces` storage of an encrypted package ([MS-OFFCRYPTO] 2.1): it says that the stream
/// `EncryptedPackage` went through one transform, password encryption. Office wants all of it, with these names.
enum DataSpaces {
    static let storageName = "\u{06}DataSpaces"
    static let mapName = "DataSpaceMap"
    static let transformPath = [storageName, "TransformInfo", transformStorage, "\u{06}Primary"]

    static let passwordDataSpace = "StrongEncryptionDataSpace"
    static let passwordTransform = "Microsoft.Container.EncryptionTransform"

    private static let transformStorage = "StrongEncryptionTransform"
    private static let transformID = "{FF9A3F03-56EF-4613-BDD5-5A41C1D07246}"

    /// Reader, updater and writer, each major 1 and minor 0.
    private static let versions = [UInt8]([[1, 0, 0, 0], [1, 0, 0, 0], [1, 0, 0, 0]].joined())

    /// The `Version` stream (2.1.5).
    static let version = text("Microsoft.Container.DataSpaces") + versions
    /// The `DataSpaceMap` stream (2.1.6).
    static let map = map(of: [passwordDataSpace])
    /// The definition of our one data space (2.1.7): a header of eight bytes, one transform.
    static let dataSpace = long(8) + long(1) + text(transformStorage)
    /// The `\u{06}Primary` stream (2.1.8, 2.1.9).
    static let transform = transform(named: passwordTransform)

    /// A map that sends the package through each of `names`.
    static func map(of names: [String]) -> [UInt8] {
        let stream: UInt32 = 0
        let entries = names.flatMap { name in
            let entry = long(1) + long(stream) + text("EncryptedPackage") + text(name)
            return long(entry.count + 4) + entry
        }
        return long(8) + long(names.count) + entries
    }

    /// A transform's header, whose length leaves out the name after the identifier, then the encryption's own
    /// fields: no name, block size 0, cipher mode 0 and the constant 4. The real ones are in `EncryptionInfo`.
    ///
    /// The block size is a deliberate deviation: 2.1.9 says it must be 0x10, but Word 16.113 for Mac writes 0.
    static func transform(named name: String) -> [UInt8] {
        let identifier = long(1) + text(transformID)
        let encryption = long(0) + long(0) + long(0) + long(4)
        return long(identifier.count + 4) + identifier + text(name) + versions + encryption
    }

    /// The whole storage.
    static func storage(
        map: [UInt8] = DataSpaces.map, transform: [UInt8] = DataSpaces.transform
    ) throws(CFBError) -> CFBNode {
        .storage(
            try CFBName(storageName),
            [
                .stream(try CFBName("Version"), version),
                .stream(try CFBName(mapName), map),
                .storage(try CFBName("DataSpaceInfo"), [.stream(try CFBName(passwordDataSpace), dataSpace)]),
                .storage(
                    try CFBName("TransformInfo"),
                    [.storage(try CFBName(transformStorage), [.stream(try CFBName("\u{06}Primary"), transform)])]),
            ])
    }

    private static func long(_ value: some BinaryInteger) -> [UInt8] {
        [UInt8](littleEndian: UInt32(truncatingIfNeeded: value))
    }

    /// A string as the structures keep it (2.1.2): its bytes' count, UTF-16, zeros up to four bytes.
    private static func text(_ text: String) -> [UInt8] {
        let bytes = text.utf16.flatMap { [UInt8](littleEndian: $0) }
        return long(bytes.count) + bytes.padded(to: bytes.count.rounded(upTo: 4))
    }
}

// MARK: - Reading

extension DataSpaces {
    /// The data spaces a map names, in order, or nil when it is broken. The stream is at most 64 KB and every entry
    /// takes some of it, so a hostile count ends at the stream's end.
    static func dataSpaceNames(inMap bytes: [UInt8]) -> [String]? {
        var fields = DataSpaceFields(bytes)
        guard let header = fields.long(), header == 8, let count = fields.long() else { return nil }
        var names: [String] = []
        for _ in 0..<count {
            let start = fields.offset
            guard let length = fields.long(), let references = fields.long() else { return nil }
            for _ in 0..<references {
                guard fields.long() != nil, fields.text() != nil else { return nil }
            }
            guard let name = fields.text(), fields.offset - start == length else { return nil }
            names.append(name)
        }
        return names
    }

    /// The name of the transform a `\u{06}Primary` stream describes, or nil when it is broken.
    static func transformName(in bytes: [UInt8]) -> String? {
        var fields = DataSpaceFields(bytes)
        guard let length = fields.long(), fields.long() != nil, fields.text() != nil, fields.offset == length else {
            return nil
        }
        return fields.text()
    }

    /// The `EncryptionBlockSize` of a `\u{06}Primary` stream (2.1.9), after the three versions and the cipher's name.
    static func encryptionBlockSize(in bytes: [UInt8]) -> Int? {
        var fields = DataSpaceFields(bytes)
        guard fields.long() != nil, fields.long() != nil, fields.text() != nil, fields.text() != nil,
            (0..<3).allSatisfy({ _ in fields.long() != nil }), fields.skipUTF8()
        else { return nil }
        return fields.long()
    }
}

/// Reads numbers and strings one after the other, never past the end.
private struct DataSpaceFields {
    private let bytes: [UInt8]
    private(set) var offset = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    mutating func long() -> Int? {
        guard let value = bytes.littleEndian(UInt32.self, at: offset) else { return nil }
        offset += 4
        return Int(value)
    }

    mutating func text() -> String? {
        guard let length = long(), length.isMultiple(of: 2), length <= bytes.count - offset,
            length.rounded(upTo: 4) <= bytes.count - offset
        else { return nil }
        let units = (0..<(length / 2)).compactMap { bytes.littleEndian(UInt16.self, at: offset + $0 * 2) }
        offset += length.rounded(upTo: 4)
        return String(decoding: units, as: UTF16.self)
    }

    /// Passes over a UTF-8 string, padded to four bytes (2.1.3); false when it does not fit.
    mutating func skipUTF8() -> Bool {
        guard let length = long(), length.rounded(upTo: 4) <= bytes.count - offset else { return false }
        offset += length.rounded(upTo: 4)
        return true
    }
}
