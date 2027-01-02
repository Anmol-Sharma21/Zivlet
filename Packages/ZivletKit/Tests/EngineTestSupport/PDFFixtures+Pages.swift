import CoreGraphics
import Foundation

/// PDFs for the page tools: a field, a bookmark list, a photo and a long text, in our own bytes.
extension PDFFixtures {
    /// One page with one text field, always called `name`, so two such files merged clash.
    @discardableResult
    public static func namedField(in dir: URL, name: String, value: String = "Zivlet") throws -> URL {
        let field =
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) /V (\(value)) /Rect [72 600 312 628] /P 3 0 R >>"
        return try raw(
            in: dir, name: name,
            objects: objects(catalog: "/AcroForm << /Fields [5 0 R] >>", page: "/Annots [5 0 R]", extra: [field]))
    }

    /// One page with `count` text fields of different names.
    public static func textFields(in dir: URL, name: String, count: Int) throws -> URL {
        let ids = (0..<count).map { "\(5 + $0) 0 R" }.joined(separator: " ")
        let fields = (0..<count).map {
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (text\($0)) /Rect [72 \($0 * 20) 312 \($0 * 20 + 15)] /P 3 0 R >>"
        }
        return try raw(
            in: dir, name: name,
            objects: objects(catalog: "/AcroForm << /Fields [\(ids)] >>", page: "/Annots [\(ids)]", extra: fields))
    }

    /// Two pages that show one text field each: the same one, with a widget on either page.
    @discardableResult
    public static func fieldOnTwoPages(in dir: URL, name: String = "spanning.pdf") throws -> URL {
        let widget = { (page: Int) in
            "<< /Type /Annot /Subtype /Widget /Parent 5 0 R /Rect [72 600 312 628] /P \(page) 0 R >>"
        }
        let page = { (widget: Int) in
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [\(widget) 0 R] >>"
        }
        return try raw(
            in: dir, name: name,
            objects: [
                "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [5 0 R] >> >>",
                "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>", page(6), page(7),
                "<< /FT /Tx /T (name) /V (Zivlet) /Kids [6 0 R 7 0 R] >>", widget(3), widget(4),
            ])
    }

    /// Every page shows `fields` text fields of its own and one that all pages share, all under one field "form".
    public static func formTree(in dir: URL, name: String = "tree.pdf", pages: Int, fields: Int) throws -> URL {
        // 1 catalog, 2 page tree, 3 "form", 4 the shared field, then each page followed by its widgets.
        let pageID = { (page: Int) in 5 + page * (fields + 2) }
        let ids = { (numbers: [Int]) in numbers.map { "\($0) 0 R" }.joined(separator: " ") }
        let widget = { (page: Int, row: Int, entries: String) in
            "<< /Type /Annot /Subtype /Widget /Rect [72 \(row * 20) 312 \(row * 20 + 15)] /P \(pageID(page)) 0 R "
                + "\(entries) >>"
        }
        let own = (0..<pages).flatMap { page in
            let shown = (1...fields + 1).map { pageID(page) + $0 }
            return ["<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [\(ids(shown))] >>"]
                + [widget(page, 0, "/Parent 4 0 R")]
                + (1...fields).map { widget(page, $0, "/Parent 3 0 R /T (p\(page)f\($0)) /FT /Tx /V (\(page)-\($0))") }
        }
        let kids = (0..<pages).flatMap { page in (2...fields + 1).map { pageID(page) + $0 } }
        return try raw(
            in: dir, name: name,
            objects: [
                "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [3 0 R] >> >>",
                "<< /Type /Pages /Kids [\(ids((0..<pages).map(pageID)))] /Count \(pages) >>",
                "<< /T (form) /Kids [4 0 R \(ids(kids))] >>",
                "<< /T (all) /Parent 3 0 R /FT /Tx /V (same) /Kids [\(ids((0..<pages).map { pageID($0) + 1 }))] >>",
            ] + own)
    }

    /// Two pages labelled "A-1" and "A-2", the first with a link to the second.
    public static func labelled(in dir: URL, name: String = "labelled.pdf") throws -> URL {
        try raw(
            in: dir, name: name,
            objects: [
                "<< /Type /Catalog /Pages 2 0 R /PageLabels << /Nums [0 << /S /D /P (A-) >>] >> >>",
                "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 612 792] >>",
                "<< /Type /Page /Parent 2 0 R /Annots [5 0 R] >>", "<< /Type /Page /Parent 2 0 R >>",
                "<< /Type /Annot /Subtype /Link /Rect [0 0 50 50] /P 3 0 R /Dest [4 0 R /Fit] >>",
            ])
    }

    /// One page and two top-level bookmarks, the first with a child.
    @discardableResult
    public static func outlined(in dir: URL, name: String = "outlined.pdf") throws -> URL {
        let extra = [
            "<< /Type /Outlines /First 6 0 R /Last 7 0 R /Count 2 >>",
            "<< /Title (One) /Parent 5 0 R /Next 7 0 R /First 8 0 R /Last 8 0 R /Count -1 /Dest [3 0 R /Fit] >>",
            "<< /Title (Two) /Parent 5 0 R /Prev 6 0 R /Dest [3 0 R /Fit] >>",
            "<< /Title (Under one) /Parent 6 0 R /Dest [3 0 R /Fit] >>",
        ]
        return try raw(in: dir, name: name, objects: objects(catalog: "/Outlines 5 0 R", extra: extra))
    }

    /// One Letter page with a red square at its bottom left and a blue one from its middle up and to the right.
    public static func marked(in dir: URL, name: String = "marked.pdf", page: String = "") throws -> URL {
        let content = "1 0 0 rg 0 0 120 120 re f 0 0 1 rg 306 396 120 120 re f"
        var bodies = objects(page: page)
        bodies[3] = stream("", content)
        if page.contains("/MediaBox") {
            bodies[2] = bodies[2].replacingOccurrences(of: "/MediaBox [0 0 612 792]", with: "")
        }
        return try raw(in: dir, name: name, objects: bodies)
    }

    /// One Letter page per text, which its text layer holds; an empty one makes a page that shows a grey square only.
    public static func lines(in dir: URL, name: String = "lines.pdf", _ texts: [String]) throws -> URL {
        let kids = texts.indices.map { "\(4 + 2 * $0) 0 R" }.joined(separator: " ")
        let pages = texts.indices.flatMap { index -> [String] in
            let text = texts[index]
            let content =
                text.isEmpty ? "0.5 g 100 100 200 200 re f" : "BT /F1 18 Tf 72 700 Td (\(text)) Tj ET"
            let page =
                "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] "
                + "/Resources << /Font << /F1 3 0 R >> >> /Contents \(5 + 2 * index) 0 R >>"
            return [page, stream("", content)]
        }
        return try raw(
            in: dir, name: name,
            objects: [
                "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [\(kids)] /Count \(texts.count) >>",
                "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            ] + pages)
    }

    /// One page whose uncompressed content is `lines` different lines of text.
    @discardableResult
    public static func longText(in dir: URL, name: String = "text.pdf", lines: Int = 4_000) throws -> URL {
        let text = (0..<lines).map { "BT 72 \($0 % 700) Td (Line \($0 &* 7_919) of \(lines)) Tj ET" }
            .joined(separator: "\n")
        let content = "<< /Length \(text.utf8.count) >>\nstream\n\(text)\nendstream"
        return try raw(in: dir, name: name, objects: Array(onePageObjects.dropLast()) + [content])
    }

    /// One page covered by a noisy picture, which no lossless step makes much smaller.
    @discardableResult
    public static func photo(in dir: URL, name: String = "photo.pdf", side: Int = 256) throws -> URL {
        let url = dir.appending(path: name, directoryHint: .notDirectory)
        var box = CGRect(origin: .zero, size: pageSize)
        let image = try noise(width: side, height: side, seed: 7)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { throw FixtureError.noContext }
        context.beginPDFPage(nil)
        context.draw(image, in: box)
        context.endPDFPage()
        context.closePDF()
        return url
    }

    /// Two pages, each a line of text over a noisy picture of 1500×1125 pixels placed at 540×405 points (200 DPI), with
    /// passwords when they are given.
    @discardableResult
    public static func photos(
        in dir: URL, name: String = "photos.pdf", user: String? = nil, owner: String? = nil, keyLength: Int = 128
    ) throws -> URL {
        let url = dir.appending(path: name, directoryHint: .notDirectory)
        var info: [CFString: Any] = [:]
        if let user, let owner {
            info = [
                kCGPDFContextUserPassword: user, kCGPDFContextOwnerPassword: owner,
                kCGPDFContextEncryptionKeyLength: keyLength,
            ]
        }
        var box = CGRect(origin: .zero, size: pageSize)
        guard let context = CGContext(url as CFURL, mediaBox: &box, info as CFDictionary) else {
            throw FixtureError.noContext
        }
        for page in 1...2 {
            context.beginPDFPage(nil)
            let image = try noise(width: 1_500, height: 1_125, seed: UInt32(page))
            context.draw(image, in: CGRect(x: 36, y: 72, width: 540, height: 405))
            draw("Zivlet test page \(page) of 2", in: context)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    private static func noise(width: Int, height: Int, seed first: UInt32) throws -> CGImage {
        var seed = first
        let bytes = (0..<width * height * 4).map { _ -> UInt8 in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return UInt8(truncatingIfNeeded: seed >> 24)
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw FixtureError.noContext }
        return image
    }
}
