import Foundation
import Testing
import ZivletCore

/// The languages a scanned page is read in ride on the request.
@Suite("The recognition languages of a job")
struct RecognitionLanguagesRequestTests {
    private func request(
        _ operation: JobOperation, _ languages: [String], format: FormatID = .pdf
    ) throws(JobError) -> JobRequest {
        try JobRequest(
            input: InputItem(url: URL(filePath: "/tmp/a.\(format.rawValue)"), format: format, byteCount: 1),
            operation: operation, destination: URL(filePath: "/tmp"), recognitionLanguages: languages)
    }

    @Test(arguments: [FormatID.txt, .md])
    func aPDFToTextCarriesThem(target: FormatID) throws {
        let request = try request(.convert(target), ["hi-Deva", "en-Latn"])
        #expect(request.recognitionLanguages == ["hi-Deva", "en-Latn"])
        #expect(try JSONDecoder().decode(JobRequest.self, from: JSONEncoder().encode(request)) == request)
    }

    @Test func aRequestWithoutThemStillDecodes() throws {
        let request = try request(.convert(.txt), [])
        var json = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        json["recognitionLanguages"] = nil
        let decoded = try JSONDecoder().decode(JobRequest.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.recognitionLanguages.isEmpty)
    }

    @Test func noOtherJobCarriesThem() {
        #expect(throws: JobError.self) { try request(.convert(.jpg), ["en-Latn"]) }
        #expect(throws: JobError.self) { try request(.convert(.jpg), ["en-Latn"], format: .png) }
        #expect(throws: JobError.self) { try request(.pdfTool(.split(.everyPage)), ["en-Latn"]) }
    }

    @Test func thereAreAtMostFour() {
        #expect(throws: JobError.self) { try request(.convert(.txt), Array(repeating: "en-Latn", count: 5)) }
    }
}
