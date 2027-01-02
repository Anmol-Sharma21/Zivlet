import Foundation
import Testing
import ZivletCore

/// The errors Office files add: stable in JSON, and safe to log.
@Suite("Office errors")
struct OfficeErrorTests {
    @Test(arguments: [
        (JobError.drmProtected, #"{"drmProtected":{}}"#, "drmProtected"),
        (.integrityFailed, #"{"integrityFailed":{}}"#, "integrityFailed"),
        (
            .unsupportedInput(.officeTooLarge), #"{"unsupportedInput":{"_0":"officeTooLarge"}}"#,
            "unsupportedInput(officeTooLarge)"
        ),
        (
            .unsupportedInput(.officeDamaged), #"{"unsupportedInput":{"_0":"officeDamaged"}}"#,
            "unsupportedInput(officeDamaged)"
        ),
        (.unsupportedInput(.notLocked), #"{"unsupportedInput":{"_0":"notLocked"}}"#, "unsupportedInput(notLocked)"),
    ])
    func theyRoundTripAndLogTheirNames(_ error: JobError, _ json: String, _ log: String) throws {
        let data = try JSONEncoder().encode(error)
        #expect(String(bytes: data, encoding: .utf8) == json)
        #expect(try JSONDecoder().decode(JobError.self, from: data) == error)
        #expect(error.logDescription == log)
    }
}
