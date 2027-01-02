import ZivletCore

/// The best quality under a size (pure): one pass at the top of a ladder, then halving over the rest. Sizes need
/// not fall with the rungs; what is found always fits.
enum FitSearch {
    enum Outcome: Equatable {
        /// The largest size seen that is not over the target.
        case fits(QuartzCompressor.Setting, byteCount: Int64)
        /// Every rung tried was over the target, the last one included.
        case unreachable(smallest: Int64)
    }

    static let rungs: [QuartzCompressor.Setting] = [
        .light, .init(dpi: 180, quality: 0.78), .balanced, .init(dpi: 130, quality: 0.62), .strong,
        .init(dpi: 96, quality: 0.45), .init(dpi: 84, quality: 0.4), .init(dpi: 72, quality: 0.35),
    ]

    /// The top rung, then at most three halvings of the other seven; the plan allows six.
    static let mostPasses = 4

    static func run(
        target: Int64, encode: (QuartzCompressor.Setting) throws(JobError) -> Int64
    ) throws(JobError) -> Outcome {
        var best: (rung: QuartzCompressor.Setting, byteCount: Int64)?
        var smallest = Int64.max
        var (low, high) = (0, rungs.count - 1)
        var index = 0
        while low <= high {
            let byteCount = try encode(rungs[index])
            smallest = min(smallest, byteCount)
            if byteCount <= target {
                if byteCount > best?.byteCount ?? -1 { best = (rungs[index], byteCount) }
                high = index - 1
            } else {
                low = index + 1
            }
            index = (low + high) / 2
        }
        guard let best else { return .unreachable(smallest: smallest) }
        return .fits(best.rung, byteCount: best.byteCount)
    }
}
