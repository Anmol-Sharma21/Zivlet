import Foundation

/// Says what an Office file is before any password is asked for. Of a compound file it reads the header,
/// the tables, the directory, the data space map and `EncryptionInfo`; it has no password, so it never runs the slow
/// hash. It may look at the user's own file, which it reads and never maps.
enum OfficeProbe {
    enum Result: Equatable, Sendable {
        /// A ZIP package without a password.
        case plain
        case agile, standard
        /// Rights management, which no password opens.
        case irm
        /// Encrypted in a way Zivlet does not read.
        case unsupported
        /// Neither a package nor an encrypted one: an old .doc, or any other bytes.
        case notEncryptedPackage
        case damaged, tooLarge, unreadable
    }

    private static let zipSignature: [UInt8] = [0x50, 0x4B, 3, 4]

    static func classify(_ url: URL) -> Result {
        do {
            return classify(try FileBytes(reading: url, limit: OfficeLimits.containerBytes))
        } catch {
            return error == .tooLarge ? .tooLarge : .unreadable
        }
    }

    static func classify(_ file: FileBytes) -> Result {
        if (try? file.bytes(at: 0, count: zipSignature.count)) == zipSignature {
            return file.count > OfficeLimits.packageBytes ? .tooLarge : .plain
        }
        do {
            return classify(try CFBReader(file))
        } catch {
            return error == .notCompoundFile ? .notEncryptedPackage : .damaged
        }
    }

    static func classify(_ reader: CFBReader) -> Result {
        let hasPackage = reader.entry(at: [OfficeStream.package])?.kind == .stream
        let hasInfo = reader.entry(at: [OfficeStream.info])?.kind == .stream
        guard hasPackage else { return hasInfo ? .damaged : .notEncryptedPackage }
        do {
            guard hasInfo, try isPasswordEncrypted(reader) else { return .irm }
            switch try info(reader) {
            case .agile: return .agile
            case .standard: return .standard
            }
        } catch .unsupported, .certificateOnly {
            return .unsupported
        } catch {
            return .damaged
        }
    }

    static func info(_ reader: CFBReader) throws(OfficeCryptoError) -> EncryptionInfo {
        try EncryptionInfoReader.read(try stream([OfficeStream.info], of: reader))
    }

    /// The `EncryptionBlockSize` the file's transform gives, or nil when it has none.
    static func encryptionBlockSize(_ reader: CFBReader) -> Int? {
        (try? reader.smallStream(at: DataSpaces.transformPath)).flatMap(DataSpaces.encryptionBlockSize)
    }

    /// Whether the data spaces, when the file has them, name password encryption and nothing else.
    private static func isPasswordEncrypted(_ reader: CFBReader) throws(OfficeCryptoError) -> Bool {
        let mapPath = [DataSpaces.storageName, DataSpaces.mapName]
        if reader.entry(at: mapPath) != nil {
            guard let names = DataSpaces.dataSpaceNames(inMap: try stream(mapPath, of: reader)) else { throw .damaged }
            guard names.allSatisfy({ $0 == DataSpaces.passwordDataSpace }) else { return false }
        }
        if reader.entry(at: DataSpaces.transformPath) != nil {
            let transform = try stream(DataSpaces.transformPath, of: reader)
            guard let name = DataSpaces.transformName(in: transform) else { throw .damaged }
            return name == DataSpaces.passwordTransform
        }
        return true
    }

    private static func stream(_ path: [String], of reader: CFBReader) throws(OfficeCryptoError) -> [UInt8] {
        do { return try reader.smallStream(at: path) } catch { throw .container(error) }
    }
}
