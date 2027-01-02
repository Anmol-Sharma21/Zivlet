import Testing

@testable import EngineOfficeCrypto

/// Version 3 while the encrypted package has at most 6,000,000 bytes, version 4 above.
@Suite("Compound file version by size")
struct CFBVersionTests {
    @Test(arguments: [(0, CFBVersion.v3), (6_000_000, .v3), (6_000_001, .v4), (128_000_000, .v4)])
    func theSizeChoosesTheVersion(_ bytes: Int, _ version: CFBVersion) {
        #expect(CFBVersion.forStream(bytes: bytes) == version)
    }

    @Test func sectorsHave512Or4096Bytes() {
        #expect(CFBVersion.v3.sectorBytes == 512 && CFBVersion.v4.sectorBytes == 4_096)
    }
}
