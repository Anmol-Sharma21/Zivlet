import Foundation
import OfficeTestSupport
import TestSupport
import Testing

@testable import EngineOfficeCrypto

/// Containers made to break a reader: each is refused with its own error, when it is opened or when the broken stream
/// is asked for.
@Suite("Hostile compound files")
struct HostileCFBTests {
    static func expected(_ fault: HostileCFB.Fault) -> CFBError {
        switch fault {
        case .directoryLoop, .miniFATLoop, .miniSectorLoop, .difatLoop: .chainLoop
        case .sectorPastTheFile, .freeSectorInAChain, .cutAfterTheDirectory: .sectorOutOfRange
        case .fatCountPastTheFile: .sectorCount
        case .siblingLoop, .rootAsAChild, .storageAsItsOwnChild, .secondRoot: .directoryLinks
        case .entryOfKind3, .noRoot: .directoryKind
        case .streamLongerThanItsChain, .streamSizeOf2GB, .miniStreamShorterThanItsSize: .chainTooShort
        case .cutInTheHeader: .truncated
        case .tooManyEntries: .tooManyEntries
        case .oddNameLength: .name
        }
    }

    /// Faults inside one stream show when it is read; the others when the file is opened.
    static let inAStream: Set<HostileCFB.Fault> = [
        .miniSectorLoop, .sectorPastTheFile, .freeSectorInAChain, .streamLongerThanItsChain, .streamSizeOf2GB,
    ]

    @Test(arguments: HostileCFB.Fault.allCases)
    func aBrokenFileIsRefused(_ fault: HostileCFB.Fault) throws {
        let file = HostileCFB.file(fault)
        guard Self.inAStream.contains(fault) else {
            #expect(throws: Self.expected(fault)) { try CFBReader(bytes: file) }
            return
        }
        let reader = try CFBReader(bytes: file)
        #expect(throws: Self.expected(fault)) {
            try reader.largeStream(at: [fault == .miniSectorLoop ? "Small" : "Big"])
        }
    }

    /// Nothing needs the stray sector, so the file is harmless.
    @Test func aStrayDIFATStartStillOpens() throws {
        let reader = try CFBReader(bytes: HostileCFB.fileWithAStrayDIFATStart())
        #expect(try reader.smallStream(at: ["Big"]) == HostileCFB.big)
    }

    @Test func aFileOverTheLimitIsNotMapped() throws {
        let dir = try TempDir()
        let url = try dir.file("sparse.cfb")
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(OfficeLimits.containerBytes + 1))
        #expect(throws: CFBError.tooLarge) { try CFBReader(mapping: url) }
    }

    @Test func aFolderOrAMissingFileIsUnreadable() throws {
        let dir = try TempDir()
        #expect(throws: CFBError.unreadable) { try CFBReader(mapping: dir.url) }
        #expect(throws: CFBError.unreadable) { try CFBReader(mapping: dir.url.appending(path: "none")) }
    }

    @Test func otherBytesAreNoCompoundFile() {
        #expect(throws: CFBError.notCompoundFile) { try CFBReader(bytes: Data()) }
        #expect(throws: CFBError.notCompoundFile) { try CFBReader(bytes: Data("PK\u{3}\u{4} and more".utf8)) }
    }

    /// The FAT lies last, so every cut of this file loses something the reader needs.
    @Test func everyCutIsRefused() {
        let file = HostileCFB.file()
        for length in stride(from: 0, to: file.count, by: 61) {
            #expect(throws: CFBError.self, "\(length)") { try CFBReader(bytes: file.prefix(length)) }
        }
    }
}
