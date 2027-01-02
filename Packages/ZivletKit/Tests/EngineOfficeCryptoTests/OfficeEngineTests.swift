import Foundation
import OfficeTestSupport
import Synchronization
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineOfficeCrypto

/// A claimed staged file and the engine, with fewer hash rounds than the product's unless asked.
struct OfficeRig {
    let dir: TempDir
    let staged: URL
    let job = JobID()
    let engine: OfficeEngine

    init(ext: String = "docx", engine: OfficeEngine = OfficeEngine(parameters: Agile.fast)) throws {
        dir = try TempDir(prefix: "zivlet-office")
        staged = try dir.folder(".zivlet-\(job)").appending(path: "staged.\(ext)")
        try Data().write(to: staged)
        self.engine = engine
    }

    func source(_ bytes: Data, _ name: String = "Report.docx") throws -> URL {
        let url = dir.url.appending(path: name)
        try bytes.write(to: url)
        return url
    }

    func plan(_ source: URL, _ mode: ProtectSpec.Mode, _ format: FormatID = .docx) async throws -> ExecutionPlan {
        let item = try InputItem(url: source, format: format, byteCount: 1)
        let request = try JobRequest(
            id: job, input: item, operation: .protect(ProtectSpec(mode: mode)), destination: dir.url)
        return try await engine.prepare(request, workspace: JobWorkspace(job: job, stagedFile: staged))
    }

    /// Prepares, runs and checks one job, and gives what the staged file then holds.
    func run(
        _ source: URL, _ mode: ProtectSpec.Mode, _ secrets: JobSecrets, _ format: FormatID = .docx
    ) async throws -> Data {
        let plan = try await plan(source, mode, format)
        let output = try await engine.execute(plan, context: ExecutionContext(), secrets: secrets)
        try await engine.verify(output, plan: plan, secrets: secrets)
        let bytes = try Data(contentsOf: staged)
        #expect(output == StagedOutput(format: format, url: staged, byteCount: Int64(bytes.count)))
        #expect(try stagingFiles() == [staged.lastPathComponent], "only the result is left")
        return bytes
    }

    func stagingFiles() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: staged.deletingLastPathComponent().path).sorted()
    }

    /// A failed step leaves the claimed file as it was and no copy of the input.
    func expectNothingWritten() throws {
        #expect(try Data(contentsOf: staged).isEmpty)
        #expect(try stagingFiles() == [staged.lastPathComponent])
    }
}

func newPassword(_ prefix: String = "पास") -> JobSecret { JobSecret(utf8: prefix + UUID().uuidString) }

/// What a locked file holds, read with our own reader.
func opened(_ bytes: Data, _ password: JobSecret) throws -> Data {
    let secret = try OfficeRun.utf16(password)
    let sink = MemorySink()
    try LockedPackage(CFBReader(FileBytes(bytes))).open(secret, isCancelled: { false })
        .write(to: sink, isCancelled: { false })
    return sink.bytes
}

@Suite("Office engine")
struct OfficeEngineTests {
    private let package = OOXMLFixtures.docx.package(.small)

    @Test(arguments: [
        (OOXMLFixtures.docx, FormatID.docx, "docx"), (.docm, .docx, "docm"), (.xlsx, .xlsx, "xlsx"),
        (.xlsb, .xlsx, "xlsb"), (.pptx, .pptx, "pptx"),
    ])
    func everyKindLocksAndUnlocks(_ kind: OOXMLFixtures, _ format: FormatID, _ ext: String) async throws {
        let (package, password) = (kind.package(.small), newPassword())
        let lock = try OfficeRig(ext: ext)
        let locked = try await lock.run(
            lock.source(package, "In.\(ext)"), .lock(nil), JobSecrets(newUser: password), format)
        #expect(OfficeSignature.classify(locked) == .compoundFile)
        #expect(try opened(locked, password) == package)

        let unlock = try OfficeRig(ext: ext)
        let back = try await unlock.run(
            unlock.source(locked, "In.\(ext)"), .unlock, JobSecrets(input: password), format)
        #expect(back == package)
    }

    /// The system's own look at the result, and the strength the product writes.
    @Test func theProductsEngineWritesAFileTheSystemCallsEncrypted() async throws {
        let rig = try OfficeRig(engine: OfficeEngine())
        let locked = try await rig.run(rig.source(package), .lock(nil), JobSecrets(newUser: newPassword()))
        let tool = Process()
        tool.executableURL = URL(filePath: "/usr/bin/file")
        tool.arguments = ["-b", rig.staged.path]
        let pipe = Pipe()
        tool.standardOutput = pipe
        try tool.run()
        tool.waitUntilExit()
        let answer = String(bytes: try #require(try pipe.fileHandleForReading.readToEnd()), encoding: .utf8)
        #expect(answer?.hasPrefix("CDFV2 Encrypted") == true)
        guard case .agile(let descriptor) = try OfficeProbe.info(CFBReader(FileBytes(locked))) else {
            Issue.record("not Agile")
            return
        }
        #expect(descriptor.password.spinCount == 100_000)
        #expect(descriptor.keyData.keyBits == 256 && descriptor.keyData.hash == .sha512)
    }

    @Test func changeReplacesThePassword() async throws {
        let (old, new) = (newPassword(), newPassword())
        let lock = try OfficeRig()
        let locked = try await lock.run(lock.source(package), .lock(nil), JobSecrets(newUser: old))
        let change = try OfficeRig()
        let changed = try await change.run(
            change.source(locked), .changePassword, JobSecrets(input: old, newUser: new))
        #expect(try opened(changed, new) == package)
        #expect(throws: OfficeCryptoError.wrongPassword) { try opened(changed, old) }
    }

    /// Office 2007's encryption is read, and never written.
    @Test func anOffice2007FileUnlocksAndChangesToTheNewEncryption() async throws {
        let (old, new) = (newPassword(), newPassword())
        let unlock = try OfficeRig()
        let legacy = try TestContainer.standard(package, OfficeRun.utf16(old), in: unlock.dir)
        #expect(try await unlock.run(legacy, .unlock, JobSecrets(input: old)) == package)

        let change = try OfficeRig()
        let changed = try await change.run(legacy, .changePassword, JobSecrets(input: old, newUser: new))
        #expect(OfficeProbe.classify(FileBytes(changed)) == .agile)
        #expect(try opened(changed, new) == package)
    }

    @Test func thereIsNoCountOfWrongPasswords() async throws {
        let password = newPassword()
        let rig = try OfficeRig()
        let source = try TestContainer.locked(package, OfficeRun.utf16(password), in: rig.dir)
        let plan = try await rig.plan(source, .unlock)
        for _ in 0..<10 {
            await #expect(throws: JobError.wrongPassword) {
                try await rig.engine.execute(
                    plan, context: ExecutionContext(), secrets: JobSecrets(input: newPassword()))
            }
            try rig.expectNothingWritten()
        }
        #expect(try await rig.run(source, .unlock, JobSecrets(input: password)) == package)
    }

