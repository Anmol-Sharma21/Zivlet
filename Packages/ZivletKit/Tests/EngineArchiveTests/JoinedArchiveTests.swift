import ArchiveTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

/// Two archives in one file, as `cat a b` makes them. Zivlet reads one, and never as if it were all there is.
@Suite struct JoinedArchiveTests {
    private static let after = SkippedItems([.trailingData: 1])
    private static let before = SkippedItems([.leadingData: 1])

    private let rig: ArchiveRig

    init() throws { rig = try ArchiveRig() }

    private static func file(_ name: String) -> [(name: String, data: Data)] { [(name, Data.noise(900))] }

    private static func one(_ name: String, _ format: FormatID) -> Data {
        switch format {
        case .cpio: CpioWriter.archive(file(name))
        case .lha: LHAWriter.archive(file(name))
        case .cab: CABWriter.archive(file(name))
        case .sevenZ: SevenZipBytes.archive([(Array(name.utf16), Data.noise(900))])
        default: RAR5Writer.archive([.init(name, Data.noise(900))])
        }
    }

    private func expect(_ data: Data, _ format: FormatID, gives name: String, _ told: SkippedItems) async throws {
        let done = try await rig.extract(try rig.file("s", data), format)
        #expect(try DiskItem.all(in: done.output.url).map(\.path) == [name], "\(format)")
        #expect(done.output.skipped == told, "\(format)")
    }

    @Test(arguments: [FormatID.cpio, .lha, .cab, .rar, .sevenZ])
    func theSecondIsToldOf(format: FormatID) async throws {
        let first = Self.one("a", format)
        try await expect(first + Self.one("b", format), format, gives: "a", Self.after)
        try await expect(first, format, gives: "a", SkippedItems())
        try await expect(first + Data(count: 5_000), format, gives: "a", SkippedItems())
    }

    @Test func soItIsInAnOlderRAR() async throws {
        let (first, second) = (RAR4Writer.archive(Self.file("a")), RAR4Writer.archive(Self.file("b")))
        try await expect(first + second, .rar, gives: "a", Self.after)
        try await expect(first + Data(count: 5_000), .rar, gives: "a", SkippedItems())
    }

    @Test func andBehindEachVolumeOfASet() async throws {
        let whole = RAR5Writer.volumes("big", Data.noise(3_000), count: 2)
        for (place, count) in [(0, 1), (1, 1)] {
            var parts = whole
            parts[place] += Self.one("b", .rar)
            let urls = try parts.enumerated().map { try rig.file("s.part\($0 + 1).rar", $1) }
            let done = try await rig.extract(urls[0], .rar, volumes: [urls[1]])
            #expect(done.output.skipped == SkippedItems([.trailingData: count]), "\(place)")
        }
    }

    /// libarchive only warns that it looked for the next file's header further on, and one may be lost there.
    @Test func aCpioWithAHeaderNobodyKnowsIsDamaged() async throws {
        var data = CpioWriter.archive(["a", "b", "c"].map { ($0, Data.noise(900)) })
        let second = try #require(data.dropFirst(10).firstRange(of: Data("070702".utf8)))
        data[second.lowerBound] = 0
        let source = try rig.file("s.cpio", data)
        await #expect(throws: JobError.unsupportedInput(.archiveDamaged)) { try await rig.extract(source, .cpio) }
    }

    // MARK: ZIP, which is read from its end

    private func zip(_ name: String, _ prefix: Data = Data()) -> Data {
        var zip = ZipBytes([.init(name, Data.noise(900))])
        zip.prefix = prefix
        return zip.data()
    }

    @Test func aZIPBeforeAnotherIsToldOf() async throws {
        try await expect(zip("a") + zip("b"), .zip, gives: "b", Self.before)
        // Far behind the start, and with something in front.
        try await expect(Data.noise(3_000_000) + zip("a") + zip("b"), .zip, gives: "b", Self.before)
        let done = try await rig.convert(try rig.file("t.zip", zip("a") + zip("b")), .zip, to: .tar)
        #expect(done.output.skipped == Self.before)
    }

    /// Such a program may hold the signature as a number that it compares with.
    @Test func aProgramThatUnpacksItselfIsNoOtherArchive() async throws {
        let program = Data("MZ".utf8) + Data.noise(70_000) + Data([0x50, 0x4B, 3, 4]) + Data.noise(5_000)
        try await expect(zip("b", program), .zip, gives: "b", SkippedItems())
        try await expect(zip("b", Data([0x50, 0x4B, 3, 4])), .zip, gives: "b", SkippedItems())
    }

    /// libarchive cannot read such a ZIP at all when something stands before it.
    @Test func aZIPWithLongPlacesHasNothingBeforeIt() async throws {
        var long = ZipBytes([.init("b", Data.noise(900)), .init("c", Data.noise(90))])
        long.hasZIP64Offsets = true
        let done = try await rig.extract(try rig.file("s.zip", long.data()), .zip)
        #expect(try DiskItem.all(in: done.output.url).map(\.path) == ["b", "c"])
        #expect(done.output.skipped == SkippedItems())
    }

    /// Its end counts the disks; the files are on the ones before.
    @Test func theLastPartOfASplitZIPIsRefused() async throws {
        var last = zip("a")
        for place in [4, 6] { last[last.count - 22 + place] = 1 }
        let source = try rig.file("s.zip", last)
        await #expect(throws: JobError.unsupportedInput(.archiveDamaged)) { try await rig.extract(source, .zip) }
    }

    @Test func whatFollowsAZIPIsToldOf() async throws {
        try await expect(zip("a") + Self.one("b", .cpio), .zip, gives: "a", Self.after)
        try await expect(zip("a") + Data(count: 600), .zip, gives: "a", SkippedItems())
    }

    // MARK: Cabinets

    /// Each cabinet of a set says that there is one before it, or after it; what is in the others is missing.
    @Test(arguments: [1, 2, 3]) func oneCabinetOfASetAsksForTheRest(flags: UInt8) async throws {
        var cabinet = Self.one("a", .cab)
        cabinet[30] = flags
        // The names of the neighbour and of its disk follow the header, and everything moves behind them.
        let names = Data((0..<(flags == 3 ? 2 : 1)).flatMap { _ in Array("x.cab\0disk\0".utf8) })
        cabinet = cabinet.prefix(36) + names + cabinet.dropFirst(36)
        for place in [8, 16, 36 + names.count] { cabinet.add(names.count, at: place) }
        let source = try rig.file("s.cab", cabinet)
        await #expect(throws: JobError.unsupportedInput(.missingParts)) { try await rig.extract(source, .cab) }
    }
}

extension Data {
    /// Adds to a 32-bit number, the lowest byte first.
    fileprivate mutating func add(_ value: Int, at place: Int) {
        let old = (0..<4).reduce(0) { $0 | Int(self[place + $1]) << (8 * $1) }
        for index in 0..<4 { self[place + index] = UInt8(truncatingIfNeeded: (old + value) >> (8 * index)) }
    }
}
