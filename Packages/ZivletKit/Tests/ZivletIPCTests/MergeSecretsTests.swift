import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletIPC

/// A merge sends one password per locked input: the first input's as `input`, each other's with its index.
@Suite("A merge's passwords travel with its own requests, one per locked input")
struct MergeSecretsTests {
    let password = "zv-merge-" + UUID().uuidString

    private func secret(_ name: String) -> JobSecret { JobSecret(utf8: "\(name) \(password)") }

    private static let pdfOnly = WorkerRequestValidator(hostedEngines: [.pdf])

    private func prepare(
        _ rig: ValidatorRig, _ spec: PDFToolSpec, secrets: WireSecrets?, input: String = "a.pdf"
    ) throws -> WorkerRequest {
        let url = try rig.dir.file(input, "%PDF-1.7\n")
        let item = try InputItem(url: url, format: .pdf, byteCount: 9)
        let job = try JobRequest(id: rig.job, input: item, operation: .pdfTool(spec), destination: rig.dir.url)
        return .prepare(job, JobWorkspace(job: rig.job, stagedFile: rig.staged), secrets: secrets)
    }

    private func others(_ rig: ValidatorRig, _ count: Int) throws -> PDFToolSpec {
        .merge(
            others: try (0..<count).map {
                try InputItem(url: try rig.dir.file("other\($0).pdf", "%PDF-1.7\n"), format: .pdf, byteCount: 9)
            })
    }

    private func wire(_ indexes: Int...) -> WireSecrets? {
        WireSecrets(entries: indexes.map { .init(.other, secret("other \($0)"), index: $0) })
    }

    private func refusal(_ request: WorkerRequest) -> JobError? {
        do {
            try Self.pdfOnly.validate(request)
            return nil
        } catch {
            return error
        }
    }

    @Test func eachInputsPasswordArrivesAtItsOwnPlace() throws {
        let rig = try ValidatorRig()
        let secrets = JobSecrets(input: secret("first"), others: [2: secret("third"), 0: secret("second")])
        let request = try prepare(rig, try others(rig, 3), secrets: WireSecrets(secrets))

        let decoded = try Envelope<WorkerRequest>.decode(Envelope(request).encoded()).body

        #expect(decoded == request && refusal(decoded) == nil)
        let rebuilt = try #require(decoded.secrets?.secrets())
        let bytes = { (secret: JobSecret?) in secret?.withBytes { Array($0) } }
        #expect(rebuilt.all.count == 3 && rebuilt.others.keys.sorted() == [0, 2])
        #expect(bytes(rebuilt.input) == Array("first \(password)".utf8))
        #expect(bytes(rebuilt.others[0]) == Array("second \(password)".utf8))
        #expect(bytes(rebuilt.others[2]) == Array("third \(password)".utf8))
        var text = ""
        dump(decoded, to: &text)
        for shown in [text, "\(decoded)", String(reflecting: decoded)] {
            #expect(!shown.contains(password) && shown.contains(JobSecret.redacted))
        }
    }

    @Test func aPasswordForNoInputOrTwoForOneAreRefused() throws {
        let rig = try ValidatorRig()
        let merge = try others(rig, 3)
        let bad = JobError.unsupportedInput(.badPassword)
        #expect(refusal(try prepare(rig, merge, secrets: wire(0, 1, 2))) == nil)
        #expect(refusal(try prepare(rig, merge, secrets: wire(1, 1))) == bad)
        #expect(refusal(try prepare(rig, merge, secrets: wire(5))) == bad)
        #expect(refusal(try prepare(rig, merge, secrets: wire(3))) == bad)
        #expect(refusal(try prepare(rig, merge, secrets: wire(-1))) == bad)
        #expect(refusal(try prepare(rig, .split(.everyPage), secrets: wire(0))) == bad)
        let unplaced = WireSecrets(entries: [.init(.other, secret("x"))])
        #expect(refusal(try prepare(rig, merge, secrets: unplaced)) == bad)
        let placed = WireSecrets(entries: [.init(.input, secret("x"), index: 0)])
        #expect(refusal(try prepare(rig, merge, secrets: placed)) == bad)
        let long = WireSecrets(entries: [.init(.other, JobSecret(bytes: Array(repeating: 97, count: 128)), index: 0)])
        #expect(refusal(try prepare(rig, merge, secrets: long)) == bad)
    }

    @Test(arguments: [PDFToolSpec.split(.everyPage), .compress(.lossless)])
    func aToolOfOneFileTakesItsInputsPassword(spec: PDFToolSpec) throws {
        let rig = try ValidatorRig()
        #expect(refusal(try prepare(rig, spec, secrets: WireSecrets(JobSecrets(input: secret("a"))))) == nil)
    }

    /// A plan names no job, so its secrets are only held to what the largest merge could send.
    @Test func aPDFPlansStepsTakeNoMoreThanTheLargestMerge() throws {
        let rig = try ValidatorRig()
        let plan = try WireSecretsTests.pdfPlan(rig, source: try rig.dir.file("a.pdf", "%PDF-1.7\n"))
        let execute = { (secrets: WireSecrets?) in
            WorkerRequest.execute(rig.job, plan, outputByteLimit: nil, secrets: secrets)
        }
        #expect(refusal(execute(wire(0, 98))) == nil)
        #expect(refusal(execute(wire(99))) == .unsupportedInput(.badPassword))
        #expect(refusal(execute(wire(4, 4))) == .unsupportedInput(.badPassword))
    }

    @Test func aConversionStillTakesItsInputsPasswordOnly() throws {
        let rig = try ValidatorRig()
        let item = try InputItem(url: try rig.dir.file("a.pdf", "%PDF-1.7\n"), format: .pdf, byteCount: 9)
        let job = try JobRequest(id: rig.job, input: item, operation: .convert(.png), destination: rig.dir.url)
        let workspace = JobWorkspace(job: rig.job, stagedFile: rig.staged)
        #expect(
            refusal(.prepare(job, workspace, secrets: wire(0))) == WorkerRequestValidator.misplacedSecrets)
    }

    @Test func everyInputOfAMergeIsCheckedLikeTheFirst() throws {
        let rig = try ValidatorRig()
        let link = rig.dir.url.appending(path: "link.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        let merge = { (url: URL) in PDFToolSpec.merge(others: [try InputItem(url: url, format: .pdf, byteCount: 9)]) }
        #expect(refusal(try prepare(rig, try merge(link), secrets: nil)) == .unsupportedInput(.notAFile))

        let big = try rig.dir.file("big.pdf", "%PDF-1.7\n")
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 600_000_000)
        try handle.close()
        #expect(refusal(try prepare(rig, try merge(big), secrets: nil)) == .unsupportedInput(.pdfTooLarge))
    }
}
