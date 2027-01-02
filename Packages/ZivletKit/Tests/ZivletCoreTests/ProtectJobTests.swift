import Foundation
import Testing

@testable import ZivletCore

/// The protect job: one job per PDF, validated by the tool catalog, with names that say what
/// happened. A job never carries a password: those travel beside it, for its own requests only.
@Suite("Protect jobs and their names")
struct ProtectJobTests {
    static let report = URL(fileURLWithPath: "/Users/me/Documents/Report.pdf")
    static let folder = report.deletingLastPathComponent()
    static let restrictions = PDFRestrictions(printing: .low, copying: false, editing: false)

    static let everyMode: [ProtectSpec] = [
        ProtectSpec(mode: .lock(nil)), ProtectSpec(mode: .lock(restrictions)), ProtectSpec(mode: .unlock),
        ProtectSpec(mode: .changePassword, keepRestrictions: true),
        ProtectSpec(mode: .lock(nil), cipher: .zipCryptoWeak),
    ]

    static func request(_ format: FormatID = .pdf, _ spec: ProtectSpec = ProtectSpec(mode: .lock(nil))) throws
        -> JobRequest
    {
        let url = report.deletingPathExtension().appendingPathExtension("\(format)")
        let input = try InputItem(url: url, format: format, byteCount: 900)
        return try JobRequest(input: input, operation: .protect(spec), destination: folder)
    }

    @Test(arguments: everyMode)
    func aProtectJobOnAPDFIsValidAndItsPairIsPDFToPDF(spec: ProtectSpec) throws {
        let request = try Self.request(.pdf, spec)
        #expect(request.target == .pdf)
        #expect(request.pair == ConversionPair(source: .pdf, target: .pdf))
        #expect(request.operation == .protect(spec))
    }

    @Test func aProtectJobOnAPNGIsRefused() {
        #expect(throws: JobError.pairNotSupported(.png, .png)) { try Self.request(.png) }
    }

    @Test func restrictionsDefaultToNoneAndKeepNothingByDefault() {
        let spec = ProtectSpec(mode: .lock(nil))
        #expect(spec.keepRestrictions == false)
        #expect(PDFRestrictions.none == PDFRestrictions(printing: .full, copying: true, editing: true))
    }

    @Test func everyModeRoundTripsAndNoKeyNamesAPassword() throws {
        for spec in Self.everyMode {
            let request = try Self.request(.pdf, spec)
            let data = try JSONEncoder().encode(request)
            #expect(try JSONDecoder().decode(JobRequest.self, from: data) == request)
            let json = String(decoding: data, as: UTF8.self).lowercased()
            #expect(!json.contains("password") && !json.contains("secret"), "\(json)")
        }
    }

    @Test(
        arguments: [
            ([("report.csv", false)], "report Locked.zip"), ([("Photos", true)], "Photos Locked.zip"),
            ([("Trip 2.5", true)], "Trip 2.5 Locked.zip"), ([("site.tar.gz", false)], "site Locked.zip"),
            ([("a", false), ("b", true), ("c", false)], "3 Files Locked.zip"),
        ] as [([(String, Bool)], String)])
    func anArchiveOfAnyFilesIsNamedAfterThem(members: [(String, Bool)], expected: String) {
        let name = OutputNamer().lockedArchive(members: members.map { (name: $0.0, isFolder: $0.1) })
        #expect(name.rendered() == expected)
    }

    @Test(arguments: [
        ("Report.pdf", ProtectSpec.Mode.lock(nil), "Report Locked.pdf"),
        ("Report.pdf", .lock(restrictions), "Report Locked.pdf"),
        ("Report.pdf", .changePassword, "Report Locked.pdf"),
        ("Report.pdf", .unlock, "Report Unlocked.pdf"),
        ("Report Locked.pdf", .unlock, "Report Unlocked.pdf"),
        ("Report Unlocked.pdf", .lock(nil), "Report Locked.pdf"),
        ("Report Locked.PDF", .changePassword, "Report Locked.pdf"),
        ("Locked.pdf", .unlock, "Locked Unlocked.pdf"),
    ])
    func namesSayWhatHappenedAndReplaceTheOtherSuffix(source: String, mode: ProtectSpec.Mode, expected: String) {
        #expect(OutputNamer().protect(source: source, mode: mode, format: .pdf).rendered() == expected)
    }

    @Test(arguments: [
        ("Report.docx", FormatID.docx, ProtectSpec.Mode.lock(nil), "Report Locked.docx"),
        ("Budget Locked.XLSX", .xlsx, .unlock, "Budget Unlocked.xlsx"),
        ("Photos.zip", .zip, .changePassword, "Photos Locked.zip"),
        ("Plan.DOCM", .docx, .lock(nil), "Plan Locked.docm"),
        ("Sheet Locked.xlsb", .xlsx, .unlock, "Sheet Unlocked.xlsb"),
        ("Talk.pptm", .pptx, .changePassword, "Talk Locked.pptm"),
    ])
    func otherFamiliesKeepTheirExtensionInLowerCase(
        source: String, format: FormatID, mode: ProtectSpec.Mode, expected: String
    ) {
        #expect(OutputNamer().protect(source: source, mode: mode, format: format).rendered() == expected)
    }

    @Test func aRefusedProtectJobNamesItsOwnFormat() {
        #expect(throws: JobError.pairNotSupported(.tar, .tar)) { try Self.request(.tar) }
    }

    @Test(arguments: [FormatID.docx, .xlsx, .pptx])
    func aProtectJobOnAnOfficeFileStaysItsFormat(format: FormatID) throws {
        let request = try Self.request(format, ProtectSpec(mode: .unlock))
        #expect(request.target == format && request.pair == ConversionPair(source: format, target: format))
    }

    @Test func aTakenNameGetsTheCounter() throws {
        let name = OutputNamer().protect(source: "Report.pdf", mode: .unlock, format: .pdf)
        let existing: Set<String> = ["Report Unlocked.pdf", "Report Unlocked 2.pdf"]
        #expect(try OutputNamer.nextFree(name, existing: existing, caseInsensitive: true) == "Report Unlocked 3.pdf")
    }

    @Test func theRequestNamesItsOwnOutput() throws {
        let namer = OutputNamer()
        let unlock = try Self.request(.pdf, ProtectSpec(mode: .unlock))
        #expect(namer.output(for: unlock).rendered() == "Report Unlocked.pdf")
        let convert = try JobRequest(
            input: try InputItem(url: URL(fileURLWithPath: "/a/photo.heic"), format: .heic, byteCount: 3),
            operation: .convert(.jpg), destination: URL(fileURLWithPath: "/a"))
        #expect(namer.output(for: convert).rendered() == "photo.jpg")
        #expect(namer.outputFolder(for: convert)?.rendered() == "photo JPG Pages")
        #expect(namer.outputFolder(for: unlock) == nil)
    }
}