    /// Typed on a keyboard that decomposes "é", opened as Word composed it.
    @Test func thePasswordsOtherUnicodeFormsAreTriedToo() async throws {
        let text = "Café-" + UUID().uuidString
        let composed = JobSecret(utf8: text.precomposedStringWithCanonicalMapping)
        let decomposed = JobSecret(utf8: text.decomposedStringWithCanonicalMapping)
        let rig = try OfficeRig()
        let source = try TestContainer.locked(package, OfficeRun.utf16(composed), in: rig.dir)
        #expect(try await rig.run(source, .unlock, JobSecrets(input: decomposed)) == package)
    }

    /// The job works on one moment of the file: what happens to the user's file after that changes nothing.
    @Test func aFileEditedWhileItIsLockedDoesNotMatter() async throws {
        let password = newPassword()
        let rig = try OfficeRig()
        let source = try rig.source(package)
        let plan = try await rig.plan(source, .lock(nil))
        let secrets = JobSecrets(newUser: password)
        let output = try await rig.engine.execute(plan, context: ExecutionContext(), secrets: secrets)
        #expect(try rig.stagingFiles() == [".staged.docx-input", "staged.docx"])
        try Data("another document".utf8).write(to: source)
        try await rig.engine.verify(output, plan: plan, secrets: secrets)
        #expect(try opened(Data(contentsOf: rig.staged), password) == package)
    }

    @Test func aChangedResultIsNotedBeforeItIsPublished() async throws {
        let password = newPassword()
        for mode in [ProtectSpec.Mode.lock(nil), .unlock, .changePassword] {
            let rig = try OfficeRig()
            let source =
                try mode == .lock(nil)
                ? rig.source(package) : TestContainer.locked(package, OfficeRun.utf16(password), in: rig.dir)
            let plan = try await rig.plan(source, mode)
            let secrets = JobSecrets(input: password, newUser: newPassword())
            let output = try await rig.engine.execute(plan, context: ExecutionContext(), secrets: secrets)
            var bytes = try Data(contentsOf: rig.staged)
            bytes[20_000] ^= 1
            try bytes.write(to: rig.staged)
            await #expect(throws: JobError.verificationFailed(OfficeEngine.verifyMessage), "\(mode)") {
                try await rig.engine.verify(output, plan: plan, secrets: secrets)
            }
            #expect(try rig.stagingFiles() == ["staged.docx"])
        }
    }

    @Test func progressGoesUpToTheEnd() async throws {
        let seen = Mutex<[Double]>([])
        let progress = ProgressSink(interval: .zero) { step in
            seen.withLock { $0.append(step.fraction ?? -1) }
        }
        let rig = try OfficeRig()
        let plan = try await rig.plan(rig.source(OOXMLFixtures.docx.package(.wide)), .lock(nil))
        _ = try await rig.engine.execute(
            plan, context: ExecutionContext(progress: progress), secrets: JobSecrets(newUser: newPassword()))
        let steps = seen.withLock { $0 }
        #expect(steps.count >= 6 && steps == steps.sorted() && steps.last == 1)
    }

    /// Every buffer with a key, a password or the document is given back, and so zeroed, by the end of each step,
    /// whether it succeeds or not.
    @Test func noSecretOutlivesItsStep() throws {
        let rig = try OfficeRig()
        let password = newPassword()
        let source = try TestContainer.locked(package, OfficeRun.utf16(password), in: rig.dir)
        func run(_ typed: JobSecret) -> OfficeRun {
            OfficeRun(
                stage: OfficeStage(source: source, mode: .change, input: .agile), staged: rig.staged,
                secrets: JobSecrets(input: typed, newUser: newPassword()), parameters: Agile.fast)
        }
        func expectBalance(_ comment: Comment, _ step: () throws -> Void) rethrows {
            let counts = Mutex((made: 0, held: 0))
            try SecureBytes.$observer.withValue({ change in
                counts.withLock { $0 = ($0.made + max(0, change), $0.held + change) }
            }) { try step() }
            let (made, held) = counts.withLock { $0 }
            #expect(made > 10 && held == 0, comment)
        }
        expectBalance("a wrong password") {
            #expect(throws: JobError.wrongPassword) {
                try run(newPassword()).write(progress: .discard, isCancelled: { false })
            }
        }
        let good = run(password)
        try expectBalance("execute") { _ = try good.write(progress: .discard, isCancelled: { false }) }
        try expectBalance("verify") { try good.verify(isCancelled: { false }) }
    }
}
