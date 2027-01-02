import Foundation

/// The entry point for fuzzing: everything Zivlet does with a hostile Office file, the decryption
/// included. It takes any bytes and always gives an answer. libFuzzer calls it through
/// `Fuzz/cfb/LLVMFuzzerEntry.swift`, the unit tests with seeded mutations, and `zivlet-cfb-fuzz` with saved files.
public enum FuzzTarget {
    /// What became of the bytes.
    public enum Outcome: Int, CaseIterable, Sendable {
        case notEncryptedPackage, plain, agile, standard, irm, unsupported, damaged, tooLarge, unreadable
    }

    struct Report {
        let outcome: Outcome
        /// What opening it came to; nil when its container or its encryption data was refused before any password,
        /// or it asks for too many rounds.
        let opening: Result<Int, OfficeCryptoError>?
    }

    /// The seeds are locked with the empty password, so that a mutated one still gets to its HMAC and its package.
    static let passwordText: [UInt8] = []
    /// The most rounds run here, where a file may ask for 10,000,000: a fuzzer wants many files a second.
    private static let mostRounds = 100_000

    /// The outcome's raw value.
    public static func run(_ bytes: [UInt8]) -> Int { examine(bytes, into: NoSink()).outcome.rawValue }

    /// Gives `sink` the package when the bytes open.
    static func examine(_ bytes: [UInt8], into sink: some LargeStreamSink) -> Report {
        let file = FileBytes(Data(bytes))
        // The inner formats on their own too: a mutation rarely gets through a whole container to them.
        _ = try? EncryptionInfoReader.read(bytes)
        _ = DataSpaces.dataSpaceNames(inMap: bytes)
        _ = DataSpaces.transformName(in: bytes)
        try? PackageCheck.check(file, isCancelled: { false })
        let outcome = outcome(OfficeProbe.classify(file))
        // As the engine does: what the probe refuses is never opened.
        let isLocked = outcome == .agile || outcome == .standard
        let locked = (isLocked ? try? CFBReader(file) : nil).flatMap { try? LockedPackage($0) }.flatMap {
            $0.rounds <= mostRounds ? $0 : nil
        }
        return Report(
            outcome: outcome,
            opening: locked.map { package in
                Result { () throws(OfficeCryptoError) -> Int in try open(package, into: sink) }
            })
    }

    private static func open(
        _ package: LockedPackage, into sink: some LargeStreamSink
    ) throws(OfficeCryptoError) -> Int {
        let opened = try package.open(SecureBytes(passwordText), isCancelled: { false })
        try opened.write(to: sink, isCancelled: { false })
        return opened.byteCount
    }

    private static func outcome(_ result: OfficeProbe.Result) -> Outcome {
        switch result {
        case .plain: .plain
        case .agile: .agile
        case .standard: .standard
        case .irm: .irm
        case .unsupported: .unsupported
        case .notEncryptedPackage: .notEncryptedPackage
        case .damaged: .damaged
        case .tooLarge: .tooLarge
        case .unreadable: .unreadable
        }
    }
}

private final class NoSink: LargeStreamSink {
    func write(_ bytes: UnsafeRawBufferPointer) {}
}
