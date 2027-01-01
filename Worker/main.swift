import Darwin
import Dispatch
import EngineImage
import EnginePDF
import Foundation
import ZivletIPC
import ZivletWorkerCore
import os

// ZivletWorker: an unsandboxed XPC service with the hardened runtime and no entitlements, started
// by launchd at the app's first job. It hosts the image engine, whose PDFs qpdf rewrites, the PDF engine
// (qpdf, only here: D-M7-16) and text recognition (every Vision call) behind WorkerService, accepts only the
// app, and exits 60 s after its last request.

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

/// A qpdf call past its time budget or memory ceiling cannot be cancelled, so the worker stops itself; the app retries
/// once, then blames the file. SIGKILL writes no crash report.
let pdfWatchdog = PDFWatchdog(onStuck: {
    logger.error("A PDF call passed its watchdog budget; stopping the worker")
    kill(getpid(), SIGKILL)
})

let service = WorkerService(
    engines: [PDFRewritingEngine(wrapping: ImageEngine(), watchdog: pdfWatchdog), PDFEngine(watchdog: pdfWatchdog)],
    text: TextReader(), codes: CodeReading(), pdf: PDFPreflightReader(watchdog: pdfWatchdog),
    onIdle: {
        logger.notice("Worker idle; exiting")
        exit(0)
    }, onSelfKill: selfKill(afterMilliseconds:))

let requirement = WorkerPeerPolicy.requirement(own: .current(), peer: WorkerPeerPolicy.appIdentifier)
let listener: AnyObject
do {
    listener = try WorkerXPCHost.listen(service: service, requirement: requirement)
} catch {
    logger.error("Worker listener did not start: \(String(describing: error), privacy: .private)")
    exit(1)
}
logger.notice("Worker started: pid \(getpid(), privacy: .public)")
withExtendedLifetime(listener) { dispatchMain() }
