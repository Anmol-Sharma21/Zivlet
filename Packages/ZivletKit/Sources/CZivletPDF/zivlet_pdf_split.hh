// What zv_pdf_split uses to give a part its own pages and nothing of the others.
#ifndef ZIVLET_PDF_SPLIT_HH
#define ZIVLET_PDF_SPLIT_HH

#include "zivlet_pdf_names.hh"

#include <qpdf/QPDF.hh>
#include <qpdf/QPDFObjGen.hh>
#include <qpdf/QPDFObjectHandle.hh>

#include <deque>
#include <map>
#include <set>
#include <string>
#include <vector>

namespace zivlet_pdf {

/// Pages often name one /Resources dictionary with every page's pictures and fonts in it, so a page copied as it is
/// takes them all along. This gives a page, and every form, pattern, mask, glyph and appearance it draws, a dictionary
/// of its own with the entries its content names.
///
/// A name is looked up as the kind of resource its operator uses. A name that nobody can place is looked up as every
/// kind, so whatever a viewer can find in the content is found here too, also in content that is damaged. Each piece
/// of content is read once, however often and however deep it is drawn, also by itself. Content that cannot be decoded
/// keeps its resources as they are, and so does everything that draws it, and a page that takes too long to follow, so
/// a page always shows what it showed; qpdf's own removeUnreferencedResources knows fonts and
/// XObjects only, and gives up on a page with one bad token or one name it cannot find.
class OwnResources {
  public:
    /// Changes the page in its document, which is only read from afterwards. False when the page, or something it
    /// draws, had to keep resources that nothing readable names as what they are: they may be another page's.
    bool keep_for(QPDFObjectHandle page);

  private:
    using Names = std::set<std::string>;
    using NamesByKind = std::map<std::string, Names>;
    using Index = size_t;

    class ContentReader;

    /// The names a piece of content needs, by kind of resource, and those it may need; `unknown` when it could not be
    /// read.
    struct Needs {
        bool unknown = false;
        NamesByKind names;
        NamesByKind doubtful;
        void add(Needs const &other);
        void add(ContentReader const &reader);
        size_t size() const;
        static void add(Names &to, NamesByKind const &from, char const *kind);
        bool operator==(Needs const &) const = default;
    };

    /// A page, a stream or a Type 3 font, which is the `owner`: `streams` is its content, and `dictionary` has its
    /// /Resources.
    struct Content {
        QPDFObjectHandle owner;
        std::vector<QPDFObjectHandle> streams;
        QPDFObjectHandle dictionary;
        /// Whether each stream is content by itself.
        bool is_glyphs = false;
    };

    /// A piece of content and what is known of it so far.
    struct Node {
        Content content;
        QPDFObjectHandle resources;
        /// What it names, and what the content it draws does not find in its own resources.
        Needs needs;
        /// The part of `needs` that `resources` has, and the part it does not have.
        NamesByKind found;
        Needs missing;
        std::set<Index> draws;
        std::set<Index> drawn_by;
        /// Following it would have taken too long, so it keeps its resources.
        bool is_given_up;
    };

    Index node_for(Content const &content, QPDFObjectHandle resources);
    Index node_for(Content const &content);
    void draws(Index user, Index drawn);
    void settle(Index index);
    void give_up(Index first);
    void cut(Node &node, QPDF &document);
    bool keeps_more(Index page) const;
    static bool keeps_more(Node const &node);
    static Needs named_in(Content const &content);
    static std::vector<Content> drawn_with(std::string const &kind, QPDFObjectHandle resource);
    static std::vector<Content> appearances_on(QPDFObjectHandle page);

    std::deque<Node> nodes_;
    std::map<QPDFObjGen, Index> known_;
    /// The nodes whose owner is not an indirect object, and so has no number to find it by.
    std::vector<Index> nameless_;
    std::set<Index> unsettled_;
    /// What was looked up and passed on for the page so far.
    size_t work_ = 0;
};

/// Cuts every way from a part's pages to what belongs to the pages it was not given: their annotations and fields, an
/// article's beads, the document's structure, outline and catalog, and what applications keep for themselves. qpdf
/// stops at a page when it copies one, and at nothing else.
class OwnObjects {
  public:
    explicit OwnObjects(QPDF &part) : part_(part) {}

    /// An annotation that was copied a second time: what still points at the first copy is pointed at the second.
    void replaced(QPDFObjectHandle first, QPDFObjectHandle second);

    /// `source` is where the layers' settings are, without which a hidden layer would show.
    void keep_only(QPDF &source);

  private:
    void mark_annotations(QPDFObjectHandle page);
    void keep_fonts_in_use();
    void note_text(QPDFObjectHandle field);
    void copy_layers(QPDF &source);
    void walk();
    void visit(QPDFObjectHandle container);
    void visit_dictionary(QPDFObjectHandle dictionary);
    /// The object to hold in place of `child`: itself, its second copy, or null for one the part must not have.
    QPDFObjectHandle kept(QPDFObjectHandle child);
    bool belongs_elsewhere(QPDFObjectHandle object) const;

    QPDF &part_;
    std::set<QPDFObjGen> own_;
    /// What the fields' default appearances name.
    std::set<std::string> text_names_;
    std::set<QPDFObjGen> seen_;
    std::set<QPDFObjGen> layers_;
    std::map<QPDFObjGen, QPDFObjectHandle> second_;
    std::vector<QPDFObjectHandle> waiting_;
    bool pages_walked_ = false;
};

} // namespace zivlet_pdf

#endif
