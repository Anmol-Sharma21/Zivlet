import Foundation
import OfficeTestSupport
import ZivletCore

/// The files the smoke and the oracle start from, with made-up text. They are packages by their shape only: no
/// Office program has opened them.
enum ProbeFixtures {
    private static let legacyKeyBits = 128

    /// Writes nothing over a file that is there.
    static func write(to folder: URL, legacyPassword: JobSecret) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let report = OOXMLFixtures.docx.package(.small)
        let files: [(name: String, bytes: Data)] = [
            ("Report.docx", report),
            ("Sheet.xlsx", OOXMLFixtures.xlsx.package(.small)),
            ("Deck.pptx", OOXMLFixtures.pptx.package(.small)),
            ("Macro.docm", OOXMLFixtures.docm.package(.small)),
            ("Binary.xlsb", OOXMLFixtures.xlsb.package(.small)),
            ("Big.docx", OOXMLFixtures.docx.package(.wide)),
            ("Legacy.docx", legacy(report, legacyPassword)),
            ("IRM.docx", HostileCFB.rightsManagedFile()),
        ]
        for file in files { try file.bytes.write(to: folder.appending(path: file.name), options: .withoutOverwriting) }
    }

    /// The report as Office 2007 would lock it.
    private static func legacy(_ package: Data, _ password: JobSecret) -> Data {
        let typed = password.withBytes { String(bytes: $0, encoding: .utf8) ?? "" }
        let units = typed.utf16.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] }
        return StandardTestWriter(keyBits: legacyKeyBits).file(package: package, password: units)
    }
}
