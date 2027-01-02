import ArchiveTestSupport
import Foundation
import Testing

/// The inputs of the archive demo, made here: with `ZIVLET_ARCHIVE_DUMP=<folder>` it writes
/// `Notes.txt` and `Trip.tar.gz`, whose folder `Trip` holds the same note.
@Suite(
    "Archive demo inputs", .enabled(if: ProcessInfo.processInfo.environment["ZIVLET_ARCHIVE_DUMP"] != nil))
struct ArchiveDemoInputTests {
    @Test func theInputsAreWritten() throws {
        let path = try #require(ProcessInfo.processInfo.environment["ZIVLET_ARCHIVE_DUMP"])
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let note = Data("Pack the tent, the map and two lamps.\n".utf8)
        try note.write(to: folder.appending(path: "Notes.txt"))
        _ = try ArchiveWriter.write(
            .tar(filter: "gzip"), [.folder("Trip"), .file("Trip/Notes.txt", note)],
            to: folder.appending(path: "Trip.tar.gz"))
    }
}
