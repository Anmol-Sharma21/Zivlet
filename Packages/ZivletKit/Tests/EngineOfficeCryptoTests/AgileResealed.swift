import Foundation
import TestSupport

@testable import EngineOfficeCrypto

extension Agile {
    /// A stream changed by someone who knows the password: its HMAC is right, its shape is not.
    static func resealed(
        _ package: Data, _ password: SecureBytes, hmacKeyBytes: Int = 64, _ change: (Data) -> Data
    ) throws -> (Data, AgileDescriptor) {
        let locked = try Agile.lock(package, password, Agile.fast)
        let stream = change(locked.stream)
        let decryptor = try AgileDecryptor(locked.descriptor, password: password, isCancelled: { false })
        let hmacKey = try SecureBytes.random(hmacKeyBytes)
        let hmac = HMACStream(.sha512, key: hmacKey)
        [UInt8](stream).withUnsafeBytes { hmac.update($0) }
        let integrity = try AgileIntegrity.seal(
            value: hmac.finish(), hmacKey: hmacKey, packageKey: decryptor.packageKey,
            keyData: locked.descriptor.keyData)
        return (
            stream,
            AgileDescriptor(
                keyData: locked.descriptor.keyData, integrity: integrity, password: locked.descriptor.password)
        )
    }
}

extension TestContainer {
    /// A file around any Agile stream and descriptor.
    static func agile(_ stream: Data, _ descriptor: AgileDescriptor, in dir: TempDir) throws -> URL {
        try write("Sealed.docx", in: dir) { output in
            let container = CFBWriter(output: output, version: .v3)
            try container.writeAll(stream)
            try container.finish(root: [
                .largeStream(try CFBName(OfficeStream.package)),
                .stream(try CFBName(OfficeStream.info), EncryptionInfoReader.agileStream(descriptor)),
                try DataSpaces.storage(),
            ])
        }
    }
}
