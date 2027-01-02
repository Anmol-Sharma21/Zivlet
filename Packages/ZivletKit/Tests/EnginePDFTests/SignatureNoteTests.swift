import EngineTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EnginePDF

/// A signature covers the exact bytes of its file, so every job that writes a PDF anew ends it. The job still runs,
/// and its result says so.
@Suite("A signed PDF's signature is said to be lost")
struct SignatureNoteTests {
    @Test(arguments: [
        PDFToolSpec.split(.ranges("1")), .compress(.lossless), .compress(.light), .compress(.fitUnder(bytes: 1_000)),
    ])
    func splitAndCompressSaySo(tool: PDFToolSpec) async throws {
        let rig = try PDFToolRig()
        #expect(try await rig.prepare(tool, signed(in: rig)).notes.contains(.signaturesBroken))
        #expect(try await !rig.prepare(tool, unsigned(in: rig)).notes.contains(.signaturesBroken))
    }

    @Test func aMergeSaysSoWhicheverFileIsSigned() async throws {
        let rig = try PDFToolRig()
        let (signed, unsigned) = (try signed(in: rig), try unsigned(in: rig))
        for pair in [(signed, unsigned), (unsigned, signed)] {
            let merge = PDFToolSpec.merge(others: [try PDFToolRig.item(pair.1)])
            #expect(try await rig.prepare(merge, pair.0).notes.contains(.signaturesBroken))
        }
    }

    @Test func lockAndUnlockSaySo() async throws {
        let (tools, rig) = (try PDFToolRig(), try ProtectRig())
        let password = JobSecret(utf8: randomPassword())
        let locked = try await rig.run(try signed(in: tools), .lock(nil), JobSecrets(newUser: password))
        #expect(locked.notes == [.signaturesBroken])
        let unlocked = try await ProtectRig().run(locked.output.url, .unlock, JobSecrets(input: password))
        #expect(unlocked.notes == [.signaturesBroken])
    }

    private func signed(in rig: PDFToolRig) throws -> URL {
        try PDFFixtures.leading(.signedCatalog, in: rig.dir.url, name: "signed.pdf")
    }

    private func unsigned(in rig: PDFToolRig) throws -> URL {
        try PDFFixtures.leading(.fieldTree, in: rig.dir.url, name: "unsigned.pdf")
    }
}
