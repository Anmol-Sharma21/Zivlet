import Darwin
import Dispatch
import EngineArchive
import EngineImage
import EngineOfficeCrypto
import EnginePDF
import EngineVision
import Foundation
import ZivletEngineKit
import ZivletIPC
import ZivletWorkerCore
import os

// ZivletWorker: an XPC service in the App Sandbox with the hardened runtime, started by
// launchd at the app's first job. It reaches only the files a request brings access to, and starts no process. It hosts
// the image engine, whose PDFs qpdf rewrites, the PDF engine (qpdf, only here), the Office engine (only
// here too), the archive engine (libarchive, only here) and text recognition (every Vision call)
// behind WorkerService, accepts only the app and its command-line tool, and exits 60 s after its last request.

let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "scheduler")

// ImageIO and the text engines read UTF-8 file names.
setlocale(LC_CTYPE, "UTF-8")

/// The DEBUG smoke run's real crash: SIGKILL writes no crash report.
@Sendable func selfKill(afterMilliseconds milliseconds: Int) {
    #if DEBUG
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(max(0, milliseconds))) {
            kill(getpid(), SIGKILL)
        }
    #endif
}

/// A qpdf call or a PDFKit page step past its time budget or memory ceiling cannot be cancelled, so the worker stops
/// itself; the app retries once, then blames the file. SIGKILL writes no crash report.
let pdfWatchdog = PDFWatchdog(onStuck: {
    logger.error("A PDF call passed its watchdog budget; stopping the worker")
    kill(getpid(), SIGKILL)
})

/// One recogniser for Copy Text and PDF conversions, so the one-time preparation serves both.
let textRecognizer = VisionTextRecognizer()

/// libarchive has no memory limit that reaches every decoder, so the same ceiling guards it.
let archiveWatchdog = ArchiveWatchdog(onStuck: {
    logger.error("An archive passed the worker's memory ceiling; stopping the worker")
    kill(getpid(), SIGKILL)
})

let service = WorkerService(
    engines: [
        PDFRewritingEngine(wrapping: ImageEngine(), watchdog: pdfWatchdog),
        PDFEngine(watchdog: pdfWatchdog, recognizer: textRecognizer), OfficeEngine(),
        ArchiveEngine(watchdog: archiveWatchdog),
    ],
    text: TextReader(
        recognizer: textRecognizer, capabilities: { .current.with(modelStore: ModelStore.current()) },
        watchdog: pdfWatchdog),
    codes: CodeReading(watchdog: pdfWatchdog),
    pdf: PDFPreflightReader(watchdog: pdfWatchdog), office: OfficeProbeReader(),
    archives: ArchiveInspector(watchdog: archiveWatchdog), creator: ZipCreator(watchdog: archiveWatchdog),
    onIdle: {
        logger.notice("Worker idle; exiting")
        exit(0)
    }, onSelfKill: selfKill(afterMilliseconds:))

/// Whoever takes this process over by a hostile file must find it confined, so without the sandbox it answers nothing.
let isConfined = ProcessConfinement.isSandboxed && ProcessConfinement.forbidNewProcesses()
if !isConfined { logger.fault("The worker is not sandboxed; it refuses every request") }

let requirement = WorkerPeerPolicy.callers(own: .current())
let listener: AnyObject
do {
    listener = try WorkerXPCHost.listen(service: service, isConfined: isConfined, requirement: requirement)
} catch {
    logger.error("Worker listener did not start: \(String(describing: error), privacy: .private)")
    exit(1)
}
logger.notice("Worker started: pid \(getpid(), privacy: .public)")
withExtendedLifetime(listener) { dispatchMain() }
