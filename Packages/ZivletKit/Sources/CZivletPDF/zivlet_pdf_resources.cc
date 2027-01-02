// The resources a page's own content names (see OwnResources).
#include "zivlet_pdf_split.hh"

#include <qpdf/Pipeline.hh>
#include <qpdf/QPDFPageObjectHelper.hh>

#include <array>
#include <exception>
#include <utility>

namespace zivlet_pdf {

namespace {

/// The kinds of resource content refers to by name. /ProcSet, the last one, is a list and stays as it is.
constexpr std::array<char const *, 7> kinds = {"/XObject", "/Font",       "/Pattern",   "/ExtGState",
                                               "/Shading", "/ColorSpace", "/Properties"};

/// Colour spaces that apply without being named.
bool applies_unnamed(std::string const &kind, std::string const &name) {
    return kind == "/ColorSpace" &&
           (name == "/DefaultGray" || name == "/DefaultRGB" || name == "/DefaultCMYK");
}

/// Content larger than this is not held in memory to be read: what its names are the names of is left open.
constexpr size_t most_content = size_t{64} << 20;

/// Content with more names than this, or longer ones, is not followed at all: no page has as many resources.
constexpr size_t most_names = 50'000;
constexpr size_t most_name_bytes = size_t{8} << 20;

/// Names looked up and passed on for one page, and the contents they are in. Names add up with the depth of forms in
/// forms, each of which needs what the ones in it do not find.
constexpr size_t most_work = 1'000'000;

bool is_form(QPDFObjectHandle object) {
    return object.isStream() && object.getDict().getKey("/Subtype").isNameAndEquals("/Form");
}

} // namespace

/// Finds the names in what it is given and keeps the bytes, while there are not too many.
class OwnResources::ContentReader : public Pipeline {
  public:
    ContentReader() : Pipeline("content", nullptr) {}
    void write(unsigned char const *data, size_t length) override {
        if (has_too_many_names_) {
            return;
        }
        names_.write(data, length);
        has_too_many_names_ = names_.names.size() > most_names || names_.length() > most_name_bytes;
        is_large_ = is_large_ || length > most_content - bytes_.size();
        if (is_large_ || has_too_many_names_) {
            bytes_ = {};
        } else {
            bytes_.append(reinterpret_cast<char const *>(data), length);
        }
    }
    /// A stream ends, and with it whatever it was in the middle of reading.
    void finish() override {
        if (!has_too_many_names_) {
            names_.finish();
        }
        unsigned char const end = '\n';
        write(&end, 1);
    }
    bool has_too_many_names() const { return has_too_many_names_; }
    ContentNames names() const { return is_large_ ? ContentNames{{}, names_.names} : names_used_in(bytes_); }

