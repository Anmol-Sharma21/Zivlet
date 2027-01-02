import Testing

@testable import EngineOfficeCrypto

/// Directory names and their order ([MS-CFB] 2.6.1, 2.6.4): shorter first, then code units after upper-casing.
@Suite("Compound file names")
struct CFBNameTests {
    @Test func shorterNamesComeFirst() throws {
        #expect(try CFBName("A") < CFBName("BB"))
        #expect(try CFBName("z") < CFBName("AA"))
        #expect(try !(CFBName("BB") < CFBName("A")))
    }

    @Test func caseDoesNotCount() throws {
        let (lower, upper) = (try CFBName("ab"), try CFBName("AB"))
        #expect(!(lower < upper) && !(upper < lower))
        #expect(lower.matches(upper))
        #expect(try CFBName("é").matches(CFBName("É")))
        #expect(try CFBName("_a") < CFBName("_B"))
    }

    /// Simple case mapping works unit by unit, so a letter whose capital takes two stays as it is.
    @Test func aLetterWithoutAOneUnitCapitalStays() throws {
        #expect(try !CFBName("ß").matches(CFBName("SS")))
        #expect(try CFBName("ß").matches(CFBName("ß")))
    }

    @Test func aControlCharacterMayStartAName() throws {
        #expect(try CFBName("\u{06}DataSpaces").text == "\u{06}DataSpaces")
    }

    @Test func thirtyOneUnitsAreTheMost() throws {
        #expect(try CFBName(String(repeating: "a", count: 31)).units.count == 31)
        #expect(throws: CFBError.name) { try CFBName(String(repeating: "a", count: 32)) }
        #expect(throws: CFBError.name) { try CFBName(String(repeating: "😀", count: 16)) }
    }

    @Test(arguments: ["", "a/b", "a\\b", "a:b", "a!b", "a\u{0}b"])
    func aForbiddenNameIsRefused(_ text: String) {
        #expect(throws: CFBError.name) { try CFBName(text) }
    }
}
