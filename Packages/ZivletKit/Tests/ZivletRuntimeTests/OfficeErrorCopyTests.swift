import Testing
import ZivletCore
import ZivletRuntime

@Suite("Office error sentences")
struct OfficeErrorCopyTests {
    @Test(arguments: [
        (JobError.drmProtected, "This file uses rights management (IRM) and can't be unlocked."),
        (.integrityFailed, "The file is damaged or was changed after it was locked."),
        (.unsupportedInput(.officeTooLarge), "This file is larger than 128 MB."),
        (.unsupportedInput(.officeDamaged), "This Office file is damaged."),
        (.unsupportedInput(.notLocked), "This file isn't locked."),
    ])
    func eachNewErrorHasItsOwnPlainSentence(_ error: JobError, _ sentence: String) {
        #expect(JobErrorCopy.copy(for: error) == ErrorCopy(sentence))
    }
}
