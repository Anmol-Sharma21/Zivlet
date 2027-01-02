// How a merge and a split take over the annotations and form fields of the pages they copy.
#ifndef ZIVLET_PDF_FORMS_HH
#define ZIVLET_PDF_FORMS_HH

#include <qpdf/QPDF.hh>
#include <qpdf/QPDFAcroFormDocumentHelper.hh>
#include <qpdf/QPDFObjectHandle.hh>

#include <functional>
#include <vector>

namespace zivlet_pdf {

/// A page in the output and the page of another document it is a copy of.
struct CopiedPage {
    QPDFObjectHandle copy;
    QPDFObjectHandle original;
};

/// Told which annotation took the place of which.
using Replaced = std::function<void(QPDFObjectHandle first, QPDFObjectHandle second)>;

/// The page's annotations; what is not a dictionary is left out, as qpdf leaves it out.
std::vector<QPDFObjectHandle> annotations_of(QPDFObjectHandle page);

/// Gives the copied pages annotations and fields of their own; a plain copy shares the annotations and loses the
/// fields. qpdf's fixCopiedAnnotations does this page by page, and each time copies and renames the whole tree that
/// the page's fields hang from: the output grows with pages times fields, and one field on two pages becomes two.
/// Here all pages go together, so the form is copied once. Only a page that is there twice has its fields twice.
void copy_forms(QPDF &out, QPDF &source, QPDFAcroFormDocumentHelper &source_forms, std::vector<CopiedPage> const &pages,
                Replaced const &replaced);

} // namespace zivlet_pdf

#endif
