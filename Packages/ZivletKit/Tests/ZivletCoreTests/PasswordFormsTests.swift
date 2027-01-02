import Testing

@testable import ZivletCore

@Suite("A typed password is tried in each Unicode form")
struct PasswordFormsTests {
    private static let nfc = "caf\u{E9}"
    private static let nfd = "cafe\u{301}"

    private static func text(_ secret: JobSecret) -> [UInt8] { secret.withBytes { Array($0) } }

    @Test(arguments: [
        (nfc, [nfc, nfd]), (nfd, [nfd, nfc]), ("open sesame", ["open sesame"]),
    ])
    func everyFormIsTriedOnceAsTypedFirst(typed: String, expected: [String]) throws {
        var tried: [[UInt8]] = []
        try PasswordForms.eachForm(of: JobSecret(utf8: typed)) { form throws(JobError) in
            tried.append(Self.text(form))
            return false
        }
        #expect(tried == expected.map { Array($0.utf8) })
    }

    @Test func theFirstAcceptedFormEndsTheSearch() throws {
        var count = 0
        try PasswordForms.eachForm(of: JobSecret(utf8: Self.nfc)) { _ throws(JobError) in
            count += 1
            return true
        }
        #expect(count == 1)
    }

    @Test func extraFormsAreWipedAndTheTypedOneIsKept() throws {
        let typed = JobSecret(utf8: Self.nfc)
        var forms: [JobSecret] = []
        try PasswordForms.eachForm(of: typed) { form throws(JobError) in
            forms.append(form)
            return false
        }
        #expect(forms.map(\.isWiped) == [false, true])
        #expect(!typed.isWiped)
    }

    @Test func anErrorStopsTheSearchAndStillWipesTheExtraForms() {
        var forms: [JobSecret] = []
        #expect(throws: JobError.unsupportedEncryption) {
            try PasswordForms.eachForm(of: JobSecret(utf8: Self.nfc)) { form throws(JobError) in
                forms.append(form)
                if forms.count == 2 { throw .unsupportedEncryption }
                return false
            }
        }
        #expect(forms.last?.isWiped == true)
    }
}
