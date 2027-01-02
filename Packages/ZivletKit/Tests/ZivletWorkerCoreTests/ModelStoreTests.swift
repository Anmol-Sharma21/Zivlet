import Foundation
import TestSupport
import Testing

@testable import ZivletWorkerCore

@Suite("What names the place of the prepared text model")
struct ModelStoreTests {
    private func caches(_ dir: TempDir) -> URL { dir.url.appending(path: "Caches/worker", directoryHint: .isDirectory) }

    @Test func itKeepsItsNameFromOneLaunchToTheNext() throws {
        let dir = try TempDir()
        let first = try #require(ModelStore.identifier(in: caches(dir)))
        #expect(ModelStore.identifier(in: caches(dir)) == first)
    }

    @Test func itHasAnotherNameOnceTheCacheWasCleared() throws {
        let dir = try TempDir()
        let first = ModelStore.identifier(in: caches(dir))
        try FileManager.default.removeItem(at: caches(dir))
        #expect(ModelStore.identifier(in: caches(dir)) != first)
    }

    @Test func aDamagedNameIsReplaced() throws {
        let dir = try TempDir()
        _ = ModelStore.identifier(in: caches(dir))
        try Data("x".utf8).write(to: caches(dir).appending(path: ModelStore.fileName))
        let second = try #require(ModelStore.identifier(in: caches(dir)))
        #expect(ModelStore.identifier(in: caches(dir)) == second)
    }

    /// The app's worker and the tool's share the container and may start together.
    @Test func workersThatStartTogetherAgree() async throws {
        let folder = caches(try TempDir())
        let names = await withTaskGroup(of: UUID?.self) { group in
            for _ in 0..<16 { group.addTask { ModelStore.identifier(in: folder) } }
            return await group.reduce(into: Set<UUID?>()) { $0.insert($1) }
        }
        #expect(names.count == 1 && names.first != .some(nil))
    }

    @Test func aPlaceThatCantBeNamedHasNone() {
        #expect(ModelStore.identifier(in: URL(filePath: "/dev/null/Caches")) == nil)
    }
}
