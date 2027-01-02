// The names in a piece of content, and what each of them is the name of.
#ifndef ZIVLET_PDF_NAMES_HH
#define ZIVLET_PDF_NAMES_HH

#include <qpdf/QPDFObjectHandle.hh>
#include <qpdf/Pipeline.hh>

#include <map>
#include <set>
#include <string>
#include <vector>

namespace zivlet_pdf {

/// Everything in the bytes of some content that could be a name, each with its slash.
std::set<std::string> names_in(std::string const &content);

/// Collects what `names_in` gives from bytes that come in pieces.
class NameFinder : public Pipeline {
  public:
    NameFinder() : Pipeline("names", nullptr) {}
    void write(unsigned char const *data, size_t length) override;
    void finish() override { end_name(); }
    std::set<std::string> names;
    /// How long all the names are together, the one being read too.
    size_t length() const { return bytes_ + name_.size(); }

  private:
    void take(char c);
    void end_name();
    void add(std::string const &name);
    std::string name_;
    size_t bytes_ = 0;
};

/// The names some content uses, by the kind of resource its operators look them up as, and the names nobody can place:
/// before an operator there is none of, left over, or anywhere near something that is not PDF. Readers leave damage in
/// different ways, so content with any in it has every name in its bytes here or there. What stands in a text, a
/// comment, a picture's data, a tag or a property list names no resource.
struct ContentNames {
    std::map<std::string, std::set<std::string>> used;
    std::set<std::string> doubtful;
};

ContentNames names_used_in(std::string const &content);

} // namespace zivlet_pdf

#endif
