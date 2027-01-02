import ArchiveTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

/// RAR sets: every file of every volume arrives, or the set is refused. The sets are hand-made.
@Suite struct RarVolumeTests {
    private typealias Part = RAR4Writer.Part
    private static let text = Data("some text\n".utf8)
    private static let noise = Data.noise(70_000)
    private static let files = [
        ("one", Data.noise(1_000)), ("two", Data.noise(900, seed: 7)), ("three", Data.noise(40, seed: 9)),
    ]
    .map { (name: $0.0, data: $0.1) }
    private static let missing = JobError.unsupportedInput(.missingParts)

    private let rig: ArchiveRig

    init() throws { rig = try ArchiveRig() }

    private func write(_ volumes: [Data]) throws -> [URL] {
        try volumes.enumerated().map { index, data in try rig.file("set.part\(index + 1).rar", data) }
    }

    private func extract(_ set: [URL]) async throws -> ArchiveRig.Done {
        try await rig.extract(set[0], .rar, volumes: Array(set.dropFirst()))
    }

    private func expect(_ files: [(name: String, data: Data)], from volumes: [Data]) async throws {
        let done = try await extract(try write(volumes))
        let found = try DiskItem.all(in: done.output.url).map { [$0.path: $0.data] }
        #expect(found == files.sorted { $0.name < $1.name }.map { [$0.name: $0.data] })
        #expect(done.output.skipped == SkippedItems())
    }

    // MARK: Version 5

    private func volumes(_ count: Int = 3) throws -> [URL] {
        try write(RAR5Writer.volumes("big.bin", Self.noise, count: count))
    }

    @Test func aWholeSetGivesItsFile() async throws {
        let done = try await extract(try volumes())
        let items = try DiskItem.all(in: done.output.url)
        #expect(items.map(\.path) == ["big.bin"] && items.map(\.data) == [Self.noise])
        #expect(done.output.skipped == SkippedItems())
    }

    /// The last safeguard: no set was found that passes the other checks and of which libarchive still finds too little.
    @Test func aSetOfWhichFewerFilesArriveThanBeginIsDamaged() throws {
        let set = try write(RAR5Writer.volumes(Self.files))
        let handles = try set.map { try FileHandle(forReadingFrom: $0) }
        let layout = try RarSet.check(
            handles.map(\.fileDescriptor), names: set.map(\.lastPathComponent), flag: CancellationFlag())
        #expect(layout.files.count == Self.files.count)
        try layout.checkAllArrived(Self.files.count)
        for count in 0..<Self.files.count {
            #expect(throws: JobError.unsupportedInput(.archiveDamaged), "\(count) files") {
                try layout.checkAllArrived(count)
            }
        }
    }

    /// The same for a RAR that is no set.
    @Test func aRARFromWhichFewerFilesArriveThanItHoldsIsDamaged() throws {
        let layout = RarSet.Layout(parts: [], files: [nil, nil])
        #expect(throws: JobError.unsupportedInput(.archiveDamaged)) { try layout.checkAllArrived(1) }
    }

    @Test func aSetThatLacksAPartIsRefused() async throws {
        let parts = try volumes()
        let other = try rig.file("single.rar", RAR5Writer.archive([.init("a", Self.text)]))
        for set in [
            [parts[0]], [parts[1]], [parts[2]], [parts[0], parts[1]], [parts[0], parts[2]], [parts[1], parts[2]],
            [parts[0], parts[2], parts[1]], [parts[0], parts[1], other], [other, other],
        ] {
            await #expect(throws: Self.missing, "\(set.map(\.lastPathComponent))") { try await extract(set) }
        }
    }

    @Test func aFileInEachVolumeArrives() async throws {
        try await expect(Self.files, from: RAR5Writer.volumes(Self.files))
    }

    // MARK: Version 4

    @Test(arguments: [false, true]) func aFileInEachOldVolumeArrives(areNumbered: Bool) async throws {
        let volumes = Self.files.map { [Part($0.name, $0.data)] }
        try await expect(Self.files, from: RAR4Writer.volumes(volumes, areNumbered: areNumbered))
    }

    @Test func aFileAcrossOldVolumesArrives() async throws {
        let parts = Part.split("big", Self.noise, count: 3).map { [$0] }
        try await expect([(name: "big", data: Self.noise)], from: RAR4Writer.volumes(parts))
    }

    /// Ends within files and between them.
    @Test func bothKindsOfEndsInOneSetAreReadPast() async throws {
        let big = Part.split("big", Self.noise, count: 2)
        let whole = Self.files.map { Part($0.name, $0.data) }
        let volumes = RAR4Writer.volumes([[whole[0], big[0]], [big[1], whole[1]], [whole[2]]])
        try await expect(Self.files + [(name: "big", data: Self.noise)], from: volumes)
    }

    /// A file that is left out must not take the rest of the set with it.
    @Test func aFileThatIsLeftOutMayCrossVolumes() async throws {
        let bad = Part.split("../up", Self.noise, count: 2)
        let volumes = RAR4Writer.volumes([[bad[0]], [bad[1], Part("one", Self.text)], [Part("two", Self.text)]])
        let done = try await extract(try write(volumes))
        #expect(try DiskItem.all(in: done.output.url).map(\.path) == ["one", "two"])
        #expect(done.output.skipped?[.unsafeName] == 1)
    }

    @Test func anOldSetWithoutItsMiddleIsRefusedByItsNumbers() async throws {
        let whole = Self.files.map { [Part($0.name, $0.data)] }
        for volumes in [whole, Part.split("big", Self.noise, count: 3).map { [$0] }] {
            let set = RAR4Writer.volumes(volumes, areNumbered: true)
            let urls = [try rig.file("a.rar", set[0]), try rig.file("b.rar", set[2])]
            await #expect(throws: Self.missing) { try await extract(urls) }
        }
    }

    /// Older programs wrote no numbers; then the files' names are all there is.
    @Test func anOldSetWithoutNumbersIsRefusedByItsNames() async throws {
        let set = try write(RAR4Writer.volumes(Self.files.map { [Part($0.name, $0.data)] }))
        await #expect(throws: Self.missing) { try await extract([set[0], set[2]]) }
    }

    /// What one volume begins, the next has to go on with.
    @Test func anOldSetWhoseFilesBreakOffIsRefused() async throws {
        let big = Part.split("big", Self.noise, count: 2)
        let set = RAR4Writer.volumes([[big[0]], [big[1], Part("one", Self.text)], [Part("two", Self.text)]])
        let urls = [try rig.file("a.rar", set[0]), try rig.file("b.rar", set[2])]
        await #expect(throws: Self.missing) { try await extract(urls) }
    }
}
