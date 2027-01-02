import ArchiveTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

extension ArchiveRig {
    func protect(_ source: URL, _ mode: ProtectSpec.Mode, _ secrets: JobSecrets, cipher: ZipCipher = .aes256)
        async throws -> Done
    {
        try await run(source, .zip, .protect(ProtectSpec(mode: mode, cipher: cipher)), secrets: secrets)
    }

    func lock(_ source: URL, _ password: String, cipher: ZipCipher = .aes256) async throws -> URL {
        let secrets = JobSecrets(newUser: JobSecret(utf8: password))
        return try await protect(source, .lock(nil), secrets, cipher: cipher).output.url
    }

    func unlock(_ source: URL, _ password: String) async throws -> Done {
        try await protect(source, .unlock, JobSecrets(input: JobSecret(utf8: password)))
    }
}

/// A password for one test only.
func testPassword() -> String { "zv-" + UUID().uuidString }

enum ZipSample {
    static let text = Data(String(repeating: "Zivlet keeps every line. ", count: 9_000).utf8)
    static let noise = Data.noise(300_000)
    static let entries: [TestEntry] = [
        .folder("d", mode: 0o750), .file("d/a.txt", text, mode: 0o600), .file("b.bin", noise, mode: 0o755),
        .file("s.txt", "tiny"), .file("none", Data()), .symlink("l", to: "d/a.txt"), .folder("empty"),
    ]
    static let files = ["d/a.txt": text, "b.bin": noise, "s.txt": Data("tiny".utf8)]
}

@Suite struct ZipLockTests {
    private let rig: ArchiveRig
    private let password = testPassword()

    init() throws { rig = try ArchiveRig() }

    private func plain() throws -> URL { try rig.archive("plain.zip", .zip, ZipSample.entries) }

