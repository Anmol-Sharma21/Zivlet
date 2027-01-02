import Foundation
import Testing
import ZivletCore
import ZivletEngineKit
import ZivletIPC

@testable import ZivletRuntime

@Suite("What a PDF tool's window knows of a file")
struct PDFFileFactsTests {
    private static let aes = PDFEncryption.standard(
        revision: 6, version: 5, streams: .aes256, strings: .aes256, files: .aes256)

    @Test func anOpenFileGivesItsPagesAndWhatALossyLevelWouldHarm() {
        let facts = PDFPreflight(pageCount: 12, fieldCount: 3, signatureFieldCount: 1)
        #expect(PDFFileFacts(.read(facts)) == .read(pages: 12, hasFields: true, isSigned: true))
        let signatureOnly = PDFPreflight(pageCount: 1, fieldCount: 1, signatureFieldCount: 1)
        #expect(PDFFileFacts(.read(signatureOnly)) == .read(pages: 1, hasFields: false, isSigned: true))
    }

    @Test func aFileBehindAPasswordIsLockedAndHasNoPageCount() {
        let shut = PDFPreflight(pageCount: 0, encryption: Self.aes, opensWithoutPassword: false)
        #expect(PDFFileFacts(.read(shut)) == .locked)
    }

    @Test func aFileWithRestrictionsOnlyIsReadAsItIs() {
        let restricted = PDFPreflight(pageCount: 4, encryption: Self.aes, matched: .user)
        #expect(PDFFileFacts(.read(restricted)) == .read(pages: 4, hasFields: false, isSigned: false))
    }

    @Test(arguments: [PDFEncryption.publicKey, .unknown])
    func aLockNoPasswordOpensIsARefusal(_ encryption: PDFEncryption) {
        let facts = PDFPreflight(pageCount: 0, encryption: encryption, opensWithoutPassword: false)
        #expect(PDFFileFacts(.read(facts)) == .refused(.unsupportedEncryption))
    }

    @Test func aFileThatCannotBeReadKeepsItsReason() {
        #expect(
            PDFFileFacts(.refused(.unsupportedInput(.pdfDamaged))) == .refused(.unsupportedInput(.pdfDamaged)))
    }

    /// The windows add pages up and make a list of parts from them.
    @Test(arguments: [-1, 10_001, Int.max])
    func aPageCountNoReaderGivesIsARefusal(_ pages: Int) {
        let refused = PDFFileFacts.refused(.internalInvariant("The worker counted pages no PDF it opens can have."))
        #expect(PDFFileFacts(.read(PDFPreflight(pageCount: pages))) == refused)
        #expect(PDFFileFacts(.read(PDFPreflight(pageCount: 10_000))) != refused)
    }
}
