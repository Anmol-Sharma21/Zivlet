#include "zivlet_pdf_links.hh"

#include <qpdf/QPDFOutlineDocumentHelper.hh>

#include <exception>
#include <functional>
#include <set>
#include <string>

namespace zivlet_pdf {

namespace {

using Container = std::function<void(QPDFObjectHandle container)>;

std::vector<QPDFObjectHandle> held_by(QPDFObjectHandle container) {
    if (container.isArray()) {
        return container.getArrayAsVector();
    }
    std::vector<QPDFObjectHandle> held;
    for (auto const &[key, value] : container.getDictAsMap()) {
        held.push_back(value);
    }
    return held;
}

/// Calls `visit` once with every array and dictionary the pages lead to, a stream's dictionary too, before it goes on
/// to what they hold by then. It does not go up into the tree of all pages.
void walk(std::vector<QPDFObjectHandle> waiting, Container const &visit) {
    std::set<QPDFObjGen> seen;
    while (!waiting.empty()) {
        QPDFObjectHandle const next = waiting.back();
        waiting.pop_back();
        if (next.isIndirect() && !seen.insert(next.getObjGen()).second) {
            continue;
        }
        QPDFObjectHandle const container = next.isStream() ? next.getDict() : next;
        bool const is_usable = container.isArray() || container.isDictionary();
        if (!is_usable || container.isDictionaryOfType("/Pages")) {
            continue;
        }
        visit(container);
        for (QPDFObjectHandle const &held : held_by(container)) {
            if (held.isArray() || held.isDictionary() || held.isStream()) {
                waiting.push_back(held);
            }
        }
    }
}

/// Finds the places that names stand for.
class Places {
  public:
    explicit Places(QPDF &document) : pages_(document.getAllPages()), names_(document) {}

    /// Puts the place itself under `key`, which holds a destination, when it is there by a name or a page's number.
    void settle(QPDFObjectHandle holder, std::string const &key) {
        QPDFObjectHandle const destination = holder.getKey(key);
        bool const is_named = destination.isString() || destination.isName();
        QPDFObjectHandle const place = is_named ? named(destination) : destination;
        if (place.isArray()) {
            return holder.replaceKey(key, with_page(place));
        }
        if (is_named) {
            holder.removeKey(key);
        }
    }

  private:
    /// A PDF keeps names as texts in a tree, and before version 1.2 as names in a dictionary. Viewers look for a name
    /// of one sort among the other too.
    QPDFObjectHandle named(QPDFObjectHandle name) {
        std::string const text = name.isName() ? name.getName().substr(1) : name.getUTF8Value();
        QPDFObjectHandle const other =
            name.isName() ? QPDFObjectHandle::newUnicodeString(text) : QPDFObjectHandle::newName("/" + text);
        QPDFObjectHandle const place = resolved(name);
        return place.isArray() ? place : resolved(other);
    }

    /// A tree of names too damaged to be read has no places.
    QPDFObjectHandle resolved(QPDFObjectHandle name) {
        try {
            return names_.resolveNamedDest(name);
        } catch (std::exception const &) {
            return QPDFObjectHandle::newNull();
        }
    }

    /// A page's number would be another page's in the merge.
    QPDFObjectHandle with_page(QPDFObjectHandle place) const {
        std::vector<QPDFObjectHandle> items = place.getArrayAsVector();
        if (!items.empty() && items[0].isInteger()) {
            long long const number = items[0].getIntValue();
            bool const is_there = number >= 0 && static_cast<size_t>(number) < pages_.size();
            items[0] = is_there ? pages_[static_cast<size_t>(number)] : QPDFObjectHandle::newNull();
        }
        return QPDFObjectHandle::newArray(items);
    }

    std::vector<QPDFObjectHandle> pages_;
    QPDFOutlineDocumentHelper names_;
};

} // namespace

void name_no_destinations(QPDF &document) {
    Places places(document);
    walk(document.getAllPages(), [&places](QPDFObjectHandle container) {
        if (!container.isDictionary()) {
            return;
        }
        if (container.getKey("/Subtype").isNameAndEquals("/Link")) {
            places.settle(container, "/Dest");
        }
        if (container.getKey("/S").isNameAndEquals("/GoTo")) {
            places.settle(container, "/D");
        }
    });
}

void point_at(std::map<QPDFObjGen, QPDFObjectHandle> const &second, std::vector<QPDFObjectHandle> const &pages) {
    auto const replacement = [&second](QPDFObjectHandle held) {
        return held.isIndirect() ? second.find(held.getObjGen()) : second.end();
    };
    walk(pages, [&](QPDFObjectHandle container) {
        if (container.isArray()) {
            for (int i = 0; i < container.getArrayNItems(); ++i) {
                if (auto const found = replacement(container.getArrayItem(i)); found != second.end()) {
                    container.setArrayItem(i, found->second);
                }
            }
            return;
        }
        for (auto const &[key, value] : container.getDictAsMap()) {
            if (auto const found = replacement(value); found != second.end()) {
                container.replaceKey(key, found->second);
            }
        }
    });
}

} // namespace zivlet_pdf
