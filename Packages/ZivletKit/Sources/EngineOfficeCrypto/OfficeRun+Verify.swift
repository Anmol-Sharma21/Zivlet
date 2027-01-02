import Foundation
import ZivletCore
import ZivletEngineKit

/// The check before the result takes its place: what the output holds, opened with the job's password, is
/// byte for byte what the input held. It reads the private copy, so a file the user edits meanwhile changes nothing.
extension OfficeRun {
    private static let zipSignature: [UInt8] = [0x50, 0x4B, 3, 4]

    func verify(isCancelled: @escaping @Sendable () -> Bool) throws(JobError) {
        let copy = PrivateFile.own(PrivateInput.place(for: staged))
        let result = Result { () throws(JobError) in try compare(copy, isCancelled) }
        // After a good result only the empty staging folder is removed, so the copy must be gone by then.
        try remove(copy)
        try result.get()
    }

    private func compare(_ copy: PrivateFile, _ isCancelled: () -> Bool) throws(JobError) {
        do throws(JobError) {
            let input = try copied(copy, limit: OfficeLimits.containerBytes)
            let output = try staging()
            let key = try OfficeEngine.mapped { () throws(OfficeCryptoError) in try SecureBytes.random(Digest.keyBytes)
            }
            guard try digestOfInput(input, key, isCancelled).matches(digestOfOutput(output, key, isCancelled)) else {
                throw .verificationFailed(OfficeEngine.verifyMessage)
            }
        } catch {
            throw error == .cancelled ? error : .verificationFailed(OfficeEngine.verifyMessage)
        }
    }

    /// The result is only read, never mapped: its volume may be one where others can shorten it.
    private func staging() throws(JobError) -> FileBytes {
        do { return try FileBytes(reading: staged, limit: OfficeLimits.containerBytes) } catch {
            throw OfficeEngine.jobError(error)
        }
    }

    private func digestOfInput(
        _ input: Data, _ key: SecureBytes, _ isCancelled: () -> Bool
    ) throws(JobError) -> SecureBytes {
        switch stage.mode {
        case .lock: try Digest.of(FileBytes(input), key: key)
        case .unlock, .change:
            try Digest.of(
                open(FileBytes(input), with: secrets?.input, isCancelled), key: key, isCancelled)
        }
    }

    private func digestOfOutput(
        _ output: FileBytes, _ key: SecureBytes, _ isCancelled: () -> Bool
    ) throws(JobError) -> SecureBytes {
        switch stage.mode {
        case .lock, .change:
            return try Digest.of(open(output, with: secrets?.newUser, isCancelled), key: key, isCancelled)
        case .unlock:
            guard (try? output.bytes(at: 0, count: Self.zipSignature.count)) == Self.zipSignature else {
                throw .verificationFailed(OfficeEngine.verifyMessage)
            }
            return try Digest.of(output, key: key)
        }
    }

    /// A package's HMAC under a key made for this check, which says nothing about the document afterwards.
    private final class Digest: LargeStreamSink {
        static let keyBytes = 64
        private let hmac: HMACStream

        private init(_ key: SecureBytes) { hmac = HMACStream(.sha512, key: key) }

        func write(_ bytes: UnsafeRawBufferPointer) { hmac.update(bytes) }

        static func of(_ package: FileBytes, key: SecureBytes) throws(JobError) -> SecureBytes {
            let digest = Digest(key)
            try OfficeEngine.mapped { () throws(OfficeCryptoError) in try package.write(to: digest) }
            return SecureBytes(digest.hmac.finish())
        }

        static func of(
            _ package: OpenedPackage, key: SecureBytes, _ isCancelled: () -> Bool
        ) throws(JobError) -> SecureBytes {
            let digest = Digest(key)
            try OfficeEngine.mapped { () throws(OfficeCryptoError) in
                try package.write(to: digest, isCancelled: isCancelled)
            }
            return SecureBytes(digest.hmac.finish())
        }
    }
}
