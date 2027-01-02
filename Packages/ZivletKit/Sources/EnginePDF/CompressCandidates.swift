import Foundation

/// Which of the files Compress made is kept (pure).
enum CompressCandidates {
    struct Candidate: Equatable {
        let url: URL
        let byteCount: Int64
    }

    /// The smallest one, the first of equal ones; nil when none is smaller than the input.
    static func pick(_ candidates: [Candidate], under inputBytes: Int64) -> Candidate? {
        candidates.filter { $0.byteCount > 0 && $0.byteCount < inputBytes }.min { $0.byteCount < $1.byteCount }
    }
}
