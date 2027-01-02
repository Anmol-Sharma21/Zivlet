import Foundation

extension OutputNamer {
    /// Options that pick a tool's suffix variant.
    public struct ToolNaming: Sendable, Equatable {
        public let metadata: MetadataNaming
        public let speed: Double
        public let channels: ChannelNaming
        public let snapshotCount: Int

        public init(
            metadata: MetadataNaming = .removeAll, speed: Double = 2.0, channels: ChannelNaming = .mono,
            snapshotCount: Int = 1
        ) {
            self.metadata = metadata
            self.speed = speed
            self.channels = channels
            self.snapshotCount = snapshotCount
        }
    }

    /// `<base> <suffix>` plus the tool's output extension; nil for tools without an output (Read QR).
    /// Multi-input tools pass the first file as `source`.
    public func tool(
        _ tool: ToolID, source fileName: String, format: FormatID, naming: ToolNaming = ToolNaming()
    ) -> OutputName? {
        guard let suffix = suffix(tool, format: format, naming: naming) else { return nil }
        let ext = outputExtension(tool, format: format, naming: naming)
        return OutputName(stem: "\(baseName(of: fileName)) \(suffix)", validExtension: ext)
    }

    /// LOCK · UNLOCK: `<base> Locked` for Lock and Change, `<base> Unlocked` for Unlock, with the
    /// format's own extension. A name that
    /// already ends in the other word has it replaced, not appended (`Report Locked.pdf` → `Report Unlocked.pdf`).
    public func protect(source fileName: String, mode: ProtectSpec.Mode, format: FormatID) -> OutputName {
        let base = baseName(of: fileName)
        let ending = [Self.lockedSuffix, Self.unlockedSuffix].map { " " + $0 }.first { ending in
            base.count > ending.count && base.hasSuffix(ending)
        }
        let stem = ending.map { String(base.dropLast($0.count)) } ?? base
        let suffix = mode == .unlock ? Self.unlockedSuffix : tools.spec(.protect).outputSuffix ?? Self.lockedSuffix
        return OutputName(stem: "\(stem) \(suffix)", validExtension: protectedExtension(of: fileName, format: format))
    }

    /// LOCK on any files: `report Locked.zip`, `Photos Locked.zip`, `3 Files Locked.zip`. A folder's name has
    /// no extension to lose.
    public func lockedArchive(members: [(name: String, isFolder: Bool)]) -> OutputName {
        let first = members.first.map { $0.isFolder ? $0.name : baseName(of: $0.name) } ?? ""
        let stem = members.count == 1 ? first : "\(members.count) Files"
        return OutputName(
            stem: "\(stem) \(Self.lockedSuffix)", validExtension: registry.format(.zip).canonicalExtension)
    }

    /// A PDF is always `.pdf`; the other families keep the input's extension, since it says which variant it is.
    private func protectedExtension(of fileName: String, format: FormatID) -> String {
        let canonical = registry.format(format).canonicalExtension
        guard format != .pdf else { return canonical }
        let own = (fileName as NSString).pathExtension.lowercased()
        return own.isEmpty ? canonical : own
    }

    /// The name a job's output is published under: a conversion's, or its tool's.
    public func output(for request: JobRequest) -> OutputName {
        switch request.operation {
        case .convert(let target): conversion(source: request.input.fileName, target: target)
        case .protect(let spec): protect(source: request.input.fileName, mode: spec.mode, format: request.input.format)
        case .pdfTool(let spec): pdfTool(spec, source: request.input.fileName)
        case .extract: extracted(source: request.input.fileName)
        }
    }

    /// `X Merged.pdf`, `X Compressed.pdf`, and the folder `X Pages` for a split.
    private func pdfTool(_ spec: PDFToolSpec, source fileName: String) -> OutputName {
        let id: ToolID =
            switch spec {
            case .merge: .pdfCombine
            case .split: .pdfSplit
            case .compress: .shrink
            }
        return tool(id, source: fileName, format: .pdf) ?? conversion(source: fileName, target: .pdf)
    }

    /// The folder a job's output is published under when it wrote several files: a conversion's pages
    /// folder, or a split's. Nil for a job that only ever writes one file.
    public func outputFolder(for request: JobRequest) -> OutputName? {
        switch request.operation {
        case .convert(let target): pagesFolder(source: request.input.fileName, target: target)
        case .pdfTool(.split(let mode)): pdfTool(.split(mode), source: request.input.fileName)
        case .extract: extracted(source: request.input.fileName)
        case .protect, .pdfTool: nil
        }
    }

    /// `X Extracted`, a folder; a RAR set's is named after the set, not after a part of it.
    public func extracted(source fileName: String) -> OutputName {
        let name = RARVolumeName(fileName: fileName).map { $0.base + ".rar" } ?? fileName
        return tool(.archiveUnpack, source: name, format: .zip)
            ?? OutputName(stem: baseName(of: name), validExtension: nil)
    }

    /// One numbered part of a split PDF: `X 001.pdf`.
    public func splitPart(base: String, index: Int, count: Int) -> String {
        Self.splitItem(base: base, ending: Self.padded(index, count: count))
    }

    public enum SplitHalf: String, Sendable { case odd = "Odd", even = "Even" }

    /// The odd or even pages of a split PDF: `X Odd.pdf`.
    public func splitHalf(base: String, _ half: SplitHalf) -> String {
        Self.splitItem(base: base, ending: half.rawValue)
    }

    /// A long base is shortened, never the ending that tells the files of one split apart.
    private static func splitItem(base: String, ending: String) -> String {
        let tail = " \(ending).pdf"
        var stem = OutputName(stem: base, validExtension: nil).stem
        while !stem.isEmpty, (stem + tail).utf8.count > OutputName.maxBytes { stem.removeLast() }
        return stem + tail
    }

    static let lockedSuffix = "Locked"
    static let unlockedSuffix = "Unlocked"

    func suffix(_ tool: ToolID, format: FormatID, naming: ToolNaming) -> String? {
        switch tool {
        case .stripMetadata where registry.format(format).family == .image:
            naming.metadata == .edit ? "Metadata Edited" : "Metadata Removed"
        case .videoSpeed:
            "Speed \(naming.speed.description)x"
        case .audioChannelMix:
            naming.channels.rawValue
        case .videoFrameGrab:
            naming.snapshotCount > 1 ? "Snapshots" : "Snapshot"
        default:
            tools.spec(tool).outputSuffix
        }
    }

    /// The output extension; nil means the tool writes a folder.
    func outputExtension(_ tool: ToolID, format: FormatID, naming: ToolNaming) -> String? {
        let sameExtension = registry.format(format).canonicalExtension
        switch tool {
        case .shrink:
            return format == .wav || format == .aiff ? "flac" : sameExtension
        case .videoFrameGrab:
            return naming.snapshotCount > 1 ? nil : "png"
        case .imageMarkup, .imageCollage:
            return "png"
        case .videoClips, .pdfSplit, .archiveUnpack:
            return nil
        case .pdfFromImages, .pdfCombine:
            return "pdf"
        case .videoJoin, .audioWaveform:
            return "mp4"
        case .copyText:
            return "txt"
        default:
            return sameExtension
        }
    }
}
