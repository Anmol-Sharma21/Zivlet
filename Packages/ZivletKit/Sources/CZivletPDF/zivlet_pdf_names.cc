// The names in a piece of content, and what each of them is the name of.
#include "zivlet_pdf_names.hh"

#include <qpdf/Pl_QPDFTokenizer.hh>
#include <qpdf/QPDFTokenizer.hh>

#include <algorithm>
#include <cctype>
#include <string_view>

namespace zivlet_pdf {

namespace {

using Names = std::set<std::string>;

/// What ends a name.
constexpr std::string_view delimiters("\0\t\n\f\r ()<>[]{}/%", 16);

int hex_digit(char c) {
    if (c >= '0' && c <= '9') {
        return c - '0';
    }
    char const lower = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return lower >= 'a' && lower <= 'f' ? lower - 'a' + 10 : -1;
}

/// `name` with its #hh escapes read.
std::string unescaped(std::string const &name) {
    std::string result;
    for (size_t i = 0; i < name.size(); ++i) {
        int const high = name[i] == '#' && i + 2 < name.size() ? hex_digit(name[i + 1]) : -1;
        int const low = high >= 0 ? hex_digit(name[i + 2]) : -1;
        if (low >= 0) {
            result += static_cast<char>(high * 16 + low);
            i += 2;
        } else {
            result += name[i];
        }
    }
    return result;
}

/// The kind of resource the last name before an operator is; nullptr for an operator that uses none.
char const *kind_used_by(std::string const &word) {
    static std::map<std::string, char const *> const kinds = {
        {"Do", "/XObject"},   {"Tf", "/Font"},     {"gs", "/ExtGState"},   {"sh", "/Shading"},
        {"cs", "/ColorSpace"}, {"CS", "/ColorSpace"}, {"scn", "/Pattern"},    {"SCN", "/Pattern"},
        {"sc", "/Pattern"},   {"SC", "/Pattern"},  {"BDC", "/Properties"}, {"DP", "/Properties"}};
    auto const kind = kinds.find(word);
    return kind == kinds.end() ? nullptr : kind->second;
}

/// How many operands an operator has whose first one is a name of nothing: a tag or a rendering intent.
size_t operands_after_tag(std::string const &word) {
    static std::map<std::string, size_t> const counts = {{"BMC", 1}, {"MP", 1}, {"ri", 1}, {"BDC", 2}, {"DP", 2}};
    auto const count = counts.find(word);
    return count == counts.end() ? 0 : count->second;
}

/// A number in a way qpdf does not read, like --5, and no operator.
bool is_odd_number(std::string const &word) {
    return !word.empty() && std::string_view("0123456789+-.").find(word[0]) != std::string_view::npos;
}

/// Where a picture's data may have ended already: an EI with a delimiter after it. qpdf and others need no space
/// before it.
size_t early_end(std::string const &data) {
    for (size_t at = data.find("EI"); at != std::string::npos; at = data.find("EI", at + 1)) {
        if (at + 2 == data.size() || delimiters.find(data[at + 2]) != std::string_view::npos) {
            return at;
        }
    }
    return std::string::npos;
}

/// Follows the operators of some content.
class OperatorReader : public QPDFObjectHandle::TokenFilter {
  public:
    void handleToken(QPDFTokenizer::Token const &token) override;
    void handleEOF() override;

    std::map<std::string, Names> used;
    Names doubtful;
    /// Every name read as a name, and every one in what is no name.
    Names seen;
    bool is_damaged = false;

  private:
    using Type = QPDFTokenizer::token_type_e;
    /// An operand: the spellings of a name, or none for anything else.
    using Operand = Names;

    void handle_name(QPDFTokenizer::Token const &token);
    void handle_word(std::string const &word);
    void handle_picture(std::string const &data);
    void close(bool is_list);
    void operand(Operand const &names);
    void picture_entry(Operand const &names);
    void begin_picture();
    void run(std::string const &word);
    void use(char const *kind, Names const &names);
    void hold(Operand const &names);
    void doubt_operands();

