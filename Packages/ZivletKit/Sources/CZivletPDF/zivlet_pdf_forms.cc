#include "zivlet_pdf_forms.hh"

#include <qpdf/QPDFMatrix.hh>

#include <map>
#include <set>

namespace zivlet_pdf {

namespace {

using Annotations = std::vector<QPDFObjectHandle>;

/// Pages of one document, none of them twice.
using Round = std::vector<CopiedPage>;

/// The first copies of every page, then the second ones, and so on.
std::vector<Round> rounds_of(std::vector<CopiedPage> const &pages) {
    std::vector<Round> rounds;
    std::map<QPDFObjGen, size_t> copies;
    for (CopiedPage const &page : pages) {
        size_t const round = copies[page.original.getObjGen()]++;
        if (round == rounds.size()) {
            rounds.emplace_back();
        }
        rounds[round].push_back(page);
    }
    return rounds;
}

void give(CopiedPage const &page, Annotations const &own, Replaced const &replaced) {
    QPDFObjectHandle copy = page.copy;
    Annotations const shared = annotations_of(copy);
    for (size_t at = 0; at < own.size() && shared.size() == own.size(); ++at) {
        replaced(shared[at], own[at]);
    }
    for (QPDFObjectHandle annotation : own) {
        if (annotation.hasKey("/P")) {
            annotation.replaceKey("/P", copy);
        }
    }
    copy.replaceKey("/Annots", QPDFObjectHandle::newArray(own));
}

} // namespace

Annotations annotations_of(QPDFObjectHandle page) {
    Annotations result;
    if (page.getKey("/Annots").isArray()) {
        for (QPDFObjectHandle const &annotation : page.getKey("/Annots").getArrayAsVector()) {
            if (annotation.isDictionary()) {
                result.push_back(annotation);
            }
        }
    }
    return result;
}

void copy_forms(QPDF &out, QPDF &source, QPDFAcroFormDocumentHelper &source_forms, std::vector<CopiedPage> const &pages,
                Replaced const &replaced) {
    QPDFAcroFormDocumentHelper forms(out);
    for (Round const &round : rounds_of(pages)) {
        Annotations originals;
        for (CopiedPage const &page : round) {
            Annotations const more = annotations_of(page.original);
            originals.insert(originals.end(), more.begin(), more.end());
        }
        if (originals.empty()) {
            continue;
        }
        Annotations copies;
        std::vector<QPDFObjectHandle> fields;
        std::set<QPDFObjGen> unused;
        forms.transformAnnotations(QPDFObjectHandle::newArray(originals), copies, fields, unused, QPDFMatrix(), &source,
                                   &source_forms);
        if (copies.size() != originals.size()) {
            throw std::runtime_error("an annotation was not copied");
        }
        auto next = copies.cbegin();
        for (CopiedPage const &page : round) {
            auto const end = next + static_cast<std::ptrdiff_t>(annotations_of(page.original).size());
            if (next != end) {
                give(page, Annotations(next, end), replaced);
            }
            next = end;
        }
        forms.addAndRenameFormFields(fields);
    }
}

} // namespace zivlet_pdf
