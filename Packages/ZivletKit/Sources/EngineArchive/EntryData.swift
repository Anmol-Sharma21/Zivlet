import Foundation
import ZivletCore
import ZivletEngineKit

/// Hands on one entry's data in order, with its holes as zeros, and holds the entry to the size its header claims. The
/// budget is asked before anything is handed on, so a lying header never gets more written than the archive may.
struct EntryData {
    typealias Sink = (UnsafeRawBufferPointer) throws(JobError) -> Void

    private static let zeros = Data(count: 64 * 1024)

    let reader: LibArchiveReader
    /// What was read of the archive before this reader opened it: an earlier pass counts too.
    var consumedBefore: Int64 = 0
    let flag: CancellationFlag

    /// `size` is the header's, nil when it gives none. Returns how long the data is.
    @discardableResult
    func copy(size: Int64?, budget: inout ArchiveBudget, to sink: Sink) throws(JobError) -> Int64 {
        var position: Int64 = 0
        while let block = try reader.read() {
            if flag.isCancelled { throw .cancelled }
            let count = Int64(block.bytes.count)
            guard count > 0 else { continue }
            try budget.willWrite(offset: block.offset, count: count, consumed: consumed)
            // `willWrite` has refused a negative offset, and an end past any size there is.
            let (end, overflow) = block.offset.addingReportingOverflow(count)
            guard block.offset >= position, !overflow, end <= size ?? .max else {
                throw .unsupportedInput(.archiveDamaged)
            }
            try fill(block.offset - position, sink)
            try sink(block.bytes)
            position = end
        }
        guard let size, position < size else { return position }
        // Less data than the header claims is a hole only when the archive itself says that it ends there.
        guard reader.dataEnd == size else { throw .unsupportedInput(.archiveDamaged) }
        try budget.willWrite(offset: size, count: 0, consumed: consumed)
        try fill(size - position, sink)
        return size
    }

    private var consumed: Int64 { consumedBefore + reader.consumed }

    private func fill(_ count: Int64, _ sink: Sink) throws(JobError) {
        var rest = count
        while rest > 0 {
            if flag.isCancelled { throw .cancelled }
            let part = Int(min(rest, Int64(Self.zeros.count)))
            // Typed throws do not pass through `withUnsafeBytes`.
            try Self.zeros.withUnsafeBytes { bytes in
                Result { () throws(JobError) in try sink(UnsafeRawBufferPointer(rebasing: bytes[..<part])) }
            }.get()
            rest -= Int64(part)
        }
    }
}
