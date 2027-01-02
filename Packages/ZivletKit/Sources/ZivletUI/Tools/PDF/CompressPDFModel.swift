import Foundation
import ZivletCore
import ZivletEngineKit
import ZivletRuntime
import ZivletSettings

/// COMPRESS's remembered choices. Other families add their own fields, so a missing one is its default.
nonisolated public struct CompressOptions: RememberedToolOptions {
    public enum Level: String, Codable, Sendable, CaseIterable {
        case light, balanced, strong, lossless

        var label: String {
            switch self {
            case .light: "Light"
            case .balanced: "Balanced"
            case .strong: "Strong"
            case .lossless: "Lossless"
            }
        }

        var spec: CompressLevel {
            switch self {
            case .light: .light
            case .balanced: .balanced
            case .strong: .strong
            case .lossless: .lossless
            }
        }
    }

    public static let defaults = CompressOptions(pdfLevel: .balanced, fitMB: nil)

    public let pdfLevel: Level
    /// The size to fit under, when that is on.
    public let fitMB: Double?

    public init(pdfLevel: Level, fitMB: Double?) {
        self.pdfLevel = pdfLevel
        self.fitMB = fitMB
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        pdfLevel = try values.decodeIfPresent(Level.self, forKey: .pdfLevel) ?? .balanced
        fitMB = try values.decodeIfPresent(Double.self, forKey: .fitMB)
    }
}

/// A size typed in megabytes of 1,000,000 bytes, as Finder counts them.
enum MegabyteEntry {
    enum Problem: Error { case notASize, tooLarge }

    static let bytesPerMB = 1_000_000.0
    static let maxMB = Int(Double(CompressLevel.fitBytes.upperBound) / bytesPerMB)

    /// Plain digits with at most one decimal separator, the one this Mac writes: "1,000" is never guessed at.
    static func bytes(_ text: String, separator: String) -> Result<Int64, Problem> {
        let parts = text.trimmingCharacters(in: .whitespaces).components(separatedBy: separator)
        let digits = parts.joined()
        guard parts.count <= 2, !digits.isEmpty, digits.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
            let megabytes = Double(parts.joined(separator: "."))
        else { return .failure(.notASize) }
        guard megabytes <= Double(maxMB) else { return .failure(.tooLarge) }
        let bytes = Int64((megabytes * bytesPerMB).rounded())
        return bytes < CompressLevel.fitBytes.lowerBound ? .failure(.notASize) : .success(bytes)
    }

    static func text(_ megabytes: Double, separator: String) -> String {
        let text = megabytes == megabytes.rounded() ? String(format: "%.0f", megabytes) : String(megabytes)
        return text.replacingOccurrences(of: ".", with: separator)
    }
}

/// The Compress PDF window: a level, or a size to fit under. A file with form fields or a signature starts
/// with Lossless, which redraws nothing.
struct CompressPDFModel: @MainActor PDFToolModel {
    static let firstSize = "10"

    private(set) var files: [PDFToolFile]
    private(set) var fitsUnder: Bool
    private(set) var fitText: String
    private let remembered: CompressOptions
    private let separator: String
    /// Nil until the person picks one.
    private var chosen: CompressOptions.Level?

    init(files: [URL], remembered: CompressOptions, decimalSeparator: String) {
        self.files = [PDFToolFile](files)
        self.remembered = remembered
        separator = decimalSeparator
        fitsUnder = remembered.fitMB != nil
        fitText = remembered.fitMB.map { MegabyteEntry.text($0, separator: decimalSeparator) } ?? Self.firstSize
    }

    var level: CompressOptions.Level {
        chosen ?? (files.contains { $0.hasFields || $0.isSigned } ? .lossless : remembered.pdfLevel)
    }

    func with(facts: [PDFFileFacts]) -> Self { changed { $0.files = files.with(facts: facts) } }
    func choosing(_ level: CompressOptions.Level) -> Self { changed { $0.chosen = level } }
    func fitting(_ isOn: Bool) -> Self { changed { $0.fitsUnder = isOn } }
    func typing(_ text: String) -> Self { changed { $0.fitText = text } }

    private func changed(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }

    /// What the choice does to these files, in full sentences under the controls.
    var captions: [String] { fieldCaptions + signatureCaptions + lockCaptions }

    private var isOne: Bool { files.count == 1 }

    private var fieldCaptions: [String] {
        guard files.contains(where: \.hasFields) else { return [] }
        guard !fitsUnder && level == .lossless else { return ["Form fields may stop working."] }
        return ["\(isOne ? "This PDF has" : "Some of these PDFs have") form fields. Lossless keeps them working."]
    }

    private var signatureCaptions: [String] {
        guard files.contains(where: \.isSigned) else { return [] }
        return [
            isOne
                ? "Its digital signature won't be valid in the new file."
                : "Digital signatures won't be valid in the new files."
        ]
    }

    /// What is behind a password is not known here, so the level chosen first may be the wrong one for it.
    private var lockCaptions: [String] {
        guard files.contains(where: { $0.facts == .locked }) else { return [] }
        return isOne
            ? [
                "This PDF is locked, so it couldn't be checked for form fields or a signature.",
                "Stays locked with the same password.",
            ]
            : [
                "Locked PDFs couldn't be checked for form fields or signatures.",
                "Locked PDFs stay locked with the same passwords.",
            ]
    }

    var window: ToolWindowModel {
        window(
            .shrink, title: files.count == 1 ? "Compress PDF" : "Compress PDFs", apply: "Compress",
            reason: files.refusal ?? sizeProblem)
    }

    var request: PDFToolRequest? { request(spec.map(PDFToolSpec.compress)) }

    /// What the next window starts with. A level the window chose for a form is not the person's choice.
    var options: CompressOptions {
        let megabytes = fitsUnder ? (try? size.get()).map { Double($0) / MegabyteEntry.bytesPerMB } : nil
        return CompressOptions(pdfLevel: chosen ?? remembered.pdfLevel, fitMB: megabytes)
    }

    private var size: Result<Int64, MegabyteEntry.Problem> { MegabyteEntry.bytes(fitText, separator: separator) }

    private var spec: CompressLevel? {
        guard fitsUnder else { return level.spec }
        return (try? size.get()).map { .fitUnder(bytes: $0) }
    }

    private var sizeProblem: String? {
        guard fitsUnder, case .failure(let problem) = size else { return nil }
        return switch problem {
        case .notASize: "Type a size in MB, like 10."
        case .tooLarge: "Type \(MegabyteEntry.maxMB) MB or less."
        }
    }
}
