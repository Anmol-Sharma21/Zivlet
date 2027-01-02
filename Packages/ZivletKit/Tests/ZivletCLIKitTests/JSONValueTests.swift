import Foundation
import Testing

@testable import ZivletCLIKit

@Suite("The JSON contract: one envelope, sorted keys, no escaped slashes")
struct JSONValueTests {
    @Test func theEnvelope() {
        let item = JSONValue.object([
            "output": .string("/tmp/b.png"), "input": .string("b.heic"), "bytes": .integer(12),
        ])
        #expect(
            JSONValue.envelope(ok: true, data: .object(["items": .array([item])]))
                == #"{"data":{"items":[{"bytes":12,"input":"b.heic","output":"/tmp/b.png"}]},"ok":true,"schema":1}"#
                + "\n")
    }

    @Test func everyControlCharacterIsEscaped() throws {
        let hostile = "a\"b\\c\n\r\t\u{0}\u{1B}\u{7F}\u{9B}\u{2028}é👩‍👧"
        let text = JSONValue.string(hostile).text
        #expect(text == #""a\"b\\c\n\r\t\u0000\u001b\u007f\u009b\u2028é👩‍👧""#)
        let back = try JSONSerialization.jsonObject(with: Data("[\(text)]".utf8)) as? [String]
        #expect(back == [hostile])
    }

    @Test func numbersAndEmptyValues() {
        #expect(JSONValue.array([.number(0.5), .number(2), .number(.nan), .bool(false)]).text == "[0.5,2,null,false]")
        #expect(JSONValue.object([:]).text == "{}")
        #expect(JSONValue.array([]).text == "[]")
    }
}