    /// No operator takes as many operands; what is held beyond that is left over.
    static constexpr size_t most_operands = 1'000;
    std::vector<Operand> operands_;
    /// The names inside the lists and dictionaries among the operands.
    Names nested_;
    /// What is open, from the outside in: true for a list, false for a dictionary.
    std::vector<bool> open_;
    /// Between BI and ID, where keys and values take turns.
    bool in_picture_ = false;
    bool is_key_next_ = true;
    Names key_;
    /// After a picture's data, which has to end with EI.
    bool is_end_due_ = false;
    /// What was used since the last picture: part of its data after all when another EI comes.
    std::map<std::string, Names> since_picture_;
};

void OperatorReader::handleToken(QPDFTokenizer::Token const &token) {
    Type const type = token.getType();
    if (type == Type::tt_space || type == Type::tt_eof) {
        return;
    }
    if (type == Type::tt_comment || type == Type::tt_string) {
        seen.merge(names_in(token.getRawValue()));
    }
    if (type == Type::tt_comment) {
        return;
    }
    if (is_end_due_ && !token.isWord("EI")) {
        is_damaged = true;
        is_end_due_ = false;
    }
    switch (type) {
    case Type::tt_name:
        return handle_name(token);
    case Type::tt_word:
        return handle_word(token.getValue());
    case Type::tt_inline_image:
        return handle_picture(token.getRawValue());
    case Type::tt_array_open:
    case Type::tt_dict_open:
        return open_.push_back(type == Type::tt_array_open);
    case Type::tt_array_close:
    case Type::tt_dict_close:
        return close(type == Type::tt_array_close);
    case Type::tt_bad:
    case Type::tt_brace_open:
    case Type::tt_brace_close:
        is_damaged = true;
        return;
    default:
        return operand({});
    }
}

void OperatorReader::handleEOF() {
    is_damaged = is_damaged || in_picture_ || is_end_due_ || !open_.empty();
    doubt_operands();
    for (auto const &[kind, names] : since_picture_) {
        used[kind].insert(names.begin(), names.end());
    }
}

void OperatorReader::handle_name(QPDFTokenizer::Token const &token) {
    Names names = names_in(token.getRawValue());
    names.insert(token.getValue());
    seen.insert(names.begin(), names.end());
    operand(names);
}

void OperatorReader::operand(Operand const &names) {
    if (in_picture_) {
        picture_entry(names);
    } else if (!open_.empty()) {
        nested_.insert(names.begin(), names.end());
    } else {
        hold(names);
    }
}

void OperatorReader::hold(Operand const &names) {
    if (operands_.size() == most_operands) {
        doubt_operands();
    }
    operands_.push_back(names);
}

void OperatorReader::close(bool is_list) {
    if (open_.empty() || open_.back() != is_list) {
        is_damaged = true;
        return;
    }
    open_.pop_back();
    if (!open_.empty()) {
        return;
    }
    if (in_picture_) {
        is_damaged = is_damaged || is_key_next_;
        is_key_next_ = true;
        return;
    }
    if (is_list) {
        doubtful.merge(nested_);
    }
    nested_.clear();
    hold({});
}

/// The only name that is a resource's is the colour space, which may also be the base of a list of colours.
void OperatorReader::picture_entry(Operand const &names) {
    if (open_.empty() && is_key_next_) {
        is_damaged = is_damaged || names.empty();
        key_ = names;
        is_key_next_ = false;
        return;
    }
    if (key_.contains("/CS") || key_.contains("/ColorSpace")) {
        use("/ColorSpace", names);
    }
    is_key_next_ = is_key_next_ || open_.empty();
}

void OperatorReader::begin_picture() {
    doubt_operands();
    for (auto &[kind, names] : since_picture_) {
        used[kind].merge(names);
    }
    since_picture_.clear();
    in_picture_ = true;
    is_key_next_ = true;
}

void OperatorReader::handle_picture(std::string const &data) {
    is_end_due_ = true;
    size_t const end = early_end(data);
    seen.merge(names_in(data.substr(0, end)));
    if (end != std::string::npos) {
        is_damaged = true;
    }
}

void OperatorReader::handle_word(std::string const &word) {
    if (word == "EI") {
        if (!is_end_due_) {
            is_damaged = true;
            since_picture_.clear();
        }
        is_end_due_ = false;
        return doubt_operands();
    }
    if (word == "ID") {
        is_damaged = is_damaged || !in_picture_ || !is_key_next_ || !open_.empty();
        in_picture_ = false;
        open_.clear();
        return doubt_operands();
    }
    if (is_odd_number(word) || (word == "R" && !open_.empty())) {
        return operand({});
    }
    if (in_picture_ || !open_.empty()) {
        is_damaged = true;
        in_picture_ = false;
        open_.clear();
    }
    if (word == "BI") {
        return begin_picture();
    }
    run(word);
}

/// The last operand is what the operator uses; a font is followed by its size. Any other name is in nobody's use.
void OperatorReader::run(std::string const &word) {
    if (!operands_.empty() && operands_.size() == operands_after_tag(word)) {
        operands_.erase(operands_.begin());
    }
    char const *const kind = kind_used_by(word);
    if (kind != nullptr && !operands_.empty()) {
        size_t const at = operands_.size() - (word == "Tf" && operands_.size() > 1 ? 2 : 1);
        use(kind, operands_[at]);
        operands_[at].clear();
    }
    doubt_operands();
}

void OperatorReader::use(char const *kind, Names const &names) { since_picture_[kind].insert(names.begin(), names.end()); }

void OperatorReader::doubt_operands() {
    for (Operand const &names : operands_) {
        doubtful.insert(names.begin(), names.end());
    }
    doubtful.merge(nested_);
    operands_.clear();
    nested_.clear();
}

} // namespace

void NameFinder::write(unsigned char const *data, size_t length) {
    for (size_t i = 0; i < length; ++i) {
        take(static_cast<char>(data[i]));
    }
}

void NameFinder::take(char c) {
    if (delimiters.find(c) == std::string_view::npos) {
        if (!name_.empty()) {
            name_ += c;
        }
        return;
    }
    end_name();
    if (c == '/') {
        name_ = "/";
    }
}

void NameFinder::end_name() {
    if (!name_.empty()) {
        add(name_.find('#') == std::string::npos ? name_ : unescaped(name_));
        add(name_);
    }
    name_.clear();
}

void NameFinder::add(std::string const &name) {
    if (names.insert(name).second) {
        bytes_ += name.size();
    }
}

std::set<std::string> names_in(std::string const &content) {
    NameFinder finder;
    finder.write(reinterpret_cast<unsigned char const *>(content.data()), content.size());
    finder.finish();
    return finder.names;
}

ContentNames names_used_in(std::string const &content) {
    OperatorReader reader;
    Pl_QPDFTokenizer tokens("operators", &reader);
    tokens.write(reinterpret_cast<unsigned char const *>(content.data()), content.size());
    tokens.finish();
    ContentNames result{reader.used, reader.doubtful};
    for (std::string const &name : names_in(content)) {
        if (reader.is_damaged || !reader.seen.contains(name)) {
            result.doubtful.insert(name);
        }
    }
    return result;
}

} // namespace zivlet_pdf
