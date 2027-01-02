import EnginePDF
import EngineTestSupport
import EngineVision
import Foundation
import TestSupport
import Testing
import WorkerTestSupport
import ZivletCore
import ZivletIPC

@testable import ZivletWorkerCore

/// PDFKit opens a PDF that is locked for the holders of a certificate as if it were not locked, with blank pages.
/// Copy Text and Read QR must say that it cannot be opened, not that there is nothing on it.
@Suite("Text and codes of a PDF locked with a certificate")
struct CertificateLockedReadTests {
    private let dir: TempDir
    private let locked: URL

    init() throws {
        dir = try TempDir(prefix: "zivlet-certificate")
        let handler = "<< /Filter /Adobe.PubSec /SubFilter /adbe.pkcs7.s5 /V 4 /R 4 /Length 128 >>"
        locked = try PDFFixtures.raw(
            in: dir.url, name: "certificate.pdf",
            objects: [
                "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] >>", "null", handler,
            ], trailer: "/Encrypt 5 0 R /ID [<00> <00>]")
    }

    private var service: WorkerService {
        WorkerService(
            engines: [], text: TextReader(recognizer: ScriptedRecognizer([""])), codes: CodeReading(),
            pdf: PDFPreflightReader(), onIdle: {})
    }

    @Test func copyTextSaysItCannotOpenTheFile() async throws {
        let job = TextJob(inputs: [locked], languages: [.english])

        let reply = await service.handle(.recognizeText(job), events: { _ in })

        guard case .text(let text) = reply else {
            Issue.record("no text: \(reply)")
            return
        }
        #expect(text.skipped == [SkippedFile(name: "certificate.pdf", error: .unsupportedEncryption)])
    }

    @Test func readQRSaysItCannotOpenTheFile() async throws {
        let job = CodeJob(inputs: [locked])

        let reply = await service.handle(.readCodes(job), events: { _ in })

        guard case .codes(let files) = reply else {
            Issue.record("no codes: \(reply)")
            return
        }
        #expect(files == [FileCodes(name: "certificate.pdf", error: .unsupportedEncryption)])
    }
}
