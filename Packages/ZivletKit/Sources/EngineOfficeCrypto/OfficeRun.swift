import Foundation
import ZivletCore
import ZivletEngineKit

/// One step of a job, on one thread from start to end. `write` copies the user's file to a private one
/// (`PrivateInput`) and works on that; `verify` reads the same copy and removes it. When `write` fails it is
/// removed at once; after a cancel between the two, or a crash, the staging clean-up takes it.
struct OfficeRun: Sendable {
    let stage: OfficeStage
    let staged: URL
    let secrets: JobSecrets?
    let parameters: AgileEncryptor.Parameters

    /// Writes the staged file and returns its size.
    func write(progress: ProgressSink, isCancelled: @escaping @Sendable () -> Bool) throws(JobError) -> Int {
        let output = try OfficeStagedFile(staged)
        let limit = stage.mode == .lock ? OfficeLimits.packageBytes : OfficeLimits.containerBytes
        let copy = try copyOfInput(limit: limit, isCancelled)
        do {
            let input = try copied(copy, limit: limit)
            switch stage.mode {
            case .lock: try lock(input, to: output, progress, isCancelled)
            case .unlock: try unlock(input, to: output, progress, isCancelled)
            case .change: try change(input, to: output, progress, isCancelled)
            }
            return try output.close()
        } catch {
            // The job's own error says more than one from here would; the staging folder is removed after it anyway.
            try? remove(copy)
            throw error
        }
    }

    private func copyOfInput(limit: Int, _ isCancelled: () -> Bool) throws(JobError) -> PrivateFile {
        let place = try PrivateInput.claim(for: staged, byteCount: OfficeEngine.size(of: stage.source))
        do {
            return try PrivateFile.copy(of: stage.source, to: place, limit: limit, isCancelled: isCancelled)
        } catch {
            try? PrivateInput.removeAway(for: staged)
            throw OfficeEngine.jobError(error)
        }
    }

    func remove(_ copy: PrivateFile) throws(JobError) {
        do { try copy.remove() } catch { throw OfficeEngine.jobError(error) }
        try PrivateInput.removeAway(for: staged)
    }

    /// The copy's bytes, if it is still what pre-flight found.
    func copied(_ copy: PrivateFile, limit: Int) throws(JobError) -> Data {
        let input = try OfficeEngine.mapped { () throws(OfficeCryptoError) in
            do throws(CFBError) { return try copy.mapped(limit: limit) } catch { throw .container(error) }
        }
        try OfficeEngine.check(stage.mode, takes: OfficeEngine.protection(OfficeProbe.classify(FileBytes(input))))
        return input
    }

    private func lock(
        _ input: Data, to output: OfficeStagedFile, _ progress: ProgressSink, _ isCancelled: @escaping () -> Bool
    ) throws(JobError) {
        let password = try Self.utf16(secrets?.newUser)
        try OfficeEngine.mapped { () throws(OfficeCryptoError) in
            let writer = try EncryptedPackageWriter(
                packageBytes: input.count, password: password, to: output.file, parameters: parameters,
                isCancelled: isCancelled)
            try MappedInput(bytes: input).write(
                to: ProgressStream(writer.encryptor, total: input.count, progress: progress))
            try writer.finish()
        }
    }

    private func unlock(
        _ input: Data, to output: OfficeStagedFile, _ progress: ProgressSink, _ isCancelled: @escaping () -> Bool
    ) throws(JobError) {
        let package = try open(FileBytes(input), with: secrets?.input, isCancelled)
        try OfficeEngine.mapped { () throws(OfficeCryptoError) in
            try package.write(
                to: ProgressStream(PlainFileSink(output.file), total: package.byteCount, progress: progress),
                isCancelled: isCancelled)
        }
    }

    /// Each segment goes from the old key straight to the new one, so no plaintext reaches the disk.
    private func change(
        _ input: Data, to output: OfficeStagedFile, _ progress: ProgressSink, _ isCancelled: @escaping () -> Bool
    ) throws(JobError) {
        let newPassword = try Self.utf16(secrets?.newUser)
        let package = try open(FileBytes(input), with: secrets?.input, isCancelled)
        try OfficeEngine.mapped { () throws(OfficeCryptoError) in
            let writer = try EncryptedPackageWriter(
                packageBytes: package.byteCount, password: newPassword, to: output.file, parameters: parameters,
                isCancelled: isCancelled)
            try package.write(
                to: ProgressStream(writer.encryptor, total: package.byteCount, progress: progress),
                isCancelled: isCancelled)
            try writer.finish()
        }
    }

    /// Opens a locked file with the typed password, then its NFC and NFD forms. There is no count of
    /// wrong attempts.
    func open(
        _ input: FileBytes, with typed: JobSecret?, _ isCancelled: () -> Bool
    ) throws(JobError) -> OpenedPackage {
        guard let typed else { throw .passwordRequired }
        let locked = try OfficeEngine.mapped { () throws(OfficeCryptoError) in
            let reader: CFBReader
            do throws(CFBError) { reader = try CFBReader(input) } catch { throw .container(error) }
            return try LockedPackage(reader)
        }
        return try Self.open(locked, with: typed, isCancelled)
    }

    static func open(
        _ locked: LockedPackage, with typed: JobSecret, _ isCancelled: () -> Bool,
        passed: (OpeningStep) -> Void = { _ in }
    ) throws(JobError) -> OpenedPackage {
        var opened: OpenedPackage?
        try PasswordForms.eachForm(of: typed) { form throws(JobError) in
            let password = try utf16(form)
            do throws(OfficeCryptoError) {
                opened = try locked.open(password, isCancelled: isCancelled, passed: passed)
                return true
            } catch {
                guard error == .wrongPassword else { throw OfficeEngine.jobError(error) }
                return false
            }
        }
        guard let opened else { throw .wrongPassword }
        return opened
    }

    /// The password as Office hashes it, in a buffer of its own that is wiped when it goes.
    static func utf16(_ secret: JobSecret?) throws(JobError) -> SecureBytes {
        guard let secret, !secret.isEmpty, let bytes = secret.withBytes({ SecureBytes(utf16: $0) }) else {
            throw .internalInvariant(OfficeEngine.passwordMessage)
        }
        return bytes
    }
}
