import Foundation
import Testing
import ZivletCore

@testable import ZivletRuntime

/// What of a drop becomes an Office lock job: the app looks at eight bytes and the size, no more.
@Suite("Requests for Office files")
struct OfficeRequestTests {
    private static let zip: [UInt8] = [0x50, 0x4B, 3, 4, 20, 0, 0, 0]
    private static let compound: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]

    private let box: Sandbox

    init() throws { box = try Sandbox() }

    private func plan(_ name: String, _ bytes: [UInt8], size: Int? = nil) throws -> RequestPlan {
        let url = box.dir.appending(path: name)
        try Data(bytes).write(to: url)
        if let size {
            // Sparse: only the last byte is written.
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(size - 1))
            try handle.write(contentsOf: Data([0]))
        }
        return JobRequestFactory(fallbackFolder: box.dir).protectRequests(
            for: [url], spec: ProtectSpec(mode: .lock(nil)))
    }

    @Test func openAndLockedOfficeFilesBecomeRequests() throws {
        for (name, bytes, format) in [
            ("Report.docx", Self.zip, FormatID.docx), ("Plan.docm", Self.zip, .docx),
            ("Budget.xlsx", Self.compound, .xlsx), ("Talk.PPTX", Self.zip, .pptx),
        ] {
            let plan = try plan(name, bytes)
            #expect(plan.rejections.isEmpty)
            #expect(plan.requests.first?.input.format == format && plan.requests.first?.target == format)
        }
    }

    @Test(arguments: [Array("%PDF-1.7 not Word".utf8), [], [0x50, 0x4B, 3]])
    func otherContentIsRefused(_ bytes: [UInt8]) throws {
        #expect(try plan("Report.docx", bytes).rejections.map(\.error) == [.unsupportedInput(.contentMismatch)])
    }

    @Test func eachKindHasItsOwnLimit() throws {
        let tooLarge: [JobError] = [.unsupportedInput(.officeTooLarge)]
        #expect(try plan("A.docx", Self.zip, size: 128_000_000).rejections.isEmpty)
        #expect(try plan("B.docx", Self.zip, size: 128_000_001).rejections.map(\.error) == tooLarge)
        #expect(try plan("C.docx", Self.compound, size: 130_000_000).rejections.isEmpty)
        #expect(try plan("D.docx", Self.compound, size: 130_000_001).rejections.map(\.error) == tooLarge)
    }

    @Test func oldOfficeFilesAreNotTaken() throws {
        #expect(try plan("Old.doc", Self.compound).rejections.map(\.error) == [.unsupportedInput(.unknownFormat)])
        #expect(try plan("Old.xls", Self.compound).rejections.map(\.error) == [.pairNotSupported(.xls, .pdf)])
    }
}
