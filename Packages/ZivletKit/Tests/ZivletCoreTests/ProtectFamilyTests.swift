import Testing
import ZivletCore

@Suite("The families LOCK · UNLOCK treats alike")
struct ProtectFamilyTests {
    @Test(arguments: [
        (FormatID.pdf, ProtectFamily.pdf), (.docx, .office), (.xlsx, .office), (.pptx, .office), (.zip, .zip),
    ])
    func aLockableFormatHasItsFamily(format: FormatID, family: ProtectFamily) {
        #expect(ProtectFamily(format: format) == family)
    }

    @Test(arguments: [FormatID.png, .mp4, .tar])
    func anyOtherFormatHasNone(format: FormatID) {
        #expect(ProtectFamily(format: format) == nil)
    }

    @Test func onlyPDFAndZIPConversionsMayAskForAPassword() {
        #expect(LockableInputs.conversion == [.pdf, .zip])
    }
}
