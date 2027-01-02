import Foundation
import Testing
import ZivletCore

@Suite("Merge, split and compress jobs")
struct PDFToolJobTests {
    private static let folder = URL(fileURLWithPath: "/a")

    private static func item(_ name: String, _ format: FormatID = .pdf, quarantine: Data? = nil) throws -> InputItem {
        try InputItem(url: folder.appending(path: name), format: format, byteCount: 3, quarantine: quarantine)
    }

    private static func request(_ spec: PDFToolSpec, input: InputItem? = nil) throws -> JobRequest {
        try JobRequest(
            input: try input ?? item("Report.pdf"), operation: .pdfTool(spec), destination: folder)
    }

    private static func others(_ count: Int) throws -> [InputItem] {
        try (0..<count).map { try item("Other \($0).pdf") }
    }

    @Test(arguments: [1, 99])
    func aMergeTakesTwoToAHundredPDFs(others count: Int) throws {
        let request = try Self.request(.merge(others: try Self.others(count)))
        #expect(request.inputs.count == count + 1 && request.inputs.first?.fileName == "Report.pdf")
        #expect(request.target == .pdf && request.pair == ConversionPair(source: .pdf, target: .pdf))
    }

    @Test(arguments: [0, 100])
    func aMergeOfOneOrOfMoreThanAHundredIsRefused(others count: Int) throws {
        let others = try Self.others(count)
        #expect(throws: JobError.unsupportedInput(.inputCount)) { try Self.request(.merge(others: others)) }
    }

    @Test func everyToolTakesPDFsOnly() throws {
        let png = try Self.item("a.png", .png)
        #expect(throws: JobError.pairNotSupported(.png, .pdf)) { try Self.request(.merge(others: [png])) }
        for spec in [PDFToolSpec.split(.everyPage), .compress(.lossless), .merge(others: try Self.others(1))] {
            #expect(throws: JobError.pairNotSupported(.png, .pdf)) { try Self.request(spec, input: png) }
        }
    }

    @Test func aSizeToFitUnderHasBounds() throws {
        for bytes in [Int64(1_000), 10_000_000, 512_000_000] {
            #expect(throws: Never.self) { try Self.request(.compress(.fitUnder(bytes: bytes))) }
        }
        for bytes in [Int64(0), -1, 999, 512_000_001] {
            #expect(throws: JobError.self) { try Self.request(.compress(.fitUnder(bytes: bytes))) }
        }
    }

    @Test(arguments: [
        PDFToolSpec.split(.ranges("1-3, z")), .split(.oddEven), .compress(.balanced),
        .compress(.fitUnder(bytes: 5_000_000)),
    ])
    func aRequestSurvivesJSON(spec: PDFToolSpec) throws {
        let request = try Self.request(spec)
        #expect(try JSONDecoder().decode(JobRequest.self, from: JSONEncoder().encode(request)) == request)
        #expect(request.inputs == [request.input])
    }

    /// The worker decodes requests, so the checks run again there.
    @Test func aDecodedMergeIsCheckedAgain() throws {
        let request = try Self.request(.merge(others: try Self.others(2)))
        let encoded = try JSONEncoder().encode(request)
        #expect(try JSONDecoder().decode(JobRequest.self, from: encoded) == request)

        let text = String(decoding: encoded, as: UTF8.self)
        let tampered = text.replacingOccurrences(of: #""format":"pdf""#, with: #""format":"png""#)
        #expect(tampered != text)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(JobRequest.self, from: Data(tampered.utf8))
        }
    }

    /// A quarantine is never lost, whichever input has it.
    @Test func theOutputIsQuarantinedWhenAnyInputIs() throws {
        let flag = Data("0083;65f0a1b2;Safari;".utf8)
        let others = [try Self.item("b.pdf"), try Self.item("c.pdf", quarantine: flag)]
        #expect(try Self.request(.merge(others: others)).quarantine == flag)
        #expect(try Self.request(.merge(others: [others[0]])).quarantine == nil)
        let first = try Self.item("a.pdf", quarantine: Data("first".utf8))
        #expect(try Self.request(.merge(others: others), input: first).quarantine == Data("first".utf8))
    }

    @Test func outputsAreNamedByTheTool() throws {
        let namer = OutputNamer()
        let merge = try Self.request(.merge(others: try Self.others(1)))
        let split = try Self.request(.split(.every(4)))
        let compress = try Self.request(.compress(.strong))
        #expect(namer.output(for: merge).rendered() == "Report Merged.pdf")
        #expect(namer.output(for: compress).rendered() == "Report Compressed.pdf")
        #expect(namer.outputFolder(for: split)?.rendered() == "Report Pages")
        #expect(namer.output(for: split).rendered() == "Report Pages" && namer.output(for: split).isFolder)
        #expect(namer.outputFolder(for: merge) == nil && namer.outputFolder(for: compress) == nil)
    }

    @Test func splitPartsAreNumberedAndHalvesAreNamed() {
        let namer = OutputNamer()
        #expect(namer.splitPart(base: "Report", index: 1, count: 16) == "Report 001.pdf")
        #expect(namer.splitPart(base: "Report", index: 1_000, count: 1_000) == "Report 1000.pdf")
        #expect(namer.splitPart(base: "Report", index: 7, count: 1_000) == "Report 0007.pdf")
        #expect(namer.splitHalf(base: "Report", .odd) == "Report Odd.pdf")
        #expect(namer.splitHalf(base: "Report", .even) == "Report Even.pdf")
        #expect(namer.splitPart(base: "a/b:c", index: 2, count: 2) == "a-b-c 002.pdf")
    }

    /// A long name is shortened before the number, or the parts of one file would share a name.
    @Test func aLongNameKeepsItsNumber() {
        let base = String(repeating: "é", count: 200)
        let names = (1...2).map { OutputNamer().splitPart(base: base, index: $0, count: 2) }
        #expect(names.allSatisfy { $0.utf8.count <= OutputName.maxBytes })
        #expect(names[0].hasSuffix("é 001.pdf") && names[1].hasSuffix("é 002.pdf"))
    }

    @Test(arguments: [
        (JobError.alreadyOptimal, "alreadyOptimal"), (.noTextFound, "noTextFound"),
        (.recognitionUnavailable, "recognitionUnavailable"), (.recognitionFailed, "recognitionFailed"),
        (.permissionNeeded(.allPermissions, input: 2), "permissionNeeded(allPermissions, input: 2)"),
        (.wrongPasswordForInput(3), "wrongPasswordForInput(3)"),
        (.fitUnreachable(target: 1_000, smallest: 9_000), "fitUnreachable(target: 1000, smallest: 9000)"),
        (.unsupportedInput(.singlePage), "unsupportedInput(singlePage)"),
    ])
    func theNewErrorsSurviveJSONAndLogWithoutPaths(error: JobError, line: String) throws {
        #expect(error.logDescription == line)
        #expect(try JSONDecoder().decode(JobError.self, from: JSONEncoder().encode(error)) == error)
    }
}
