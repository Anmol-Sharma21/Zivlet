import EngineTestSupport
import Foundation
import TestSupport
import Testing

/// The shim prints nothing. Other tests in this process print their own progress, so the calls run
/// in `zivlet-pdf-probe`, a process of their own whose standard output and error are pipes this test reads.
@Suite("qpdf prints nothing")
struct QPDFSilenceTests {
    @Test(arguments: [0, 40, 128])
    func everyCallOfTheSmokeTestIsSilent(keyLength: Int) throws {
        let dir = try TempDir()
        let input =
            keyLength == 0
            ? try PDFFixtures.plain(in: dir.url)
            : try PDFFixtures.encrypted(in: dir.url, keyLength: keyLength, user: "u-pass", owner: "o-pass")
        let folder = try dir.folder("out")

        let run = try PDFProbe.run(
            input, into: folder, passwords: [keyLength == 0 ? "" : "u-pass", "new user", "new owner"])

        #expect(run.status == 0)
        #expect(run.output.isEmpty)
        #expect(run.errors.isEmpty)
        let names = [
            "preserved.pdf", "open.pdf", "locked.pdf", "merged.pdf", "part1.pdf", "part2.pdf", "kept.pdf", "small.pdf",
            "like.pdf",
        ]
        for name in names {
            #expect(FileManager.default.fileExists(atPath: folder.appending(path: name).path))
        }
    }

    @Test func aDamagedFileThatQPDFRepairsWarnsWithoutPrinting() throws {
        let dir = try TempDir()
        let input = try PDFFixtures.brokenCrossReference(in: dir.url)

        let run = try PDFProbe.run(input, into: try dir.folder("out"), passwords: ["", "new user", "new owner"])

        #expect(run.status == 0)
        #expect(run.output.isEmpty)
        #expect(run.errors.isEmpty)
    }

    @Test func aWrongPasswordIsSilentToo() throws {
        let dir = try TempDir()
        let input = try PDFFixtures.encrypted(in: dir.url, keyLength: 128, user: "u-pass", owner: "o-pass")

        let run = try PDFProbe.run(input, into: try dir.folder("out"), passwords: ["not it", "new user", "new owner"])

        #expect(run.status == 2)
        #expect(run.output.isEmpty)
        #expect(run.errors.isEmpty)
    }

    @Test func theProbeRefusesWrongArguments() throws {
        let dir = try TempDir()
        let process = Process()
        process.executableURL = PDFProbe.url
        process.arguments = [dir.url.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 64)
    }
}
