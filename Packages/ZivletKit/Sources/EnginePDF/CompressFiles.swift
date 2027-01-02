import Darwin
import Foundation
import ZivletCore

/// The files Compress makes on the way, beside the staged file. Their names are of the shape the runtime's cleanup
/// takes for an encoder's temporary files, so a worker that dies leaves nothing for good.
struct CompressFiles {
    enum Name: String, CaseIterable {
        /// A locked input under a one-off password.
        case relocked
        /// What PDFKit wrote.
        case redrawn
        /// That with the input's own encryption.
        case locked
        /// The two lossless candidates.
        case streamsKept, recompressed
        /// The best pass of a fit so far.
        case best
    }

    let staged: URL

    func url(_ name: Name) -> URL {
        staged.deletingLastPathComponent().appending(
            path: ".\(staged.lastPathComponent)-\(name.rawValue)", directoryHint: .notDirectory)
    }

    func candidate(_ name: Name) -> CompressCandidates.Candidate {
        CompressCandidates.Candidate(url: url(name), byteCount: PDFEngine.size(of: url(name)))
    }

    func remove(_ names: [Name] = Name.allCases) {
        for name in names { unlink(url(name).path) }
    }

    /// Both names are in the job's own private folder, and the staged one is Zivlet's.
    static func move(_ file: URL, to target: URL) throws(JobError) {
        guard rename(file.path, target.path) == 0 else { throw .writeFailed(PDFEngine.writeMessage) }
    }
}
