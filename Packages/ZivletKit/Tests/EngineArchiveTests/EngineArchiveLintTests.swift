import Foundation
import Testing

/// Calls that `EngineArchive` must never make, looked for in its sources.
@Suite struct EngineArchiveLintTests {
    private static let forbidden = [
        // The locale's names keep the disk's spelling.
        "archive_entry_copy_pathname", "archive_entry_set_pathname(", "archive_entry_copy_symlink",
        "archive_entry_set_symlink(", "archive_entry_copy_hardlink", "archive_entry_set_hardlink(",
        // Everything at once, and whatever could start a program.
        "_support_format_all", "_support_filter_all", "_support_compression", "_filter_program", "_by_code", "_by_name",
        // libarchive never touches the disk's files itself: no ACLs, attributes or flags.
        "archive_write_disk", "archive_read_disk", "archive_read_extract", "_open_filename", "posix_spawn",
    ]

    @Test func theSourcesKeepToTheAllowedCalls() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Sources/EngineArchive").standardizedFileURL
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(files.count >= 5)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for call in Self.forbidden { #expect(!text.contains(call), "\(file.lastPathComponent): \(call)") }
        }
    }
}
