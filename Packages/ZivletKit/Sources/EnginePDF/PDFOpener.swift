import Darwin
import EngineVision
import Foundation
import PDFKit
import ZivletCore
import ZivletEngineKit

/// A PDF as a conversion reads it with PDFKit: the file and the password PDFKit opens it with.
struct ReadablePDF: Sendable {
    let url: URL
    let password: JobSecret?
    /// The input had a password, or restrictions its owner password lifted; the output has neither.
    let wasProtected: Bool
    /// `url` is Zivlet's own copy under a one-off password.
    var isCopy = false

    /// Call when the reading is over, however it ended.
    func discard() {
        guard isCopy else { return }
        unlink(url.path)
        password?.wipe()
    }
}

/// Opening a PDF to copy what is on its pages: with its password in every Unicode
/// form, and only when the file allows copying or its owner password was typed.
extension PDFEngine {
    /// PDFKit cannot use every password qpdf can. A file with such a one is read from a copy beside
    /// `staged`, locked with a password that is made for it and forgotten; nothing unlocked reaches the disk.
    func openToRead(_ source: URL, _ secrets: JobSecrets?, staged: URL) throws(JobError) -> ReadablePDF {
        try Self.refuseStrayPasswords(secrets, otherInputs: 0)
        try PDFLimits.check(fileAt: source)
        let typed = Self.opening(secrets)
        // qpdf first: PDFKit opens a file locked with a certificate as if it were not locked and draws nothing of it,
        // and cannot tell a wrong password from one without the right.
        let facts = try openInput(source, typed)
        guard let document = LockedPDF.open(source, password: typed, watchdog: watchdog) else {
            throw .unsupportedInput(.pdfDamaged)
        }
        if !document.isLocked, LockedPDF.mayCopy(document) {
            return ReadablePDF(url: source, password: typed, wasProtected: facts.encryption != .none && typed != nil)
        }
        guard let typed, facts.matched.includesOwner || facts.permissions.contains(.copy) else {
            throw .permissionNeeded(.extract, input: 0)
        }
        return try copy(source, typed, staged: staged)
    }

    private func copy(_ source: URL, _ typed: JobSecret, staged: URL) throws(JobError) -> ReadablePDF {
        let copy = ReadablePDF(
            url: CompressFiles(staged: staged).url(.relocked), password: JobSecret(utf8: UUID().uuidString),
            wasProtected: true, isCopy: true)
        unlink(copy.url.path)  // What a crash left here on a job's first attempt.
        do throws(JobError) {
            try withForm(of: typed, opening: source) { form throws(JobError) in
                try guarded(inputBytes: Self.size(of: source)) { () throws(PDFEngineError) in
                    guard let oneOff = copy.password else { throw .internalFailure }
                    try QPDFWriterBridge.write(
                        source, password: form, limits: limits,
                        mode: .encryptR6(R6Parameters(user: oneOff, owner: oneOff, permissions: .all)), to: copy.url)
                }
            }
        } catch {
            copy.discard()
            throw error
        }
        return copy
    }

    /// The document of a file `openToRead` passed.
    func document(_ readable: ReadablePDF) throws(JobError) -> PDFDocument {
        guard let document = LockedPDF.open(readable.url, password: readable.password, watchdog: watchdog),
            !document.isLocked
        else { throw .unsupportedInput(.pdfDamaged) }
        return document
    }

    /// 1 to `PDFLimits.maxRenderingPages` pages.
    static func checkPages(of document: PDFDocument) throws(JobError) {
        guard document.pageCount > 0 else { throw .unsupportedInput(.pdfDamaged) }
        guard document.pageCount <= PDFLimits.maxRenderingPages else { throw .unsupportedInput(.tooManyPages) }
    }
}
