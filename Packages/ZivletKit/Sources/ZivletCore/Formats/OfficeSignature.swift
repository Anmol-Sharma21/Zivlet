import Foundation

/// What a file's first eight bytes say about an Office document: an open one is a ZIP package, a locked one a
/// compound file ([MS-CFB] 2.2). Both also hold other things, so the worker's probe looks further.
public enum OfficeSignature: Sendable, Equatable {
    case zipPackage, compoundFile, other

    /// The bytes looked at; a shorter file is neither.
    public static let byteCount = 8
    private static let zip: [UInt8] = [0x50, 0x4B, 3, 4]
    private static let compound: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]

    public static func classify(_ header: Data) -> OfficeSignature {
        guard header.count >= byteCount else { return .other }
        if header.starts(with: zip) { return .zipPackage }
        return header.starts(with: compound) ? .compoundFile : .other
    }
}
