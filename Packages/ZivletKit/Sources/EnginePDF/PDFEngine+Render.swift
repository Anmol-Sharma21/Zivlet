import Darwin
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import ZivletCore
import ZivletEngineKit

/// PDF to JPG and PNG: a page's picture as a file, several in a folder. All of them are there
/// at the end or none is.
extension PDFEngine {
    func renderPlan(
        _ source: URL, _ target: FormatID, workspace: JobWorkspace, secrets: JobSecrets?
    ) throws(JobError) -> ExecutionPlan {
        let readable = try openToRead(source, secrets, staged: workspace.stagedFile)
        defer { readable.discard() }
        let document = try document(readable)
        try Self.checkPages(of: document)
        let pages = guardedStep(source) { Self.pages(of: document, target) }
        guard let pages else { throw .unsupportedInput(.pdfDamaged) }
        do {
            return try ExecutionPlan(
                engine: .pdf, stages: [.pdfRender(PDFRenderStage(source: source, target: target, pages: pages))],
                stageWeights: [1], lanes: [.cpu], outputFormat: target, stagedFile: workspace.stagedFile,
                notes: readable.wasProtected ? [.passwordRemoved] : [])
        } catch {
            throw .internalInvariant(Self.planMessage)
        }
    }

    /// Nil when a page cannot be read or has no size.
    private static func pages(of document: PDFDocument, _ target: FormatID) -> [PDFRenderStage.Page]? {
        let (namer, count) = (OutputNamer(), document.pageCount)
        let pages = (0..<count).compactMap { index -> PDFRenderStage.Page? in
            guard let page = document.page(at: index),
                let name = try? namer.folderItem(
                    prefix: "Page", index: index + 1, count: count, ext: target.rawValue)
            else { return nil }
            let pixels = PDFPageRasterizer.size(of: page).pixels
            guard pixels.width >= 1, pixels.height >= 1 else { return nil }
            return PDFRenderStage.Page(name: name, width: Int(pixels.width), height: Int(pixels.height))
        }
        return pages.count == count ? pages : nil
    }

    func render(_ stage: PDFRenderStage, _ run: Run) throws(JobError) -> StagedOutput {
        try run.checkCancelled()
        let readable = try openToRead(stage.source, run.secrets, staged: run.staged)
        defer { readable.discard() }
        let document = try document(readable)
        guard document.pageCount == stage.pages.count else { throw .unsupportedInput(.pdfDamaged) }
        guard stage.pages.count > 1 else { return try renderOne(stage, document, run) }
        let folder = try StagedFolder.make(replacing: run.staged)
        do throws(JobError) {
            var written: Int64 = 0
            for (index, page) in stage.pages.enumerated() {
                written += try write(index, of: stage, document, after: written, run) { () throws(JobError) in
                    try StagedFolder.createItem(named: page.name, in: folder)
                }
            }
            return StagedOutput(
                format: stage.target, url: folder, byteCount: written, itemCount: stage.pages.count)
        } catch {
            try? StagedFolder.remove(folder)  // Should that fail too, the runtime's cleanup takes the folder.
            throw error
        }
    }

    private func renderOne(
        _ stage: PDFRenderStage, _ document: PDFDocument, _ run: Run
    ) throws(JobError) -> StagedOutput {
        try Self.releaseClaim(run.staged)
        do throws(JobError) {
            let written = try write(0, of: stage, document, after: 0, run) { () throws(JobError) in
                try StagedData.create(run.staged)
            }
            return StagedOutput(format: stage.target, url: run.staged, byteCount: written)
        } catch {
            unlink(run.staged.path)
            throw error
        }
    }

    /// Draws, encodes and writes one page; the bytes it took. One page's bitmap is held at a time.
    private func write(
        _ index: Int, of stage: PDFRenderStage, _ document: PDFDocument, after written: Int64, _ run: Run,
        into create: () throws(JobError) -> FileHandle
    ) throws(JobError) -> Int64 {
        try run.checkCancelled()
        let data = guardedStep(stage.source) { () -> Data? in
            autoreleasepool {
                guard let page = document.page(at: index),
                    let image = PDFPageRasterizer.draw(page, isOpaque: stage.target == .jpg)
                else { return nil }
                return PageImageWriter.encoded(image, as: stage.target, dpi: PDFPageRasterizer.size(of: page).dpi)
            }
        }
        guard let data else { throw .writeFailed(Self.writeMessage) }
        try run.checkRoom(for: written + Int64(data.count))
        try StagedData.write(data, to: try create())
        run.context.progress.report(Double(index + 1) / Double(stage.pages.count))
        return Int64(data.count)
    }

    /// One PDFKit step under the watchdog, budgeted by the input's size.
    func guardedStep<Value: Sendable>(_ source: URL, _ step: () -> Value) -> Value {
        watchdog.guarding(inputBytes: Self.size(of: source), step)
    }

    /// Every page has its picture, in the right format and size, and nothing else is there.
    func verify(_ output: StagedOutput, _ stage: PDFRenderStage, _ run: Run) throws(JobError) {
        guard stage.pages.count > 1 else {
            guard output.itemCount == nil, let page = stage.pages.first else {
                throw .verificationFailed(Self.picturesMessage)
            }
            return try Self.verify(output.url, page, stage.target)
        }
        let found = try StagedFolder.check(output.url)
        guard Set(found.names) == Set(stage.pages.map(\.name)), output.itemCount == stage.pages.count else {
            throw .verificationFailed(Self.picturesMessage)
        }
        for page in stage.pages {
            try run.checkCancelled()
            try Self.verify(try StagedFolder.item(named: page.name, in: output.url), page, stage.target)
        }
    }

    private static func verify(_ file: URL, _ page: PDFRenderStage.Page, _ target: FormatID) throws(JobError) {
        let isRight = autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                CGImageSourceGetType(source) as String? == PageImageWriter.type(of: target)?.identifier,
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
            else { return false }
            return image.width == page.width && image.height == page.height
        }
        guard isRight else { throw .verificationFailed(picturesMessage) }
    }
}
