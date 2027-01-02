import Darwin
import Dispatch
import ZivletEngineKit

/// Stops the worker when reading an archive outgrows its memory. libarchive turns liblzma's own limit off and
/// offers no other, so a header of a few bytes can ask for a dictionary of gigabytes. A call inside the library cannot
/// be cancelled; the app sees a crashed worker, retries once, and then blames the file, as for a PDF (`PDFWatchdog`).
/// There is no time budget: every block that is read or written asks whether the job was cancelled.
///
/// The ceiling is on the whole process, for the reasons `PDFWatchdog` gives.
public struct ArchiveWatchdog: Sendable {
    /// Calls its argument again and again, and returns what stops it.
    public typealias Poll = @Sendable (@escaping @Sendable () -> Void) -> @Sendable () -> Void
    /// The process's memory footprint in bytes, or nil when it cannot be read.
    public typealias Footprint = @Sendable () -> Int64?

    private static let pollMilliseconds = 100

    private let poll: Poll?
    private let footprint: Footprint
    private let memoryCeiling: Int64
    private let onStuck: @Sendable () -> Void

    public init(
        poll: @escaping Poll = ArchiveWatchdog.dispatchPoll,
        footprint: @escaping Footprint = ArchiveWatchdog.processFootprint,
        memoryCeiling: Int64 = PDFLimits.maxWorkerFootprint, onStuck: @escaping @Sendable () -> Void
    ) {
        self.poll = poll
        self.footprint = footprint
        self.memoryCeiling = memoryCeiling
        self.onStuck = onStuck
    }

    private init() {
        poll = nil
        footprint = { nil }
        memoryCeiling = 0
        onStuck = {}
    }

    /// Watches nothing: tests that run the engine outside the worker.
    public static let off = ArchiveWatchdog()

    /// Runs `step` and looks at the footprint until it ends. A reading that fails is not one past the ceiling.
    func guarding<Value, Failure: Error>(_ step: () throws(Failure) -> Value) throws(Failure) -> Value {
        let (footprint, ceiling, onStuck) = (footprint, memoryCeiling, onStuck)
        let stop = poll? {
            guard let now = footprint(), now > ceiling else { return }
            onStuck()
        }
        defer { stop?() }
        return try step()
    }

    /// A repeating Dispatch timer.
    public static let dispatchPoll: Poll = { tick in
        let interval = DispatchTimeInterval.milliseconds(pollMilliseconds)
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler(handler: tick)
        timer.resume()
        return { timer.cancel() }
    }

    /// This process's footprint: what the system counts against it under memory pressure.
    public static let processFootprint: Footprint = {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { words in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), words, &count)
            }
        }
        return status == KERN_SUCCESS ? Int64(info.phys_footprint) : nil
    }
}
