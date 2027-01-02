// Split, optimise and write-like. Every output is created exclusively (never over an existing
// file), and a call that fails leaves none of the files it wrote.
#include "zivlet_pdf_forms.hh"
#include "zivlet_pdf_private.hh"
#include "zivlet_pdf_split.hh"

#include <qpdf/Pl_Flate.hh>
#include <qpdf/QPDFAcroFormDocumentHelper.hh>
#include <qpdf/QPDFPageDocumentHelper.hh>
#include <qpdf/QPDFWriter.hh>

#include <algorithm>
#include <unistd.h>
#include <vector>

using zivlet_pdf::complete;
using zivlet_pdf::guarded;
using zivlet_pdf::open_to_write;
using zivlet_pdf::Secret;
using zivlet_pdf::write_new;

namespace {

/// zlib's own default and its strongest level.
constexpr int default_flate_level = -1;
constexpr int best_flate_level = 9;

Secret secret_of(zv_pdf_input const &input) { return Secret(input.password, input.password_length); }

/// Deflate's level is process-wide in qpdf: it is set for one call, under its lock, and put back however it ends.
struct BestCompression {
    BestCompression() { Pl_Flate::setCompressionLevel(best_flate_level); }
    ~BestCompression() { Pl_Flate::setCompressionLevel(default_flate_level); }
    BestCompression(BestCompression const &) = delete;
    BestCompression &operator=(BestCompression const &) = delete;
};

// MARK: split

/// What zv_pdf_split was asked for.
struct Parts {
    uint32_t const *pages;
    size_t const *ends;
    size_t count;
    char const *const *paths;
    /// May be null, as for zv_pdf_split.
    uint8_t *holds_more;

    size_t start(size_t part) const { return part == 0 ? 0 : ends[part - 1]; }

    /// Every part has a path and at least one page, and every page is one of the document's `page_count`.
    bool fit(size_t page_count) const {
        for (size_t part = 0; part < count; ++part) {
            if (paths[part] == nullptr || ends[part] <= start(part)) {
                return false;
            }
            for (size_t i = start(part); i < ends[part]; ++i) {
                if (pages[i] == 0 || pages[i] > page_count) {
                    return false;
                }
            }
        }
        return true;
    }
};

/// Removes the parts written so far unless the split gets to its end. It never touches a file the split did not make.
class WrittenParts {
  public:
    explicit WrittenParts(Parts const &parts) : parts_(parts) {}
    ~WrittenParts() {
        for (size_t part = 0; part < written_; ++part) {
            unlink(parts_.paths[part]);
        }
    }
    WrittenParts(WrittenParts const &) = delete;
    WrittenParts &operator=(WrittenParts const &) = delete;
    void add_next() { ++written_; }
    void keep_all() { written_ = 0; }

  private:
    Parts const &parts_;
    size_t written_ = 0;
};

/// The open document a split takes its pages from.
struct Source {
    QPDF &pdf;
    std::vector<QPDFObjectHandle> pages;
    QPDFAcroFormDocumentHelper forms;
    zivlet_pdf::OwnResources resources;

    explicit Source(QPDF &document) : pdf(document), pages(document.getAllPages()), forms(document) {}
};

/// A comment and its popup name each other, so `own` is told which annotation took the place of which.
void copy_fields(QPDF &out, Source &source, Parts const &parts, size_t part, zivlet_pdf::OwnObjects &own) {
    if (!source.forms.hasAcroForm()) {
        return;
    }
    std::vector<zivlet_pdf::CopiedPage> pages;
    for (QPDFObjectHandle const &copy : out.getAllPages()) {
        pages.push_back({copy, source.pages[parts.pages[parts.start(part) + pages.size()] - 1]});
    }
    zivlet_pdf::copy_forms(out, source.pdf, source.forms, pages,
                           [&own](QPDFObjectHandle first, QPDFObjectHandle second) { own.replaced(first, second); });
}

/// The title and the author, which a part needs as much as the whole; the rest of the details stays behind.
void copy_details(QPDF &out, QPDF &source) {
    QPDFObjectHandle const from = source.getTrailer().getKey("/Info");
    if (!from.isDictionary()) {
        return;
    }
    QPDFObjectHandle details = QPDFObjectHandle::newDictionary();
    for (char const *key : {"/Title", "/Author"}) {
        QPDFObjectHandle const text = from.getKey(key);
        if (text.isString()) {
            details.replaceKey(key, QPDFObjectHandle::newString(text.getStringValue()));
        }
    }
    if (!details.getKeys().empty()) {
        out.getTrailer().replaceKey("/Info", out.makeIndirectObject(details));
    }
}

zv_pdf_status write_part(Source &source, Parts const &parts, size_t part) {
    QPDF out;
    zivlet_pdf::quiet(out);
    out.emptyPDF();
    QPDFPageDocumentHelper document(out);
    for (size_t i = parts.start(part); i < parts.ends[part]; ++i) {
        QPDFObjectHandle const page = source.pages[parts.pages[i] - 1];
        if (!source.resources.keep_for(page) && parts.holds_more != nullptr) {
            parts.holds_more[part] = 1;
        }
        document.addPage(QPDFPageObjectHelper(page), false);
    }
    zivlet_pdf::OwnObjects own(out);
    copy_fields(out, source, parts, part, own);
    own.keep_only(source.pdf);
    copy_details(out, source.pdf);
    return write_new(out, parts.paths[part], [&](QPDFWriter &writer) {
        writer.setMinimumPDFVersion(source.pdf.getVersionAsPDFVersion());
        if (source.pdf.isEncrypted()) {
            writer.copyEncryptionParameters(source.pdf);
        }
    });
}

// MARK: optimise

void configure_streams(QPDFWriter &writer, zv_pdf_optimise_mode mode) {
    bool const recompress = mode == ZV_PDF_OPTIMISE_RECOMPRESS;
    writer.setObjectStreamMode(qpdf_o_generate);
    writer.setDecodeLevel(recompress ? qpdf_dl_generalized : qpdf_dl_none);
    writer.setRecompressFlate(recompress);
}

} // namespace

