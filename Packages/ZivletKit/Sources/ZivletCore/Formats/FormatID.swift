/// Every format Zivlet knows: 59 inputs + `html` (output only). Grouped by kind, with `dng` after the
/// rasters it reads like.
public enum FormatID: String, CaseIterable, Codable, Sendable {
    case jpg, png, webp, heic, tiff, avif, bmp, dng, svg, pdf
    case mp3, m4a, wav, flac, ogg, opus, aiff, wma
    case mp4, mov, mkv, webm, avi, wmv, gif
    case srt, vtt
    case docx, pages, md, rtf, rtfd, textClipping, txt, html, epub
    case pptx, ppt, xlsx, xls, ods, csv, tsv
    case zip, tar, gz, rar
    case sevenZ, tbz2, txz, tzst, tlz4, bz2, xz, zst, lz4, iso, cab, lha, cpio
}

/// Mixing family for multi-file rules: GIF mixes as video, PDF and slides as document.
public enum FormatFamily: String, CaseIterable, Codable, Sendable {
    case image, audio, video, document, spreadsheet, subtitle, archive
}

/// Pair-count category. The category of a pair is its source's category.
public enum FormatCategory: String, CaseIterable, Codable, Sendable {
    case raster, svg, audio, video, gif, pdf, document, slides, spreadsheet, subtitle, archive
}

public enum FormatRole: String, Codable, Sendable {
    case inputOnly, outputOnly, inputAndOutput
    /// Opened by a tool (EXTRACT), never converted and never written.
    case toolInput
}