  private:
    NameFinder names_;
    std::string bytes_;
    bool is_large_ = false;
    bool has_too_many_names_ = false;
};

void OwnResources::Needs::add(Needs const &other) {
    unknown = unknown || other.unknown;
    for (char const *kind : kinds) {
        add(names[kind], other.names, kind);
        add(doubtful[kind], other.doubtful, kind);
    }
}

size_t OwnResources::Needs::size() const {
    size_t total = 0;
    for (NamesByKind const *held : {&names, &doubtful}) {
        for (auto const &[kind, some] : *held) {
            total += some.size();
        }
    }
    return total;
}

void OwnResources::Needs::add(Names &to, NamesByKind const &from, char const *kind) {
    if (auto const more = from.find(kind); more != from.end()) {
        to.insert(more->second.begin(), more->second.end());
    }
}

/// A page's streams are one content, which may be cut anywhere between two tokens; a font's glyphs are one each.
OwnResources::Needs OwnResources::named_in(Content const &content) {
    Needs needs;
    ContentReader whole;
    for (QPDFObjectHandle stream : content.streams) {
        ContentReader glyph;
        bool decoded = false;
        try {
            Pipeline *const reader = content.is_glyphs ? &glyph : &whole;
            bool const complete = stream.pipeStreamData(reader, &decoded, 0, qpdf_dl_specialized, true);
            needs.unknown = needs.unknown || !complete || !decoded;
        } catch (std::exception const &) {
            needs.unknown = true;
        }
        if (content.is_glyphs) {
            needs.add(glyph);
        }
    }
    needs.add(whole);
    return needs;
}

void OwnResources::Needs::add(ContentReader const &reader) {
    if (reader.has_too_many_names()) {
        unknown = true;
        return;
    }
    ContentNames const content = reader.names();
    for (char const *kind : kinds) {
        add(names[kind], content.used, kind);
        doubtful[kind].insert(content.doubtful.begin(), content.doubtful.end());
    }
}

/// The content that drawing with `resource` runs.
std::vector<OwnResources::Content> OwnResources::drawn_with(std::string const &kind, QPDFObjectHandle resource) {
    if (kind == "/XObject") {
        return is_form(resource) ? std::vector<Content>{{resource, {resource}, resource.getDict()}} : std::vector<Content>{};
    }
    if (kind == "/Pattern" && resource.isStream()) {
        return {{resource, {resource}, resource.getDict()}};
    }
    if (!resource.isDictionary()) {
        return {};
    }
    if (kind == "/Pattern") {
        return drawn_with("/ExtGState", resource.getKey("/ExtGState"));
    }
    std::vector<Content> result;
    if (kind == "/Font" && resource.getKey("/CharProcs").isDictionary()) {
        Content glyphs{resource, {}, resource, true};
        for (auto const &[name, glyph] : resource.getKey("/CharProcs").getDictAsMap()) {
            if (glyph.isStream()) {
                glyphs.streams.push_back(glyph);
            }
        }
        result.push_back(glyphs);
    }
    if (kind == "/ExtGState") {
        QPDFObjectHandle const mask = resource.getKey("/SMask");
        if (mask.isDictionary() && mask.getKey("/G").isStream()) {
            QPDFObjectHandle const form = mask.getKey("/G");
            result.push_back({form, {form}, form.getDict()});
        }
        QPDFObjectHandle const font = resource.getKey("/Font");
        if (font.isArray() && font.getArrayNItems() > 0) {
            auto const glyphs = drawn_with("/Font", font.getArrayItem(0));
            result.insert(result.end(), glyphs.begin(), glyphs.end());
        }
    }
    return result;
}

/// The appearances and icons of the page's annotations, each of them a form of its own.
std::vector<OwnResources::Content> OwnResources::appearances_on(QPDFObjectHandle page) {
    std::vector<Content> result;
    auto const add = [&result](QPDFObjectHandle object) {
        if (object.isStream()) {
            result.push_back({object, {object}, object.getDict()});
        }
    };
    if (!page.getKey("/Annots").isArray()) {
        return result;
    }
    for (auto const &annotation : page.getKey("/Annots").getArrayAsVector()) {
        for (char const *holder : {"/AP", "/MK"}) {
            if (!annotation.isDictionary() || !annotation.getKey(holder).isDictionary()) {
                continue;
            }
            for (auto const &[name, appearance] : annotation.getKey(holder).getDictAsMap()) {
                add(appearance);
                if (!appearance.isDictionary()) {
                    continue;
                }
                for (auto const &[state, drawn] : appearance.getDictAsMap()) {
                    add(drawn);
                }
            }
        }
    }
    return result;
}

OwnResources::Index OwnResources::node_for(Content const &content, QPDFObjectHandle resources) {
    QPDFObjGen const id = content.owner.getObjGen();
    if (auto const known = known_.find(id); id.isIndirect() && known != known_.end()) {
        return known->second;
    }
    if (!id.isIndirect()) {
        for (Index const index : nameless_) {
            if (nodes_[index].content.owner.isSameObjectAs(content.owner)) {
                return index;
            }
        }
    }
    Index const index = nodes_.size();
    nodes_.push_back({content, resources, named_in(content), {}, {}, {}, {}, false});
    work_ += nameless_.size();
    unsettled_.insert(index);
    if (id.isIndirect()) {
        known_[id] = index;
    } else {
        nameless_.push_back(index);
    }
    return index;
}

OwnResources::Index OwnResources::node_for(Content const &content) {
    QPDFObjectHandle dictionary = content.dictionary;
    return node_for(content, dictionary.getKey("/Resources"));
}

void OwnResources::draws(Index user, Index drawn) {
    nodes_[user].draws.insert(drawn);
    nodes_[drawn].drawn_by.insert(user);
    nodes_[user].needs.add(Needs(nodes_[drawn].missing));
}

/// Looks for what the node needs in its own resources, which may be content that needs more, and tells whatever draws
/// the node what is missing there.
void OwnResources::settle(Index index) {
    Node &node = nodes_[index];
    for (bool added = node.resources.isDictionary(); added && work_ <= most_work;) {
        added = false;
        work_ += node.needs.size() + 1;
        for (char const *kind : kinds) {
            QPDFObjectHandle from = node.resources.getKey(kind);
            if (!from.isDictionary()) {
                continue;
            }
            Names wanted = node.needs.names[kind];
            Needs::add(wanted, node.needs.doubtful, kind);
            for (std::string const &name : wanted) {
                if (!from.hasKey(name) || !node.found[kind].insert(name).second) {
                    continue;
                }
                added = true;
                for (Content const &drawn : drawn_with(kind, from.getKey(name))) {
                    draws(index, node_for(drawn));
                }
            }
        }
    }
    Needs missing = node.needs;
    for (auto const &[kind, names] : node.found) {
        for (std::string const &name : names) {
            missing.names[kind].erase(name);
            missing.doubtful[kind].erase(name);
        }
    }
    if (missing == node.missing) {
        return;
    }
    node.missing = missing;
    for (Index const user : node.drawn_by) {
        Needs &needs = nodes_[user].needs;
        auto const before = std::pair(needs.size(), needs.unknown);
        needs.add(missing);
        work_ += missing.size() + 1;
        if (before != std::pair(needs.size(), needs.unknown)) {
            unsettled_.insert(user);
        }
    }
}

/// Leaves everything found since `first` as it is in the document, for this page and for any other that draws it.
void OwnResources::give_up(Index first) {
    unsettled_.clear();
    for (Index made = first; made < nodes_.size(); ++made) {
        Node &node = nodes_[made];
        node.is_given_up = true;
        node.needs = Needs{true, {}, {}};
        node.missing = node.needs;
        node.found.clear();
    }
}

/// Gives the node a dictionary with what was found and nothing else.
void OwnResources::cut(Node &node, QPDF &document) {
    if (node.needs.unknown || !node.resources.isDictionary()) {
        return;
    }
    QPDFObjectHandle own = QPDFObjectHandle::newDictionary();
    if (node.resources.hasKey("/ProcSet")) {
        own.replaceKey("/ProcSet", node.resources.getKey("/ProcSet"));
    }
    for (char const *kind : kinds) {
        QPDFObjectHandle from = node.resources.getKey(kind);
        if (!from.isDictionary()) {
            continue;
        }
        QPDFObjectHandle entries = QPDFObjectHandle::newDictionary();
        for (auto const &[name, resource] : from.getDictAsMap()) {
            if (node.found[kind].contains(name) || applies_unnamed(kind, name)) {
                entries.replaceKey(name, resource);
            }
        }
        own.replaceKey(kind, entries);
    }
    // An owner that is no object of its own may be in its own resources, and direct objects cannot hold each other.
    bool const may_hold_itself = !node.content.owner.isIndirect();
    node.content.dictionary.replaceKey("/Resources", may_hold_itself ? document.makeIndirectObject(own) : own);
}

/// Whether the node has a resource that nothing readable names as what it is.
bool OwnResources::keeps_more(Node const &node) {
    if (node.is_given_up) {
        return true;
    }
    if (!node.resources.isDictionary()) {
        return false;
    }
    for (char const *kind : kinds) {
        QPDFObjectHandle kept = node.resources.getKey(kind);
        for (std::string const &name : kept.isDictionary() ? kept.getKeys() : Names()) {
            bool const is_kept = node.needs.unknown || node.needs.doubtful.at(kind).contains(name);
            if (is_kept && !applies_unnamed(kind, name) && !node.needs.names.at(kind).contains(name)) {
                return true;
            }
        }
    }
    return false;
}

/// Whether the page or anything it draws does.
bool OwnResources::keeps_more(Index page) const {
    std::set<Index> seen{page};
    std::vector<Index> waiting{page};
    while (!waiting.empty()) {
        Node const &node = nodes_[waiting.back()];
        waiting.pop_back();
        if (keeps_more(node)) {
            return true;
        }
        for (Index const drawn : node.draws) {
            if (seen.insert(drawn).second) {
                waiting.push_back(drawn);
            }
        }
    }
    return false;
}

bool OwnResources::keep_for(QPDFObjectHandle page) {
    work_ = 0;
    Index const first_new = nodes_.size();
    QPDFObjectHandle const resources = QPDFPageObjectHelper(page).getAttribute("/Resources", false);
    Index const index = node_for({page, page.getPageContents(), page}, resources);
    if (index == first_new) {
        for (Content const &appearance : appearances_on(page)) {
            draws(index, node_for(appearance));
        }
    }
    // The last one found first: what is drawn is settled before what draws it, which then is settled once.
    while (!unsettled_.empty() && work_ <= most_work) {
        Index const next = *unsettled_.rbegin();
        unsettled_.erase(next);
        settle(next);
    }
    if (work_ > most_work) {
        give_up(first_new);
    }
    for (Index made = first_new; made < nodes_.size(); ++made) {
        cut(nodes_[made], *page.getOwningQPDF());
    }
    return !keeps_more(index);
}

} // namespace zivlet_pdf