    @Test func everyFileIsAES256ByAnIndependentReading() async throws {
        let zip = try ZipDirectory(try await rig.lock(try plain(), password))
        #expect(zip.entries.map(\.path) == ["d/", "d/a.txt", "b.bin", "s.txt", "none", "empty/", "l"])
        for (path, data) in ZipSample.files {
            let entry = try #require(zip[path])
            let field = try #require(WinZipAESOracle.Field(entry))
            #expect(entry.isEncrypted && entry.method == 99 && field.strength == 3, "\(path)")
            // libarchive leaves the CRC out of small entries, where it would give their contents away.
            #expect(field.version == (data.count < 20 ? 2 : 1), "\(path)")
            #expect(field.method == (path == "d/a.txt" ? 8 : 0), "\(path)")
            #expect(try WinZipAESOracle.decrypt(entry, in: zip, password: password) == data, "\(path)")
            #expect(throws: WinZipAESOracle.Refused(reason: .wrongPassword)) {
                try WinZipAESOracle.decrypt(entry, in: zip, password: "other")
            }
        }
    }

    @Test(arguments: [ZipCipher.aes256, .zipCryptoWeak])
    func itOpensWithItsPasswordAndNoOther(cipher: ZipCipher) async throws {
        let locked = try await rig.lock(try plain(), password, cipher: cipher)
        #expect(throws: JobError.passwordRequired) { try readAll(locked, as: .zip) }
        #expect(throws: JobError.wrongPassword) { try readAll(locked, as: .zip, password: JobSecret(utf8: "no")) }
        let entries = try readAll(locked, as: .zip, password: JobSecret(utf8: password))
        #expect(entries.map(\.mode) == [0o750, 0o600, 0o755, 0o644, 0o644, 0o755, 0o777])
        #expect(entries.allSatisfy { $0.modified == 1_700_000_000 })
        #expect(entries.first { $0.kind == .symlink }?.link == "d/a.txt")
        for (path, data) in ZipSample.files { #expect(entries.first { $0.path == path }?.data == data) }
    }

    @Test(arguments: [ZipCipher.aes256, .zipCryptoWeak])
    func theSystemsOwnLibraryReadsIt(cipher: ZipCipher) async throws {
        let locked = try await rig.lock(try plain(), password, cipher: cipher)
        let entries = try SystemLibarchive.read(locked, password: password)
        for (path, data) in ZipSample.files { #expect(entries[path] == data, "\(path)") }
        #expect(throws: SystemLibarchive.Failed.self) { try SystemLibarchive.read(locked, password: "no") }
    }

    @Test func theWeakCipherIsOnlyUsedWhenAsked() async throws {
        #expect(ProtectSpec(mode: .lock(nil)).cipher == .aes256)
        let weak = try ZipDirectory(try await rig.lock(try plain(), password, cipher: .zipCryptoWeak))
        let entry = try #require(weak["d/a.txt"])
        #expect(entry.isEncrypted && entry.method == 8 && ZipCryptoOracle.passesCheck(password, entry, in: weak))
    }

    /// Old tools disagree about the bytes of anything but English letters.
    @Test func theWeakCipherTakesOnlyASCIIPasswords() async throws {
        await #expect(throws: JobError.unsupportedInput(.badPassword)) {
            try await rig.lock(try plain(), "caf\u{E9}", cipher: .zipCryptoWeak)
        }
        _ = try await rig.lock(try plain(), "caf\u{E9}")
    }

    @Test func whatCannotBeLockedSaysWhy() async throws {
        let locked = try await rig.lock(try plain(), password)
        await #expect(throws: JobError.alreadyEncrypted) { try await rig.lock(locked, password) }
        await #expect(throws: JobError.passwordRequired) {
            try await rig.protect(try plain(), .lock(nil), JobSecrets())
        }
        // The format encrypts contents: with none, the result would call itself locked and be open.
        let empty = try rig.archive("e.zip", .zip, [.folder("d"), .file("none", Data()), .symlink("l", to: "d")])
        await #expect(throws: JobError.unsupportedInput(.nothingToLock)) { try await rig.lock(empty, password) }
    }

    @Test func verifyRefusesAnOutputThatIsNotLocked() async throws {
        let secrets = JobSecrets(newUser: JobSecret(utf8: password))
        let done = try await rig.protect(try plain(), .lock(nil), secrets)
        try Data(contentsOf: try plain()).write(to: done.output.url)
        let refusal = JobError.verificationFailed(ArchiveEngine.verifyMessage)
        await #expect(throws: refusal) {
            try await rig.engine.verify(done.output, plan: done.plan, secrets: secrets)
        }
        let weak = try await rig.protect(try plain(), .lock(nil), secrets, cipher: .zipCryptoWeak)
        try Data(contentsOf: weak.output.url).write(to: done.output.url)
        await #expect(throws: refusal) {
            try await rig.engine.verify(done.output, plan: done.plan, secrets: secrets)
        }
    }

    @Test func aPlanToLockATarIsNotRun() async throws {
        let secrets = JobSecrets(newUser: JobSecret(utf8: password))
        let stage = ArchiveStage(source: try plain(), sourceFormat: .zip, work: .lock(.aes256))
        let plan = try ExecutionPlan(
            engine: .archive, stages: [.archive(stage)], stageWeights: [1], lanes: [.cpu], outputFormat: .tar,
            stagedFile: try rig.file("staged.tar", Data()))
        await #expect(throws: JobError.internalInvariant(ArchiveEngine.planMessage)) {
            try await rig.engine.execute(plan, context: ExecutionContext(), secrets: secrets)
        }
    }

    @Test func namesAreComposedAfterLockUnlockAndChange() async throws {
        let source = try rig.archive("n.zip", .zip, [.file("cafe\u{301}.txt"), .symlink("l", to: "cafe\u{301}.txt")])
        let locked = try await rig.lock(source, password)
        let unlocked = try await rig.unlock(locked, password).output.url
        let both = JobSecrets(input: JobSecret(utf8: password), newUser: JobSecret(utf8: testPassword()))
        let changed = try await rig.protect(locked, .changePassword, both).output.url
        for url in [locked, unlocked, changed] {
            let bytes = try Data(contentsOf: url)
            #expect(bytes.range(of: Data("caf\u{E9}.txt".utf8)) != nil)
            #expect(bytes.range(of: Data("e\u{301}".utf8)) == nil)
            #expect(try ZipDirectory(url).entries.first?.isUTF8 == true)
        }
    }
}

@Suite struct ZipUnlockTests {
    private let rig: ArchiveRig
    private let password = testPassword()

    init() throws { rig = try ArchiveRig() }

    private func locked(_ name: String, _ password: String, _ entries: [TestEntry], weak: Bool = false) throws -> URL {
        try rig.archive(name, weak ? .zipCrypto(password: password) : .zipAES(password: password), entries)
    }

    private func files(_ url: URL) throws -> [String: Data] {
        Dictionary(uniqueKeysWithValues: try readAll(url, as: .zip).map { ($0.path, $0.data) })
    }