extern "C" zv_pdf_status zv_pdf_split(const zv_pdf_input *input, const zv_pdf_limits *limits, const uint32_t *pages,
                                      const size_t *part_ends, size_t part_count, const char *const *out_paths,
                                      uint8_t *holds_more, zv_pdf_continue go_on, void *context) {
    if (!complete(input) || pages == nullptr || part_ends == nullptr || part_count == 0 || out_paths == nullptr) {
        return ZV_PDF_INTERNAL;
    }
    return guarded(limits, [&]() -> zv_pdf_status {
        Secret const secret = secret_of(*input);
        if (!secret.usable()) {
            return ZV_PDF_UNUSABLE_PASSWORD;
        }
        QPDF pdf;
        open_to_write(pdf, input->path, secret, limits);
        Source source(pdf);
        Parts const parts{pages, part_ends, part_count, out_paths, holds_more};
        if (holds_more != nullptr) {
            std::fill_n(holds_more, part_count, uint8_t{0});
        }
        if (!parts.fit(source.pages.size())) {
            return ZV_PDF_INTERNAL;
        }
        WrittenParts written(parts);
        for (size_t part = 0; part < part_count; ++part) {
            if (zv_pdf_status const status = write_part(source, parts, part); status != ZV_PDF_OK) {
                return status;
            }
            written.add_next();
            if (go_on != nullptr && go_on(context, part + 1) == 0) {
                return ZV_PDF_STOPPED;
            }
        }
        written.keep_all();
        return ZV_PDF_OK;
    });
}

extern "C" zv_pdf_status zv_pdf_optimise(const zv_pdf_input *input, const zv_pdf_limits *limits,
                                         zv_pdf_optimise_mode mode, const char *out_path) {
    if (!complete(input) || out_path == nullptr ||
        (mode != ZV_PDF_OPTIMISE_KEEP_STREAMS && mode != ZV_PDF_OPTIMISE_RECOMPRESS)) {
        return ZV_PDF_INTERNAL;
    }
    return guarded(limits, [&]() -> zv_pdf_status {
        Secret const secret = secret_of(*input);
        if (!secret.usable()) {
            return ZV_PDF_UNUSABLE_PASSWORD;
        }
        BestCompression const level;
        QPDF pdf;
        open_to_write(pdf, input->path, secret, limits);
        QPDFPageDocumentHelper(pdf).removeUnreferencedResources();
        return write_new(pdf, out_path, [&](QPDFWriter &writer) { configure_streams(writer, mode); });
    });
}

extern "C" zv_pdf_status zv_pdf_write_like(const zv_pdf_input *content, const zv_pdf_input *original,
                                           const zv_pdf_limits *limits, const char *out_path) {
    if (!complete(content) || !complete(original) || out_path == nullptr) {
        return ZV_PDF_INTERNAL;
    }
    return guarded(limits, [&]() -> zv_pdf_status {
        Secret const secret = secret_of(*original);
        Secret const content_secret = secret_of(*content);
        if (!secret.usable() || !content_secret.usable()) {
            return ZV_PDF_UNUSABLE_PASSWORD;
        }
        QPDF like;
        open_to_write(like, original->path, secret, limits);
        QPDF pdf;
        open_to_write(pdf, content->path, content_secret, limits);
        return write_new(pdf, out_path, [&](QPDFWriter &writer) {
            writer.setPreserveEncryption(false);
            if (like.isEncrypted()) {
                writer.copyEncryptionParameters(like);
            }
        });
    });
}
