import Darwin
import EngineImage
import Foundation
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

@Suite("Drop → requests, error copy, batch snapshots, undo")
struct RequestsAndCopyTests {
    /// D2: the app refuses first, from the drop's own size, before any job or worker call.
    @Test func aDroppedPDFOverTheLimitNeverBecomesAJob() throws {
        let box = try Sandbox()
        let big = box.dir.appending(path: "Big.pdf")
        try Data("%PDF-1.7\n".utf8).write(to: big)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(PDFLimits.maxInputBytes) + 1)
        try handle.close()

        let plan = JobRequestFactory(fallbackFolder: box.dir).requests(for: [big], target: .png)

        #expect(plan.requests.isEmpty)
        #expect(plan.rejections == [RequestRejection(url: big, error: .unsupportedInput(.pdfTooLarge))])
    }

    @Test(arguments: [
        (InputRejection.pdfTooLarge, "This PDF is larger than 512 MB."),
        (.pdfTooComplex, "This PDF is too complex to open safely."),
        (.pdfDamaged, "This PDF is damaged."), (.notLocked, "This file isn't locked."),
        (.nothingToLock, "There are no files to lock in here."),
        (.damagedOrOtherPassword, "A file in this archive is damaged or has another password."),
        (.unreadableName, "A file in this archive has a name Zivlet can't read. Extract saves the other files."),
    ])
    func aRefusalSaysWhyInPlainWords(reason: InputRejection, message: String) {
        #expect(JobErrorCopy.copy(for: .unsupportedInput(reason)).message == message)
    }

    /// Office files and ZIPs are refused alike, and the sentence goes by the file.
    @Test(arguments: [
        ("site.zip", "This archive has no password."), ("Report.docx", "This file isn't locked."),
        ("noextension", "This file isn't locked."),
    ])
    func aFileWithoutAPasswordIsNamedForWhatItIs(name: String, message: String) {
        #expect(JobErrorCopy.copy(for: .unsupportedInput(.notLocked), fileName: name).message == message)
    }

    @Test func validFilesBecomeRequestsBesideTheOriginal() throws {
        let box = try Sandbox()
        let photo = try box.media("Photo.HEIC")
        let plan = JobRequestFactory(fallbackFolder: box.dir.appending(path: "Downloads")).requests(
            for: [photo], target: .jpg)
        let request = try #require(plan.requests.first)
        #expect(plan.rejections.isEmpty)
        #expect(request.input.format == .heic && request.input.byteCount == 76 && request.target == .jpg)
        #expect(request.destination.path == box.dir.path)
    }

    @Test func refusalsAreTypedPerItem() throws {
        let box = try Sandbox()
        let folder = box.dir.appending(path: "Album")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let urls = [
            try box.file("notes.xyz"), try box.file("song.mp3"), folder, box.dir.appending(path: "missing.png"),
        ]
        let plan = JobRequestFactory().requests(for: urls, target: .png)
        #expect(plan.requests.isEmpty)
        #expect(
            plan.rejections.map(\.error) == [
                .unsupportedInput(.unknownFormat), .pairNotSupported(.mp3, .png), .unsupportedInput(.notAFile),
                .unsupportedInput(.unreadable),
            ])
    }

    @Test func aReadOnlyFolderFallsBackToDownloads() throws {
        let box = try Sandbox()
        let locked = box.dir.appending(path: "locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: false)
        try Data(Signature.png).write(to: locked.appending(path: "a.png"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        let downloads = box.dir.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: false)
        let plan = JobRequestFactory(fallbackFolder: downloads).requests(
            for: [locked.appending(path: "a.png")], target: .jpg)
        #expect(plan.requests.first?.destination == downloads)
    }

    /// The chosen fallback folder can disappear (an unplugged drive); settings keep it, and outputs go to Downloads.
    @Test func aMissingFallbackFolderFallsBackToDownloads() throws {
        let box = try Sandbox()
        let locked = box.dir.appending(path: "locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: false)
        try Data(Signature.png).write(to: locked.appending(path: "a.png"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        let downloads = box.dir.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: false)
        let factory = JobRequestFactory(fallbackFolder: box.dir.appending(path: "Unplugged"), downloads: downloads)
        let plan = factory.requests(for: [locked.appending(path: "a.png")], target: .jpg)
        #expect(plan.requests.first?.destination == downloads)
    }

    @Test func theServiceUsesTheFallbackFolderFromSettings() async throws {
        let box = try Sandbox()
        let locked = box.dir.appending(path: "locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: false)
        try Data(Signature.heic).write(to: locked.appending(path: "a.heic"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        let chosen = box.dir.appending(path: "Chosen", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: false)
        let scheduler = JobScheduler(engines: [FakeEngine()], lanes: .standard(performanceCores: 2), records: nil)
        let service = ConversionService(scheduler: scheduler, factory: JobRequestFactory(fallbackFolder: box.dir))
        await service.use(fallbackFolder: chosen)
        let batch = await service.convert([locked.appending(path: "a.heic")], to: .jpg)
        let last = try #require(await service.snapshots(until: batch).last)
        #expect(last.outputs.map { $0.url.deletingLastPathComponent().lastPathComponent } == ["Chosen"])
    }

    @Test func helperVersionsComeFromTheEnginesThatReportThem() async {
        let engines: [any Engine] = [FakeEngine(), ImageEngine()]
        let scheduler = JobScheduler(engines: engines, lanes: .standard(performanceCores: 2), records: nil)
        let versions = await ConversionService(scheduler: scheduler, engines: engines).helperVersions()
        #expect(versions.map(\.name) == ["libwebp", "resvg"])
    }

    static let everyError: [JobError] = [
        .nothingToExtract(SkippedItems([.link: 1])),
        .pairNotSupported(.mp3, .png), .unsupportedInput(.notAFile), .unsupportedInput(.unreadable),
        .unsupportedInput(.unknownFormat), .unsupportedInput(.contentMismatch), .unsupportedInput(.noAudioTrack),
        .unsupportedInput(.noVideoTrack), .unsupportedInput(.tooLarge), .unsupportedInput(.pdfTooLarge),
        .unsupportedInput(.archiveBomb), .unsupportedInput(.tooManyEntries), .unsupportedInput(.archiveDamaged),
        .unsupportedInput(.missingParts), .unsupportedInput(.unsupportedCompression),
        .unsupportedInput(.pdfTooComplex), .unsupportedInput(.pdfDamaged), .routeUnavailable(.mp3, .ogg, ["libvorbis"]),
        .engineMissing(.media), .engineMissing(.image), .invalidDestination, .permissionDenied(folder: "/Volumes/Card"),
        .diskFull, .processFailed(status: 1, stderrTail: "a\nb"), .crashed(signal: 11), .stalled, .cancelled,
        .verificationFailed("short"), .publishFailed(errno: EACCES), .internalInvariant("bug"),
        .helperFailed(errno: EMFILE), .writeFailed("encoder"), .engineDamaged(.media), .engineDamaged(.image),
        .engineDamaged(.worker), .engineMissing(.worker), .workerCrashed, .engineCrashedOnInput,
        .engineMissing(.vision), .engineDamaged(.vision), .engineMissing(.pdf), .engineDamaged(.pdf),
    ]

    @Test(arguments: everyError)
    func everyErrorHasOneSentenceOfCopy(error: JobError) {
        let copy = JobErrorCopy.copy(for: error)
        #expect(copy.message.hasSuffix("."))
        #expect(copy.message.count < 80)
    }

    @Test func onlyDebugBuildsNameTheDeveloperToolFolders() {
        let detail = JobErrorCopy.copy(for: .engineMissing(.media)).detail ?? ""
        #if DEBUG
            #expect(detail.contains("ZIVLET_FFMPEG_DIR"))
        #else
            #expect(!detail.contains("/opt/homebrew") && !detail.contains("/usr/local"))
        #endif
    }

    @Test func aDamagedEngineAsksForAReinstall() {
        #expect(
            JobErrorCopy.copy(for: .engineDamaged(.media)).message
                == "Zivlet's media engine is damaged. Reinstall Zivlet to fix it.")
        #expect(JobErrorCopy.copy(for: .engineDamaged(.image)).message.contains("Reinstall Zivlet"))
        #expect(
            JobErrorCopy.copy(for: .engineDamaged(.worker)).message
                == "Zivlet's converter is damaged. Reinstall Zivlet.")
    }

    @Test func pdfToolsWithoutTheWorkerAskForARestart() {
        #expect(
            JobErrorCopy.copy(for: .engineMissing(.pdf)).message
                == "PDF tools need Zivlet's converter, which isn't available. Restart Zivlet.")
        #expect(
            JobErrorCopy.copy(for: .engineDamaged(.pdf)).message == "Zivlet's converter is damaged. Reinstall Zivlet.")
    }

    @Test func officeAndArchiveToolsWithoutTheWorkerAskForARestart() {
        #expect(
            JobErrorCopy.copy(for: .engineMissing(.office)).message
                == "Office file tools need Zivlet's converter, which isn't available. Restart Zivlet.")
        #expect(
            JobErrorCopy.copy(for: .engineMissing(.archive)).message
                == "Archive tools need Zivlet's converter, which isn't available. Restart Zivlet.")
        for engine in [EngineID.office, .archive] {
            #expect(
                JobErrorCopy.copy(for: .engineDamaged(engine)).message
                    == "Zivlet's converter is damaged. Reinstall Zivlet.")
        }
    }

    @Test(arguments: [
        (InputRejection.archiveBomb, "This archive expands unusually (possible archive bomb)."),
        (.tooManyEntries, "This archive has more than 100,000 items."),
        (.archiveDamaged, "This archive is damaged or empty."),
        (.unsupportedCompression, "This ZIP uses a compression method Zivlet can't read."),
        (.missingParts, "This archive needs all its parts. Drop them together."),
    ])
    func aRefusedArchiveSaysWhy(reason: InputRejection, sentence: String) throws {
        let error = JobError.unsupportedInput(reason)
        #expect(JobErrorCopy.copy(for: error) == ErrorCopy(sentence))
        #expect(try JSONDecoder().decode(JobError.self, from: JSONEncoder().encode(error)) == error)
    }

    @Test func aLockedFileWithoutItsPasswordSaysSo() {
        #expect(JobErrorCopy.copy(for: .passwordRequired).message == "This file needs its password.")
        #expect(
            BatchPresentation.noteText(.passwordRemoved) == "The converted file won't have a password.")
        #expect(
            BatchPresentation.noteText(.signaturesBroken) == "Digital signatures are not valid in the new file.")
    }

    @Test func aSplitNamesThePartsThatMayHoldMore() {
        let text = { (parts: [Int], count: Int) in
            BatchPresentation.noteText(.partsHoldMore(parts: parts, count: count))
        }
        #expect(text([3], 1) == "Part 3 may still hold hidden content from other pages.")
        #expect(text([3, 5], 2) == "Parts 3 and 5 may still hold hidden content from other pages.")
        #expect(text([1, 2, 3], 3) == "Parts 1, 2, and 3 may still hold hidden content from other pages.")
        #expect(text([1, 2, 3], 12) == "12 parts may still hold hidden content from other pages.")
    }

    /// The connection refuses such a note; the sentence must hold all the same.
    @Test func noNoteAboutPartsCanStopTheApp() {
        for count in [Int.min, -1, 0, 1, 2, 3, 4, .max] {
            for parts in [[], [1], [1, 2], [0, -4, .max]] {
                let text = BatchPresentation.noteText(.partsHoldMore(parts: parts, count: count))
                #expect(text.hasSuffix(" may still hold hidden content from other pages."))
                #expect(!text.hasPrefix("-") && !text.hasPrefix("0"), "\(text)")
            }
        }
        for seconds in [Int.min, 0, .max] { #expect(!BatchPresentation.noteText(.longGIF(seconds: seconds)).isEmpty) }
    }

    @Test func theNewErrorAndEnginesKeepStableNames() throws {
        for error in [JobError.passwordRequired, .engineMissing(.office), .engineMissing(.archive)] {
            #expect(try JSONDecoder().decode(JobError.self, from: JSONEncoder().encode(error)) == error)
        }
        #expect(EngineID.office.rawValue == "office")
        #expect(EngineID.archive.rawValue == "archive")
    }

    @Test func missingTextRecognitionSaysItIsUnavailable() {
        #expect(
            JobErrorCopy.copy(for: .engineMissing(.vision)).message == "Text recognition isn't available right now.")
    }

    @Test func aHelperThatCannotStartSaysWhy() {
        let crowded = JobErrorCopy.copy(for: .helperFailed(errno: EMFILE))
        #expect(crowded.message == "Zivlet couldn't start its converter.")
        #expect(crowded.detail?.contains("fewer files at once") == true)
        #expect(JobErrorCopy.copy(for: .helperFailed(errno: ECHILD)).detail == String(cString: strerror(ECHILD)) + ".")
    }

    @Test func copyNamesFormatsFoldersAndDetails() {
        #expect(
            JobErrorCopy.copy(for: .pairNotSupported(.mp3, .png)).message == "Zivlet can't convert MP3 files to PNG.")
        #expect(JobErrorCopy.copy(for: .routeUnavailable(.mp3, .ogg, ["libvorbis"])).detail == "Missing: libvorbis.")
        #expect(JobErrorCopy.copy(for: .permissionDenied(folder: "/Volumes/Card")).message.contains("“Card”"))
        let tail = (1...20).map { "line \($0)" }.joined(separator: "\n")
        let detail = JobErrorCopy.copy(for: .processFailed(status: 1, stderrTail: tail)).detail ?? ""
        #expect(detail.hasPrefix("Exit status 1.\nline 9") && detail.hasSuffix("line 20"))
    }

    static func snapshot() throws -> (BatchSnapshot, [JobRequest]) {
        let box = try Sandbox()
        let requests = try [box.request("a.heic", .heic, to: .jpg), box.request("b.heic", .heic, to: .jpg)]
        let plan = RequestPlan(
            requests: requests, rejections: [RequestRejection(url: box.dir.appending(path: "c.txt"), error: .diskFull)])
        return (BatchSnapshot(batch: BatchID(), target: .jpg, plan: plan), requests)
    }

    @Test func snapshotsFollowEventsAndAverageProgress() throws {
        let (start, requests) = try Self.snapshot()
        let batch = start.batch
        let output = PublishedOutput(
            url: URL(fileURLWithPath: "/x/a.jpg"), format: .jpg, byteCount: 3, fileID: 1, modified: .distantPast)
        let running = start.applying(.changed(batch, requests[0].id, .running(JobProgress(fraction: 0.5))))
        #expect(abs(running.fraction - 0.5) < 1e-9)
        #expect(running.current?.item.name == "a.heic" && running.doneCount == 1)
        let done =
            running
            .applying(.changed(batch, requests[0].id, .succeeded(output)))
            .applying(.noted(batch, requests[1].id, [.alphaFlattened]))
            .applying(.changed(batch, requests[1].id, .cancelled))
            .applying(.changed(BatchID(), requests[1].id, .preparing))
            .applying(.finished(batch))
        #expect(done.isFinished && done.fraction == 1 && done.outputs == [output] && done.cancelledCount == 1)
        #expect(done.failures.map(\.name) == ["c.txt"] && done.items[1].notes == [.alphaFlattened])
        #expect(done.current == nil)
    }
}