    @Test(arguments: [true, false]) func theContentsComeOutPlain(weak: Bool) async throws {
        let source = try locked("s.zip", password, ZipSample.entries, weak: weak)
        let done = try await rig.unlock(source, password)
        #expect(try ZipDirectory(done.output.url).entries.allSatisfy { !$0.isEncrypted })
        #expect(try readAll(done.output.url, as: .zip).map(\.path).count == ZipSample.entries.count)
        let found = try files(done.output.url)
        for (path, data) in ZipSample.files { #expect(found[path] == data, "\(path)") }
        #expect(done.output.skipped == nil)
    }

    /// The typed password is tried for every entry, and the ones that fail are listed.
    @Test func filesWithAnotherPasswordAreLeftOutAndCounted() async throws {
        let other = testPassword()
        let source = try rig.file(
            "two.zip",
            try ZipDirectory.joined([
                try locked("1.zip", other, [.file("theirs.txt", ZipSample.text)]),
                try locked("2.zip", password, [.file("mine.txt", "mine")]),
                try rig.archive("3.zip", .zip, [.file("open.txt", "open")]),
                try locked("4.zip", other, [.file("weak.bin", "theirs")], weak: true),
                try locked("5.zip", password, [.file("last.txt", "last")], weak: true),
            ]))
        let done = try await rig.unlock(source, password)
        #expect(
            try files(done.output.url)
                == ["mine.txt": Data("mine".utf8), "open.txt": Data("open".utf8), "last.txt": Data("last".utf8)])
        #expect(done.output.skipped == SkippedItems([.otherPassword: 2]))
        let refused = await #expect(throws: JobError.self) { try await rig.unlock(source, "neither") }
        #expect(ArchiveRig.refusals(isWeak: true).contains(refused))
    }

    /// The password passes the one-byte check of a file that has another, and the noise only shows at its end, when
    /// most of the file is already written.
    @Test func aFileThatOnlySeemsToOpenIsLeftOutToo() async throws {
        let weak = try locked("1.zip", testPassword(), [.file("theirs.png", ZipSample.noise)], weak: true)
        let zip = try ZipDirectory(weak)
        let entry = try #require(zip.entries.first)
        let seeming = try #require(
            (0..<5_000).lazy.map { "guess \($0)" }.first { ZipCryptoOracle.passesCheck($0, entry, in: zip) })
        let source = try rig.file(
            "two.zip", try ZipDirectory.joined([weak, try locked("2.zip", seeming, [.file("mine.txt", "mine")])]))
        let done = try await rig.unlock(source, seeming)
        #expect(try files(done.output.url) == ["mine.txt": Data("mine".utf8)])
        #expect(done.output.skipped == SkippedItems([.otherPassword: 1]))
        // One in 256 wrong passwords gets that far, and a damaged file looks the same: nobody can tell which it is.
        await #expect(throws: JobError.unsupportedInput(.damagedOrOtherPassword)) {
            try await rig.unlock(weak, seeming)
        }
    }

    @Test func aPasswordTypedInTheOtherUnicodeFormOpensIt() async throws {
        let composed = "caf\u{E9}-" + UUID().uuidString
        let source = try locked("s.zip", composed, [.file("a", "data")])
        let typed = composed.decomposedStringWithCanonicalMapping
        #expect(try files(try await rig.unlock(source, typed).output.url) == ["a": Data("data".utf8)])
    }

    @Test func eachRefusalHasItsOwnAnswer() async throws {
        let source = try locked("s.zip", password, [.file("a", "data")])
        await #expect(throws: JobError.passwordRequired) { try await rig.protect(source, .unlock, JobSecrets()) }
        await #expect(throws: JobError.wrongPassword) { try await rig.unlock(source, "wrong") }
        let plain = try rig.archive("p.zip", .zip, [.file("a")])
        await #expect(throws: JobError.unsupportedInput(.notLocked)) { try await rig.unlock(plain, password) }
        let strong = try rig.file("strong.zip", ZipBytes([.strong("a")]).data())
        await #expect(throws: JobError.unsupportedEncryption) { try await rig.unlock(strong, password) }
    }

    /// The old encryption cannot tell damage from another password; the files that did open show that it is no simple
    /// mistake. Unlock leaves the file out, as nothing else can be done for it, and the others stop.
    @Test func aDamagedWeakFileBesideOthersIsNotCalledAWrongPassword() async throws {
        let files: [TestEntry] = [.file("a", "first"), .file("b.bin", .noise(90_000)), .file("c", "last")]
        let source = try locked("weak.zip", password, files, weak: true)
        let middle = try #require(try ZipDirectory(source)["b.bin"]).payload
        try Data(contentsOf: source).flipped(at: middle.lowerBound + 50_000).write(to: source)
        let done = try await rig.unlock(source, password)
        #expect(try self.files(done.output.url) == ["a": Data("first".utf8), "c": Data("last".utf8)])
        #expect(done.output.skipped == SkippedItems([.otherPassword: 1]))
        let secrets = JobSecrets(input: JobSecret(utf8: password), newUser: JobSecret(utf8: testPassword()))
        await #expect(throws: JobError.unsupportedInput(.damagedOrOtherPassword)) {
            try await rig.protect(source, .changePassword, secrets)
        }
        await #expect(throws: JobError.unsupportedInput(.damagedOrOtherPassword)) {
            try await rig.convert(source, .zip, to: .tar, secrets: JobSecrets(input: JobSecret(utf8: password)))
        }
    }

    /// Nothing else in the ZIP shows that the password is right, and asking for it again would never end.
    @Test func aDamagedWeakFileAloneIsNotCalledAWrongPassword() async throws {
        let source = try locked("weak.zip", password, [.file("b.bin", .noise(90_000))], weak: true)
        let payload = try #require(try ZipDirectory(source)["b.bin"]).payload
        try Data(contentsOf: source).flipped(at: payload.lowerBound + 50_000).write(to: source)
        let refusal = JobError.unsupportedInput(.damagedOrOtherPassword)
        await #expect(throws: refusal) { try await rig.unlock(source, password) }
        func secrets() -> JobSecrets { JobSecrets(input: JobSecret(utf8: password)) }
        await #expect(throws: refusal) { try await rig.convert(source, .zip, to: .tar, secrets: secrets()) }
        await #expect(throws: refusal) { try await rig.extract(source, .zip, secrets: secrets()) }
    }

    @Test func aDamagedFileIsNotTheWrongPassword() async throws {
        let source = try locked("s.zip", password, [.file("a.bin", ZipSample.noise)])
        var bytes = try Data(contentsOf: source)
        bytes[150_000] ^= 0xFF
        try bytes.write(to: source)
        await #expect(throws: JobError.unsupportedInput(.archiveDamaged)) {
            try await rig.unlock(source, password)
        }
    }

    @Test func aLockedBombIsStopped() async throws {
        let source = try locked("bomb.zip", password, [.file("a", Data(count: 200_000_000))])
        await #expect(throws: JobError.unsupportedInput(.archiveBomb)) { try await rig.unlock(source, password) }
    }
}

