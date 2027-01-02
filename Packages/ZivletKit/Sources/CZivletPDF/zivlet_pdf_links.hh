// What a merge does to the links of a file whose pages it takes over.
#ifndef ZIVLET_PDF_LINKS_HH
#define ZIVLET_PDF_LINKS_HH

#include <qpdf/QPDF.hh>
#include <qpdf/QPDFObjGen.hh>
#include <qpdf/QPDFObjectHandle.hh>

#include <map>
#include <vector>

namespace zivlet_pdf {

/// Gives every link and action on the document's pages the place its destination's name stands for. The names stay
/// behind when the pages are copied, and the file they are copied to may have the same ones for its own places. A name
/// that stands for nothing is taken out, so it goes on leading nowhere. Changes the document in memory only.
void name_no_destinations(QPDF &document);

/// Points whatever the pages lead to at the object that took the place of another.
void point_at(std::map<QPDFObjGen, QPDFObjectHandle> const &second, std::vector<QPDFObjectHandle> const &pages);

} // namespace zivlet_pdf

#endif
