import Foundation
import Testing
import ZivletCore

@Suite("Office signatures")
struct OfficeSignatureTests {
    private static let zip: [UInt8] = [0x50, 0x4B, 3, 4, 20, 0, 0, 0]
    private static let compound: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]

    private func expect(_ bytes: [UInt8], _ expected: OfficeSignature) {
        #expect(OfficeSignature.classify(Data(bytes)) == expected)
        // A slice, whose indices do not start at zero.
        #expect(OfficeSignature.classify((Data([1, 2, 3]) + Data(bytes)).dropFirst(3)) == expected)
    }

    @Test func theFirstBytesNameThePackageAndTheCompoundFile() {
        expect(Self.zip, .zipPackage)
        expect(Self.compound, .compoundFile)
        expect(Self.compound + [0, 0], .compoundFile)
    }

    @Test func anythingElseAndAnythingShorterIsOther() {
        expect([0x50, 0x4B, 3, 5, 20, 0, 0, 0], .other)
        expect(Array(Self.compound.prefix(7)), .other)
        expect(Array(Self.zip.prefix(7)), .other)
        expect(Array("%PDF-1.7".utf8), .other)
        expect([], .other)
    }
}