@Suite struct ZipChangeTests {
    private let rig: ArchiveRig
    private let old = testPassword()
    private let new = testPassword()

    init() throws { rig = try ArchiveRig() }

    private func change(_ source: URL, from old: String) async throws -> URL {
        let secrets = JobSecrets(input: JobSecret(utf8: old), newUser: JobSecret(utf8: new))
        return try await rig.protect(source, .changePassword, secrets).output.url
    }

    /// A file that had no password gets one: the whole archive has the new password afterwards.
    @Test(arguments: [true, false]) func theNewPasswordOpensEverythingAndTheOldNothing(weak: Bool) async throws {
        let locked = try rig.archive(
            "1.zip", weak ? .zipCrypto(password: old) : .zipAES(password: old), ZipSample.entries)
        let open = try rig.archive("2.zip", .zip, [.file("open.txt", "open")])
        let source = try rig.file("s.zip", try ZipDirectory.joined([locked, open]))
        let changed = try await change(source, from: old)
        let zip = try ZipDirectory(changed)
        for (path, data) in ZipSample.files.merging(["open.txt": Data("open".utf8)], uniquingKeysWith: { $1 }) {
            let entry = try #require(zip[path])
            #expect(try WinZipAESOracle.decrypt(entry, in: zip, password: new) == data)
        }
        #expect(throws: JobError.wrongPassword) { try readAll(changed, as: .zip, password: JobSecret(utf8: old)) }
    }

    /// Leaving a file out would lose it from an archive that is meant to replace the old one.
    @Test func aFileWithAnotherPasswordStopsTheChange() async throws {
        let mine = try rig.archive("1.zip", .zipAES(password: old), [.file("a", "a")])
        let theirs = try rig.archive("2.zip", .zipAES(password: testPassword()), [.file("b", "b")])
        let source = try rig.file("s.zip", try ZipDirectory.joined([mine, theirs]))
        await #expect(throws: JobError.unsupportedInput(.damagedOrOtherPassword)) {
            try await change(source, from: old)
        }
        await #expect(throws: JobError.wrongPassword) { try await change(source, from: "neither") }
        let plain = try rig.archive("p.zip", .zip, [.file("a")])
        await #expect(throws: JobError.unsupportedInput(.notLocked)) { try await change(plain, from: old) }
    }

    @Test func bothPasswordsAreNeeded() async throws {
        let source = try rig.archive("1.zip", .zipAES(password: old), [.file("a", "a")])
        for secrets in [JobSecrets(input: JobSecret(utf8: old)), JobSecrets(newUser: JobSecret(utf8: new))] {
            await #expect(throws: JobError.passwordRequired) {
                try await rig.protect(source, .changePassword, secrets)
            }
        }
    }
}
