import EngineTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit
import ZivletRuntime

@testable import EnginePDF

/// A worker that dies leaves its files on the way in the job's staging folder. The app removes only the names it
/// knows, and the folder only when it is empty, so a file with another name would stay for good.
@Suite("The app's cleanup takes every file the PDF engine makes on the way")
struct LeftByADeadWorkerTests {
    private static let job = JobID()
    private static let names: [String] = {
        let staged = URL(filePath: "/staged.pdf")
        let files = CompressFiles.Name.allCases.map { CompressFiles(staged: staged).url($0) }
        return (files + ([staged] + files).map(PDFRewrite.rewritePath)).map(\.lastPathComponent)
    }()

    @Test(arguments: names)
    func aLeftoverGoesWithItsJob(name: String) throws {
        let dir = try TempDir()
        let source = try PDFFixtures.plain(in: dir.url)
        let publisher = Publisher()
        let request = try JobRequest(
            input: InputItem(url: source, format: .pdf, byteCount: 1), operation: .pdfTool(.compress(.strong)),
            destination: try dir.folder("out"))
        let workspace = try publisher.claimStaging(for: request)
        let folder = workspace.stagedFile.deletingLastPathComponent()
        try Data("half a file".utf8).write(to: folder.appending(path: name))

        try publisher.discard(workspace)

        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}
