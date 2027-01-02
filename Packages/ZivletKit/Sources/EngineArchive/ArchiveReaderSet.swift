import CArchive
import ZivletCore

/// What libarchive may take a file for: formats and compressions are named one by one, per kind of file, and
/// everything else in the library stays off. Nothing here can start a program.
struct ArchiveReaderSet: Sendable, Equatable {
    enum Format: Sendable, CaseIterable {
        case zip, sevenZip, rar, rar5, tar, cpio, iso9660, cab, lha
        /// One compressed file without an archive around it; only ever used with one compression.
        case raw
    }

    enum Filter: Sendable, CaseIterable {
        case gzip, bzip2, xz, lzma, lzip, zstd, lz4, compress
    }

    let formats: [Format]
    /// The one compression that must wrap the file; with none listed, nothing may. What it holds is unpacked by an
    /// `UnpackedBytes`, and libarchive only looks for a second one.
    let filters: [Filter]

    private init(_ formats: [Format], _ filters: [Filter] = [], mayBeOneFile: Bool = false) {
        self.formats = formats
        self.filters = filters
        self.mayBeOneFile = mayBeOneFile
    }

    /// The ways to read a file of this format, in the order to try them; empty when it is no archive.
    static func sets(for format: FormatID) -> [ArchiveReaderSet] {
        switch format {
        case .zip: [.init([.zip])]
        case .sevenZ: [.init([.sevenZip])]
        case .rar: [.init([.rar, .rar5])]
        case .tar: [.init([.tar])]
        case .cpio: [.init([.cpio])]
        case .iso: [.init([.iso9660])]
        case .cab: [.init([.cab])]
        case .lha: [.init([.lha])]
        case .gz: tarOrOneFile(.gzip)
        case .bz2: tarOrOneFile(.bzip2)
        case .xz: tarOrOneFile(.xz)
        case .zst: tarOrOneFile(.zstd)
        case .lz4: tarOrOneFile(.lz4)
        case .tbz2: [.init([.tar], [.bzip2])]
        case .txz: [.init([.tar], [.xz])]
        case .tzst: [.init([.tar], [.zstd])]
        case .tlz4: [.init([.tar], [.lz4])]
        default: []
        }
    }

    private static func tarOrOneFile(_ filter: Filter) -> [ArchiveReaderSet] {
        [.init([.tar], [filter], mayBeOneFile: true), .init([.raw], [filter])]
    }

    var isOneFile: Bool { formats == [.raw] }
    /// A tar in a compression that is as often around a single file.
    let mayBeOneFile: Bool

    /// Turns the set on. libarchive answers ARCHIVE_WARN for a compression it would hand to another program, so only
    /// ARCHIVE_OK will do.
    func enable(on archive: OpaquePointer) throws(JobError) {
        for format in formats {
            guard Self.enable(format, on: archive) == ARCHIVE_OK else { throw Self.missing }
        }
        for filter in filters {
            guard Self.enable(filter, on: archive) == ARCHIVE_OK else { throw Self.missing }
        }
        guard !isOneFile || archive_read_support_format_empty(archive) == ARCHIVE_OK else { throw Self.missing }
    }

    private static let missing = JobError.internalInvariant("The archive library lacks a format Zivlet reads.")

    private static func enable(_ format: Format, on archive: OpaquePointer) -> Int32 {
        switch format {
        case .zip: archive_read_support_format_zip_seekable(archive)
        case .sevenZip: archive_read_support_format_7zip(archive)
        case .rar: archive_read_support_format_rar(archive)
        case .rar5: archive_read_support_format_rar5(archive)
        case .tar: archive_read_support_format_tar(archive)
        case .cpio: archive_read_support_format_cpio(archive)
        case .iso9660: archive_read_support_format_iso9660(archive)
        case .cab: archive_read_support_format_cab(archive)
        case .lha: archive_read_support_format_lha(archive)
        case .raw: archive_read_support_format_raw(archive)
        }
    }

    static func enable(_ filter: Filter, on archive: OpaquePointer) -> Int32 {
        switch filter {
        case .gzip: archive_read_support_filter_gzip(archive)
        case .bzip2: archive_read_support_filter_bzip2(archive)
        case .xz: archive_read_support_filter_xz(archive)
        case .lzma: archive_read_support_filter_lzma(archive)
        case .lzip: archive_read_support_filter_lzip(archive)
        case .zstd: archive_read_support_filter_zstd(archive)
        case .lz4: archive_read_support_filter_lz4(archive)
        case .compress: archive_read_support_filter_compress(archive)
        }
    }
}
