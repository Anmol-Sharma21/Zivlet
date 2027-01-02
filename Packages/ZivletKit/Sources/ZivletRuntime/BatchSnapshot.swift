import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// The dropped file behind a batch row: where it is and how big it was (the card's "before" size; Retry), and
/// the fallback folder its result goes to when its own folder is read-only (announced on the card).
public struct ItemSource: Sendable, Equatable {
    public let url: URL
    public let byteCount: Int64?
    public let fallbackFolder: URL?

    public init(url: URL, byteCount: Int64?, fallbackFolder: URL? = nil) {
        self.url = url
        self.byteCount = byteCount
        self.fallbackFolder = fallbackFolder
    }

    /// The request's destination is not the source's folder only when `JobRequestFactory` fell back.
    init(_ request: JobRequest) {
        let beside = request.input.url.deletingLastPathComponent().standardizedFileURL.path
        let destination = request.destination.standardizedFileURL
        self.init(
            url: request.input.url, byteCount: request.inputs.reduce(0) { $0 + $1.byteCount },
            fallbackFolder: destination.path == beside ? nil : destination)
    }
}

/// One row of a batch: a job, or a dropped item that was refused before it became one (`job == nil`).
public struct BatchItem: Sendable, Equatable {
    public let job: JobID?
    public let name: String
    public let state: JobState
    public let notes: [PlanNote]
    /// Its share of the batch's progress: the source size in bytes, at least 1.
    public let weight: Double
    public let source: ItemSource?
    /// A hidden folder with the job's working files that could not be removed.
    public let leftBehind: URL?

    public init(
        job: JobID?, name: String, state: JobState, notes: [PlanNote] = [], weight: Double = 1,
        source: ItemSource? = nil, leftBehind: URL? = nil
    ) {
        self.leftBehind = leftBehind
        self.job = job
        self.name = name
        self.state = state
        self.notes = notes
        self.weight = max(1, weight)
        self.source = source
    }

    func with(state: JobState? = nil, notes: [PlanNote]? = nil, leftBehind: URL? = nil) -> BatchItem {
        BatchItem(
            job: job, name: name, state: state ?? self.state, notes: notes ?? self.notes, weight: weight,
            source: source, leftBehind: leftBehind ?? self.leftBehind)
    }
}

/// Everything the HUD shows for one drop, rebuilt from scheduler events by a pure reducer.
public struct BatchSnapshot: Sendable, Equatable {
    public let batch: BatchID
    public let target: FormatID
    /// LOCK · UNLOCK's mode for a protect batch; nil for a conversion.
    public let protect: ProtectSpec.Mode?
    /// The PDF tool whose batch this is; nil for any other.
    public let tool: PDFToolSpec?
    /// How that batch encrypts its ZIPs.
    public let cipher: ZipCipher
    /// EXTRACT's batch: its outputs are what was in the archives, not files of `target`.
    public let isExtraction: Bool
    public let items: [BatchItem]
    public let isFinished: Bool
    /// The batch turns PDFs into text, and text recognition has not been prepared on this Mac yet.
    public let preparesRecognition: Bool
    /// The merge ended for want of a password, and its flow asks for that next: the batch leaves the screen, because
    /// the sheet, or the card of the merge that follows, says the rest.
    public let isAskedAgain: Bool

    /// Refused items weigh as much as the smallest accepted file, so they count without dominating.
    /// Whether a job's hidden folder could not be removed.
    public var hasLeftovers: Bool { items.contains { $0.leftBehind != nil } }

    public init(
        batch: BatchID, target: FormatID, plan: RequestPlan, protect: ProtectSpec.Mode? = nil,
        cipher: ZipCipher = .aes256, tool: PDFToolSpec? = nil, isExtraction: Bool = false,
        preparesRecognition: Bool = false
    ) {
        let refusedWeight = plan.requests.map { Double($0.input.byteCount) }.min() ?? 1
        self.init(
            batch: batch, target: target, protect: protect, cipher: cipher, tool: tool, isExtraction: isExtraction,
            items: plan.requests.map {
                BatchItem(
                    job: $0.id, name: $0.input.fileName, state: .queued, weight: Double($0.input.byteCount),
                    source: ItemSource($0))
            }
                + plan.rejections.map {
                    BatchItem(
                        job: nil, name: $0.url.lastPathComponent, state: .failed($0.error), weight: refusedWeight,
                        source: ItemSource(url: $0.url, byteCount: nil))
                },
            isFinished: false, preparesRecognition: preparesRecognition)
    }

    /// A batch whose jobs come from no `RequestPlan`.
    public init(batch: BatchID, target: FormatID, protect: ProtectSpec.Mode?, items: [BatchItem]) {
        self.init(batch: batch, target: target, protect: protect, items: items, isFinished: false)
    }

