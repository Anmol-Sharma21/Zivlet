// The ways out of a part's pages (see OwnObjects).
#include "zivlet_pdf_split.hh"

#include <array>

namespace zivlet_pdf {

namespace {

/// What only the whole document has, by /Type.
constexpr std::array<char const *, 7> whole_documents = {"/Catalog", "/StructTreeRoot", "/StructElem", "/Outlines",
                                                         "/Thread",  "/Bead",           "/Template"};

bool is_annotation(QPDFObjectHandle object) {
    return object.getKey("/Type").isNameAndEquals("/Annot") ||
           (object.getKey("/Subtype").isName() && object.getKey("/Rect").isArray());
}

bool is_field(QPDFObjectHandle object) {
    return object.getKey("/FT").isName() ||
           (object.getKey("/T").isString() && (object.hasKey("/Kids") || object.hasKey("/Parent")));
}

/// A structure element may leave its /Type out; an action, which has /S too, has no parent in /P.
bool is_structure(QPDFObjectHandle object) {
    return object.getKey("/S").isName() && object.getKey("/P").isDictionary();
}

/// An action's name is in /S; a dictionary of resources may have an /S too, which is no name.
bool is_action(QPDFObjectHandle object) { return object.getKey("/S").isName(); }

/// Takes the lists of layers a viewer shows, which nest, and leaves out what has no layer in it any more.
class LayerList {
  public:
    /// The list with what still has a layer in it. A text is the name of what comes after it.
    QPDFObjectHandle with_layers(QPDFObjectHandle list, int depth = 0) {
        std::vector<QPDFObjectHandle> kept;
        if (depth > deepest) {
            return QPDFObjectHandle::newArray();
        }
        // A list may hold itself, or one list many times over: each is shown once, where it first is not too deep.
        if (list.isIndirect() && !seen_.insert(list.getObjGen()).second) {
            return QPDFObjectHandle::newArray();
        }
        QPDFObjectHandle name = QPDFObjectHandle::newNull();
        for (QPDFObjectHandle item : list.getArrayAsVector()) {
            if (left_ == 0) {
                break;
            }
            --left_;
            if (item.isString()) {
                name = item;
                continue;
            }
            QPDFObjectHandle const group = item.isArray() ? with_layers(item, depth + 1) : item;
            if (group.isArray() ? group.getArrayNItems() > 0 : group.isDictionary()) {
                if (name.isString()) {
                    kept.push_back(name);
                }
                kept.push_back(group);
            }
            name = QPDFObjectHandle::newNull();
        }
        return QPDFObjectHandle::newArray(kept);
    }

