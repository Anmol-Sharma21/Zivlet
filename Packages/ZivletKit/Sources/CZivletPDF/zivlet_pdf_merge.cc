// Merge: the later files' pages are added to the first file, so its bookmarks and details stay.
#include "zivlet_pdf_forms.hh"
#include "zivlet_pdf_links.hh"
#include "zivlet_pdf_private.hh"

#include <qpdf/ClosedFileInputSource.hh>
#include <qpdf/QPDFPageDocumentHelper.hh>
#include <qpdf/QPDFPageLabelDocumentHelper.hh>
#include <qpdf/QPDFWriter.hh>

#include <map>
#include <memory>
#include <vector>

using zivlet_pdf::guarded;
using zivlet_pdf::LimitExceeded;
using zivlet_pdf::Secret;

namespace {

/// The lowest version a merge is written as: its inputs may be newer than the first, whose version qpdf would write.
constexpr char const *merged_version = "1.7";

/// More inputs than this are opened anew for every read; a process may hold only so many files open.
constexpr size_t most_open_files = 200;

/// The inputs, all open until the merge is written: it reads the later ones' streams as it writes them.
using Documents = std::vector<std::unique_ptr<QPDF>>;

std::unique_ptr<QPDF> opened(zv_pdf_input const &input, zv_pdf_limits const *limits, bool stays_open) {
    Secret const secret(input.password, input.password_length);
    auto pdf = std::make_unique<QPDF>();
    if (stays_open) {
        zivlet_pdf::open_to_write(*pdf, input.path, secret, limits);
        return pdf;
    }
    zivlet_pdf::quiet(*pdf);
    if (limits != nullptr) {
        pdf->setMaxWarnings(limits->max_warnings);
    }
    pdf->processInputSource(std::make_shared<ClosedFileInputSource>(input.path), secret.c_str());
    zivlet_pdf::throw_if_limits_hit();
    return pdf;
}

/// Opens the inputs and refuses more pages than the limit, all together, before anything is copied.
Documents opened(zv_pdf_input const *inputs, size_t count, zv_pdf_limits const *limits) {
    Documents documents;
    size_t pages = 0;
    for (size_t i = 0; i < count; ++i) {
        documents.push_back(opened(inputs[i], limits, count <= most_open_files));
        pages += documents.back()->getAllPages().size();
        if (limits != nullptr && limits->max_pages != 0 && pages > limits->max_pages) {
            throw LimitExceeded{};
        }
    }
    return documents;
}

/// The page's label as the merge holds it: none of its parts may be an object of the document it comes from. A page
/// without one shows its number.
QPDFObjectHandle label_of(QPDFPageLabelDocumentHelper &labels, long long page, long long merged_page) {
    QPDFObjectHandle own = QPDFObjectHandle::newDictionary();
    QPDFObjectHandle label = labels.getLabelForPage(page);
    if (!label.isDictionary()) {
        own.replaceKey("/S", QPDFObjectHandle::newName("/D"));
        own.replaceKey("/St", QPDFObjectHandle::newInteger(merged_page + 1));
        return own;
    }
    if (label.getKey("/S").isName()) {
        own.replaceKey("/S", QPDFObjectHandle::newName(label.getKey("/S").getName()));
    }
    if (label.getKey("/P").isString()) {
        own.replaceKey("/P", QPDFObjectHandle::newString(label.getKey("/P").getStringValue()));
    }
    own.replaceKey("/St", QPDFObjectHandle::newInteger(label.getKey("/St").getIntValue()));
    return own;
}

/// Whether a page labelled `next` shows what it would show without a label, after a page labelled `last`.
bool goes_on(QPDFObjectHandle last, QPDFObjectHandle next) {
    // Unsigned, as a file may start its numbers anywhere.
    auto const number = [](QPDFObjectHandle label) {
        return static_cast<unsigned long long>(label.getKey("/St").getIntValue());
    };
    return last.isDictionary() && last.getKey("/S").unparse() == next.getKey("/S").unparse() &&
           last.getKey("/P").unparse() == next.getKey("/P").unparse() &&
           number(next) - number(last) == 1;
}

/// The page labels of all files one after the other; a file without any goes on counting. Without labels in any file
/// the merge has none.
void join_labels(Documents const &documents) {
    std::vector<QPDFObjectHandle> labels;
    QPDFObjectHandle last = QPDFObjectHandle::newNull();
    bool any = false;
    long long merged_page = 0;
    for (auto const &document : documents) {
        QPDFPageLabelDocumentHelper helper(*document);
        any = any || helper.hasPageLabels();
        long long const count = static_cast<long long>(document->getAllPages().size());
        for (long long page = 0; page < count; ++page, ++merged_page) {
            QPDFObjectHandle const label = label_of(helper, page, merged_page);
            if (!goes_on(last, label)) {
                labels.push_back(QPDFObjectHandle::newInteger(merged_page));
                labels.push_back(label);
            }
            last = label;
        }
    }
    if (any) {
        QPDFObjectHandle tree = QPDFObjectHandle::newDictionary();
        tree.replaceKey("/Nums", QPDFObjectHandle::newArray(labels));
        documents[0]->getRoot().replaceKey("/PageLabels", tree);
    }
}

void add_pages(QPDF &merge, QPDF &source) {
    zivlet_pdf::name_no_destinations(source);
    QPDFPageDocumentHelper document(merge);
    std::vector<zivlet_pdf::CopiedPage> copies;
    std::vector<QPDFObjectHandle> pages;
    for (QPDFObjectHandle const &page : source.getAllPages()) {
        document.addPage(QPDFPageObjectHelper(page), false);
        pages.push_back(merge.getAllPages().back());
        copies.push_back({pages.back(), page});
    }
    QPDFAcroFormDocumentHelper forms(source);
    if (!forms.hasAcroForm()) {
        return;
    }
    // The form's annotations are copied a second time, and a comment and its popup name each other.
    std::map<QPDFObjGen, QPDFObjectHandle> second;
    zivlet_pdf::copy_forms(merge, source, forms, copies, [&second](QPDFObjectHandle first, QPDFObjectHandle own) {
        if (first.isIndirect() && !first.isSameObjectAs(own)) {
            second.try_emplace(first.getObjGen(), own);
        }
    });
    zivlet_pdf::point_at(second, pages);
}

bool complete(zv_pdf_input const *inputs, size_t count, char const *out_path) {
    bool usable = inputs != nullptr && count != 0 && zivlet_pdf::is_absolute(out_path);
    for (size_t i = 0; usable && i < count; ++i) {
        usable = zivlet_pdf::complete(&inputs[i]);
    }
    return usable;
}

} // namespace

extern "C" zv_pdf_status zv_pdf_merge(const zv_pdf_input *inputs, size_t count, const zv_pdf_limits *limits,
                                      const char *out_path) {
    if (!complete(inputs, count, out_path)) {
        return ZV_PDF_INTERNAL;
    }
    return guarded(limits, [&]() -> zv_pdf_status {
        for (size_t i = 0; i < count; ++i) {
            if (!Secret(inputs[i].password, inputs[i].password_length).usable()) {
                return ZV_PDF_UNUSABLE_PASSWORD;
            }
        }
        Documents const documents = opened(inputs, count, limits);
        QPDF &merge = *documents[0];
        join_labels(documents);
        for (size_t i = 1; i < count; ++i) {
            add_pages(merge, *documents[i]);
        }
        // A merge is never encrypted, whichever of its inputs are.
        return zivlet_pdf::write_new(merge, out_path, [](QPDFWriter &writer) {
            writer.setPreserveEncryption(false);
            writer.setMinimumPDFVersion(merged_version);
        });
    });
}
