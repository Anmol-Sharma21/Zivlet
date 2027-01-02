import Foundation
import Testing

/// The actions reach no engine: LOCK's work is the worker's.
@Suite struct ActionsImportLintTests {
    @Test func noActionImportsAnEngine() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Sources/ZivletActions").standardizedFileURL
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(files.count >= 5)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains("import Engine"), "\(file.lastPathComponent)")
        }
    }
}