  private:
    /// Deeper or longer than this is not a list for people to read. The rest is left out without a word: the layers
    /// themselves, and whether they show, do not depend on the list.
    static constexpr int deepest = 20;
    size_t left_ = 100'000;
    std::set<QPDFObjGen> seen_;
};

/// The names of groups of layers the part does not have are the other pages'.
void drop_empty_groups(QPDFObjectHandle root) {
    QPDFObjectHandle const settings = root.getKey("/OCProperties");
    QPDFObjectHandle shown = settings.isDictionary() ? settings.getKey("/D") : QPDFObjectHandle::newNull();
    if (shown.isDictionary() && shown.getKey("/Order").isArray()) {
        shown.replaceKey("/Order", LayerList().with_layers(shown.getKey("/Order")));
    }
}

} // namespace

void OwnObjects::replaced(QPDFObjectHandle first, QPDFObjectHandle second) {
    if (first.isIndirect() && !first.isSameObjectAs(second)) {
        second_.try_emplace(first.getObjGen(), second);
    }
}

void OwnObjects::keep_only(QPDF &source) {
    std::vector<QPDFObjectHandle> const pages = part_.getAllPages();
    for (QPDFObjectHandle const &page : pages) {
        seen_.insert(page.getObjGen());
        mark_annotations(page);
    }
    for (QPDFObjectHandle page : pages) {
        page.removeKey("/B");
        visit(page);
    }
    walk();
    pages_walked_ = true;
    copy_layers(source);
    QPDFObjectHandle root = part_.getRoot();
    keep_fonts_in_use();
    seen_.insert(root.getObjGen());
    visit(root);
    walk();
    drop_empty_groups(root);
}

/// A form's default resources are for the text in its fields, and hold every page's fonts; some files name the pages'
/// shared dictionary there.
void OwnObjects::keep_fonts_in_use() {
    QPDFObjectHandle form = part_.getRoot().getKey("/AcroForm");
    if (!form.isDictionary() || !form.getKey("/DR").isDictionary()) {
        return;
    }
    if (form.getKey("/DA").isString()) {
        text_names_.merge(names_in(form.getKey("/DA").getStringValue()));
    }
    QPDFObjectHandle const shared = form.getKey("/DR");
    QPDFObjectHandle own = QPDFObjectHandle::newDictionary();
    if (shared.hasKey("/Encoding")) {
        own.replaceKey("/Encoding", shared.getKey("/Encoding"));
    }
    if (shared.getKey("/Font").isDictionary()) {
        QPDFObjectHandle fonts = QPDFObjectHandle::newDictionary();
        for (auto const &[name, font] : shared.getKey("/Font").getDictAsMap()) {
            if (text_names_.contains(name)) {
                fonts.replaceKey(name, font);
            }
        }
        own.replaceKey("/Font", fonts);
    }
    form.replaceKey("/DR", own);
}

/// An annotation on a page is the part's, and so are the fields it hangs from, which keep the kids that are marked.
void OwnObjects::mark_annotations(QPDFObjectHandle page) {
    if (!page.getKey("/Annots").isArray()) {
        return;
    }
    for (QPDFObjectHandle annotation : page.getKey("/Annots").getArrayAsVector()) {
        bool const is_widget = annotation.isDictionary() && annotation.getKey("/Subtype").isNameAndEquals("/Widget");
        if (annotation.isIndirect()) {
            own_.insert(annotation.getObjGen());
        }
        note_text(annotation);
        QPDFObjectHandle field = is_widget ? annotation.getKey("/Parent") : QPDFObjectHandle::newNull();
        while (field.isDictionary() && field.isIndirect() && own_.insert(field.getObjGen()).second) {
            note_text(field);
            field = field.getKey("/Parent");
        }
    }
}

void OwnObjects::note_text(QPDFObjectHandle field) {
    if (field.isDictionary() && field.getKey("/DA").isString()) {
        text_names_.merge(names_in(field.getKey("/DA").getStringValue()));
    }
}

/// Which layers show is in the catalog. Without it every layer the pages use would.
void OwnObjects::copy_layers(QPDF &source) {
    QPDFObjectHandle settings = source.getRoot().getKey("/OCProperties");
    if (layers_.empty() || !settings.isDictionary()) {
        return;
    }
    if (!settings.isIndirect()) {
        settings = source.makeIndirectObject(settings);
    }
    QPDFObjectHandle copy = part_.copyForeignObject(settings);
    copy.removeKey("/Configs");
    part_.getRoot().replaceKey("/OCProperties", copy);
}

void OwnObjects::walk() {
    while (!waiting_.empty()) {
        QPDFObjectHandle const next = waiting_.back();
        waiting_.pop_back();
        visit(next);
    }
}

void OwnObjects::visit(QPDFObjectHandle container) {
    if (container.isStream()) {
        visit_dictionary(container.getDict());
    } else if (container.isDictionary()) {
        visit_dictionary(container);
    } else if (container.isArray()) {
        for (int i = container.getArrayNItems() - 1; i >= 0; --i) {
            QPDFObjectHandle const child = container.getArrayItem(i);
            QPDFObjectHandle const stays = kept(child);
            if (stays.isNull() && !child.isNull()) {
                container.eraseItem(i);
            } else if (!stays.isSameObjectAs(child)) {
                container.setArrayItem(i, stays);
            }
        }
    }
}

void OwnObjects::visit_dictionary(QPDFObjectHandle dictionary) {
    // Another application's private copy of the document, and links into the structure, and the articles, which
    // a part does not have.
    if (dictionary.isDictionaryOfType("/Page") || dictionary.getKey("/Subtype").isNameAndEquals("/Form")) {
        dictionary.removeKey("/PieceInfo");
    }
    if (is_action(dictionary)) {
        dictionary.removeKey("/SD");
    }
    if (dictionary.getKey("/S").isNameAndEquals("/Thread")) {
        dictionary.removeKey("/D");
        dictionary.removeKey("/B");
    }
    bool const is_root = dictionary.getKey("/Type").isNameAndEquals("/Catalog");
    for (std::string const &key : dictionary.getKeys()) {
        if (is_root && key == "/Pages") {
            continue;
        }
        QPDFObjectHandle const child = dictionary.getKey(key);
        QPDFObjectHandle const stays = kept(child);
        if (stays.isNull()) {
            dictionary.removeKey(key);
        } else if (!stays.isSameObjectAs(child)) {
            dictionary.replaceKey(key, stays);
        }
    }
}

QPDFObjectHandle OwnObjects::kept(QPDFObjectHandle child) {
    auto const second = child.isIndirect() ? second_.find(child.getObjGen()) : second_.end();
    QPDFObjectHandle const object = second == second_.end() ? child : second->second;
    if (!object.isStream() && !object.isDictionary() && !object.isArray()) {
        return object;
    }
    if (object.isDictionary() && belongs_elsewhere(object)) {
        return QPDFObjectHandle::newNull();
    }
    if (!object.isIndirect() || seen_.insert(object.getObjGen()).second) {
        waiting_.push_back(object);
    }
    if (!pages_walked_ && object.isIndirect() && object.isDictionaryOfType("/OCG")) {
        layers_.insert(object.getObjGen());
    }
    return object;
}

bool OwnObjects::belongs_elsewhere(QPDFObjectHandle object) const {
    for (char const *type : whole_documents) {
        if (object.getKey("/Type").isNameAndEquals(type)) {
            return true;
        }
    }
    if (!object.isIndirect()) {
        return false;
    }
    if (pages_walked_ && object.isDictionaryOfType("/OCG")) {
        return !layers_.contains(object.getObjGen());
    }
    bool const is_page = object.isDictionaryOfType("/Page") || object.isDictionaryOfType("/Pages");
    if (is_page) {
        return false;
    }
    return !own_.contains(object.getObjGen()) &&
           (is_annotation(object) || is_field(object) || is_structure(object));
}

} // namespace zivlet_pdf