    init(
        batch: BatchID, target: FormatID, protect: ProtectSpec.Mode? = nil, cipher: ZipCipher = .aes256,
        tool: PDFToolSpec? = nil, isExtraction: Bool = false, items: [BatchItem], isFinished: Bool,
        preparesRecognition: Bool = false, isAskedAgain: Bool = false
    ) {
        self.batch = batch
        self.target = target
        self.protect = protect
        self.tool = tool
        self.cipher = cipher
        self.isExtraction = isExtraction
        self.items = items
        self.isFinished = isFinished
        self.preparesRecognition = preparesRecognition
        self.isAskedAgain = isAskedAgain
    }

    /// This finished batch of a merge of `fileCount` files, marked when the merge needs one of their passwords.
    func askedAgain(ofFiles fileCount: Int) -> BatchSnapshot {
        let needed = items.compactMap { item -> Int? in
            guard case .failed(let error) = item.state else { return nil }
            return error.inputToUnlock
        }
        guard isFinished, needed.contains(where: { (0..<fileCount).contains($0) }) else { return self }
        return with(items: items, isFinished: true, isAskedAgain: true)
    }

    /// The first page is not read yet. Vision prepares inside its first request and reports nothing meanwhile, so there
    /// is no percent to show.
    public var waitsForRecognition: Bool {
        guard preparesRecognition, case .running = current?.item.state else { return false }
        return items.allSatisfy { $0.job == nil || Self.share($0.state) == 0 }
    }

    public func applying(_ event: JobEvent) -> BatchSnapshot {
        switch event {
        case .changed(let batch, let job, let state) where batch == self.batch:
            return replacing(job) { $0.with(state: state) }
        case .noted(let batch, let job, let notes) where batch == self.batch:
            return replacing(job) { $0.with(notes: notes) }
        case .leftBehind(let batch, let job, let folder) where batch == self.batch:
            return replacing(job) { $0.with(leftBehind: folder) }
        case .finished(let batch) where batch == self.batch:
            return with(items: items, isFinished: true)
        default:
            return self
        }
    }

    private func replacing(_ job: JobID, _ change: (BatchItem) -> BatchItem) -> BatchSnapshot {
        with(items: items.map { $0.job == job ? change($0) : $0 }, isFinished: isFinished)
    }

    /// This batch with other rows or its end; what it is stays.
    private func with(items: [BatchItem], isFinished: Bool, isAskedAgain: Bool = false) -> BatchSnapshot {
        BatchSnapshot(
            batch: batch, target: target, protect: protect, cipher: cipher, tool: tool, isExtraction: isExtraction,
            items: items, isFinished: isFinished, preparesRecognition: preparesRecognition, isAskedAgain: isAskedAgain)
    }

    public var outputs: [PublishedOutput] { items.compactMap(\.state.published) }

    /// What went wrong. A file that is optimal already is not among them (`alreadyOptimal`).
    public var failures: [(name: String, error: JobError)] {
        items.compactMap { item in
            guard case .failed(let error) = item.state, error != .alreadyOptimal else { return nil }
            return (item.name, error)
        }
    }

    public var cancelledCount: Int { items.count { $0.state == .cancelled } }
    public var doneCount: Int { items.count { $0.state.isTerminal } }

    /// Weighted mean of the items (weight = source bytes): finished = 1, running = its fraction (0 while
    /// indeterminate), otherwise 0. Monotonic because each item's state and fraction only move forward.
    public var fraction: Double {
        guard !items.isEmpty else { return 1 }
        let total = items.reduce(0.0) { $0 + $1.weight }
        let done = items.reduce(0.0) { sum, item in sum + item.weight * Self.share(item.state) }
        return min(1, done / total)
    }

    private static func share(_ state: JobState) -> Double {
        switch state {
        case .running(let progress): progress.fraction ?? 0
        case .verifying, .publishing: 1
        default: state.isTerminal ? 1 : 0
        }
    }

    /// The converting item's progress (stage, bytes, ETA), while it runs.
    public var currentProgress: JobProgress? {
        guard case .running(let progress) = current?.item.state else { return nil }
        return progress
    }

    /// The converting item's length is unknown: the HUD shows bytes and an indeterminate bar.
    public var isIndeterminate: Bool { currentProgress.map { $0.fraction == nil } ?? false }

    /// The item currently converting, for "name · 2 of 5".
    public var current: (index: Int, item: BatchItem)? {
        items.enumerated().first { !$0.element.state.isTerminal }.map { ($0.offset, $0.element) }
    }
}
