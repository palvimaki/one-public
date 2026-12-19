#include "One.hpp"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <fstream>
#include <iomanip>
#include <limits>
#include <locale>
#include <random>
#include <set>
#include <sstream>
#include <stdexcept>
#include <tuple>
#include <string_view>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#else
#include <fcntl.h>
#include <unistd.h>
#endif

namespace one {
namespace fs = std::filesystem;
using std::string;
namespace {
constexpr char hex[] = "0123456789ABCDEF";
constexpr char spaces[] = " \t\r\n";
constexpr auto missing = string::npos;

void require(bool valid) {
    if (!valid) throw std::runtime_error("Invalid One revision");
}

int digit(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

string identifier(string s) {
    require(s.size() == 36);
    for (size_t i = 0; i < s.size(); ++i) {
        if (i == 8 || i == 13 || i == 18 || i == 23) require(s[i] == '-');
        else {
            const int d = digit(s[i]);
            require(d >= 0);
            s[i] = hex[d];
        }
    }
    return s;
}

unsigned scalar(const string& s, size_t& i) {
    unsigned c = static_cast<unsigned char>(s[i++]);
    if (c < 128) return c;
    require(c >= 0xC2 && c <= 0xF4);
    const int n = c < 0xE0 ? 1 : c < 0xF0 ? 2 : 3;
    c &= 63u >> n;
    for (int j = 0; j < n; ++j) {
        require(i < s.size() && (s[i] & 0xC0) == 0x80);
        c = c * 64 + (s[i++] & 63);
    }
    require((n != 2 || c >= 2048) && (n != 3 || c >= 65536) &&
            (c < 0xD800 || c > 0xDFFF) && c <= 0x10FFFF);
    return c;
}

string quote(const string& s) {
    string out = "\"";
    for (unsigned char c : s) {
        if (c < 32) {
            out += "\\u00";
            out += hex[c >> 4];
            out += hex[c & 15];
        } else {
            if (c == '"' || c == '\\') out += '\\';
            out += static_cast<char>(c);
        }
    }
    return out + '"';
}

// Decode the flat revision format only. Accept escaped UTF-16 from other writers.
struct Reader {
    const string& bytes;
    size_t i = 0;

    char next() {
        require(i < bytes.size());
        return bytes[i++];
    }
    void whitespace() {
        while (i < bytes.size() && std::string_view(spaces).find(bytes[i]) != missing) ++i;
    }
    bool take(char c) {
        whitespace();
        if (i == bytes.size() || bytes[i] != c) return false;
        ++i;
        return true;
    }
    unsigned unit() {
        unsigned value = 0;
        for (int j = 0; j < 4; ++j) {
            int d = digit(next());
            require(d >= 0);
            value = value * 16 + d;
        }
        return value;
    }
    string value() {
        require(take('"'));
        string result;
        for (;;) {
            auto c = next();
            if (c == '"') return result;
            require(static_cast<unsigned char>(c) >= 32);
            if (c != '\\') {
                result += c;
                continue;
            }
            c = next();
            if (c != 'u') {
                const auto escape = string("\"\\/bfnrt").find(c);
                require(escape != missing);
                result += "\"\\/\b\f\n\r\t"[escape];
                continue;
            }
            unsigned cp = unit();
            if (cp >= 0xD800 && cp <= 0xDBFF) {
                require(next() == '\\' && next() == 'u');
                const auto lo = unit();
                require(lo >= 0xDC00 && lo <= 0xDFFF);
                cp = 0x10000 + (cp - 0xD800) * 1024 + lo - 0xDC00;
            }
            require(cp < 0xD800 || cp > 0xDFFF);
            if (cp < 128) result += static_cast<char>(cp);
            else {
                const int n = cp < 2048 ? 1 : cp < 65536 ? 2 : 3;
                result += static_cast<char>((n == 1 ? 192 : n == 2 ? 224 : 240) | (cp >> (6 * n)));
                for (int j = n - 1; j >= 0; --j)
                    result += static_cast<char>(128 | ((cp >> (6 * j)) & 63));
            }
        }
    }
    void digits() {
        size_t start = i;
        while (i < bytes.size() && bytes[i] >= '0' && bytes[i] <= '9') ++i;
        require(i > start);
    }
    double seconds() {
        whitespace();
        const size_t start = i;
        if (i < bytes.size() && bytes[i] == '-') ++i;
        if (i < bytes.size() && bytes[i] == '0') ++i;
        else digits();
        if (i < bytes.size() && bytes[i] == '.') { ++i; digits(); }
        if (i < bytes.size() && (bytes[i] == 'e' || bytes[i] == 'E')) {
            ++i;
            if (i < bytes.size() && (bytes[i] == '+' || bytes[i] == '-')) ++i;
            digits();
        }
        std::istringstream input(bytes.substr(start, i - start));
        input.imbue(std::locale::classic());
        double result = 0;
        require((input >> result) && std::isfinite(result));
        return result;
    }
};

string readFile(const fs::path& path) {
    if (!fs::is_regular_file(fs::symlink_status(path))) throw std::runtime_error("Missing revision");
    std::ifstream input;
    input.exceptions(std::ios::badbit | std::ios::failbit);
    input.open(path, std::ios::binary);
    string bytes(static_cast<size_t>(fs::file_size(path)), '\0');
    input.read(bytes.data(), static_cast<std::streamsize>(bytes.size()));
    return bytes;
}

// Stage on the destination volume. Only publish a complete file. An exclusive
// export or immutable revision must never overwrite a concurrent writer.
void writeFile(const fs::path& path, const string& bytes, bool replace = false) {
    const auto temp = path.parent_path() / (".one-" + uuid() + ".tmp");
#ifdef _WIN32
    HANDLE file = CreateFileW(temp.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) throw std::system_error(GetLastError(), std::system_category(), "Create");
    DWORD error = ERROR_SUCCESS;
    for (size_t pos = 0; pos < bytes.size();) {
        DWORD done = 0;
        const auto count = static_cast<DWORD>(std::min<size_t>(bytes.size() - pos, 1 << 20));
        if (!WriteFile(file, bytes.data() + pos, count, &done, nullptr)) { error = GetLastError(); break; }
        if (!done) { error = ERROR_WRITE_FAULT; break; }
        pos += done;
    }
    if (!error && !FlushFileBuffers(file)) error = GetLastError();
    if (!CloseHandle(file) && !error) error = GetLastError();
    if (!error && !MoveFileExW(temp.c_str(), path.c_str(), MOVEFILE_WRITE_THROUGH |
                              (replace ? MOVEFILE_REPLACE_EXISTING : 0))) error = GetLastError();
    if (error) {
        DeleteFileW(temp.c_str());
        throw std::system_error(error, std::system_category(), "Save");
    }
#else
    const int fd = open(temp.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (fd < 0) throw std::system_error(errno, std::generic_category(), "Create");
    int error = 0;
    for (size_t pos = 0; pos < bytes.size();) {
        const auto n = write(fd, bytes.data() + pos, std::min<size_t>(bytes.size() - pos, 1 << 20));
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { error = n == 0 ? EIO : errno; break; }
        pos += static_cast<size_t>(n);
    }
    if (!error && fsync(fd)) error = errno;
    if (close(fd) && !error) error = errno;
    if (!error) {
        if (replace) {
            if (rename(temp.c_str(), path.c_str())) error = errno;
        } else {
#ifdef __linux__
            if (renameat2(AT_FDCWD, temp.c_str(), AT_FDCWD, path.c_str(), RENAME_NOREPLACE)) error = errno;
#elif defined(__APPLE__)
            if (renamex_np(temp.c_str(), path.c_str(), RENAME_EXCL)) error = errno;
#else
            if (link(temp.c_str(), path.c_str())) error = errno;
            else unlink(temp.c_str());
#endif
        }
    }
    if (error) {
        unlink(temp.c_str());
        throw std::system_error(error, std::generic_category(), "Save");
    }
#endif
}

string lower(string s) {
    for (size_t i = 0; i < s.size(); ++i) {
        if (s[i] >= 'A' && s[i] <= 'Z') s[i] += 'a' - 'A';
        // Latin-1 uppercase letters, including Finnish, encoded in UTF-8.
        if (i && static_cast<unsigned char>(s[i - 1]) == 195) {
            unsigned char c = s[i];
            if (c >= 128 && c <= 158 && c != 151) s[i] = static_cast<char>(c + 32);
        }
    }
    return s;
}

// Same English and Finnish topic vocabulary as Apple/Shared/Intelligence.swift.
std::vector<string> topics(const string& text) {
    static const auto terms = [] {
        std::map<string, string> table;
        std::istringstream lines(R"(
meeting kokous kokoukse palaveri tapaaminen tapaamise neuvottelu agenda conference minutes
travel matka trip vacation holiday loma matkailu matkusta reissu tourism
flight lento lennot lennon lennolle airport airline airplane boarding lentokent lentokone
hotel hotelli lodging accommodation majoitus yöpyminen
car auto automobile vehicle ajoneuvo renkaat tires garage autolla
bicycle pyörä cycling bike pyöräily polkupyörä
train juna railway rautatie
skiing hiihto ski skis skier hiihdo hiihdä suksi suksia laskettelu lumilauta
hiking vaellus hike trek trekking trail polku retki retkeily retkellä patikointi
nature luonto luonnon luonnossa metsää metsä forest woods woodland wildlife
weather sää forecast ennuste sade sateen rain storm myrsky lumi lumen snow
health terveys tervey doctor lääkäri physician clinic klinikka hospital sairaala medical
dental hammas dentist teeth tooth hammaslääkäri hampaa
medicine lääke lääkkee pharmacy apteekki prescription reseptiä medication dosage
fitness liikunta training workout exercise treeni harjoitus kuntosali gym
sleep uni nukkuminen nuku insomnia unettomuus lepo
money raha finance talous budget budjetti savings säästö pankki bank
invoice lasku laskut laskun bill payment maksu receipt kuitti kuitin expense kulut
taxes verot tax vero verotus veron
home koti kodin house asunto apartment housing talo vuokra rent
repair remontti renovation korjaus maintenance huolto
food ruoka ruoan recipe resepti cooking dinner meal lunch breakfast keittiö illallinen lounas
groceries ostokset shopping kauppa ostoslista kauppalista maito milk bread leipä
family perhe children kids lapsi lapset lasten parent äiti isä mother father
pet lemmikki dog puppy koira pentu cat kissa
work työ job career hiring recruitment rekrytointi työn työpaikka
idea ajatus thoughts brainstorming brainstorm ajatuksia ideat suunnitelma plan
writing kirjoitus draft luonnos essay essee article artikkeli teksti manuscript
book kirja reading novel romaani lukeminen
research tutkimus tutkimukse study science tiede experiment koe tutkimusta
software ohjelmisto coding code koodi programming ohjelmointi app sovellus
music musiikki song laulu concert konsertti guitar kitara
photo kuva picture image photograph valokuva camera kamera
message viesti email mail sähköposti kirje letter
birthday syntymäpäivä synttärit present gift lahja
)");
        for (string line; std::getline(lines, line);) {
            std::istringstream words(line);
            string label;
            if (!(words >> label)) continue;
            table[label] = label;
            for (string word; words >> word;) table[word] = label;
        }
        return table;
    }();
    string sample = lower(text.substr(0, 12000));
    for (char& c : sample)
        if (static_cast<unsigned char>(c) < 128 && !(c >= 'a' && c <= 'z')) c = ' ';
    std::istringstream words(sample);
    std::set<string> labels;
    for (string word; words >> word;) {
        if (word.size() > 48) continue;
        for (int trim = 0; trim <= 8; ++trim) {
            auto term = terms.find(word);
            if (term != terms.end()) { labels.insert(term->second); break; }
            if (word.size() <= 4) break;
            word.pop_back();
        }
    }
    return {labels.begin(), labels.end()};
}
} // namespace

void validateUTF8(const string& s) {
    for (size_t i = 0; i < s.size();) scalar(s, i);
}

std::string jsonString(const std::string& value) {
    validateUTF8(value);
    return quote(value);
}

std::string readString(const std::string& bytes, std::size_t& pos) {
    Reader reader{bytes, pos};
    auto result = reader.value();
    validateUTF8(result);
    pos = reader.i;
    return result;
}

size_t wordCount(const string& text) {
    // A forwarded desktop locale may not exist on a minimal installation.
    static const std::locale locale = [] {
        for (const auto* name : {"", "C.UTF-8"}) {
            try { return std::locale(name); }
            catch (const std::runtime_error&) {}
        }
        return std::locale::classic();
    }();
    size_t words = 0;
    bool inside = false;
    for (size_t i = 0; i < text.size();) {
        auto c = scalar(text, i);
        if (inside && (c == '\'' || c == 0x2019 || (c >= 0x300 && c < 0x370))) continue;
        bool letter = c <= unsigned(std::numeric_limits<wchar_t>::max()) && std::isalnum(wchar_t(c), locale);
        if (letter && !inside) ++words;
        inside = letter;
    }
    return words;
}

string uuid() {
    static thread_local std::random_device random;
    std::uniform_int_distribution<int> nibble(0, 15);
    string result = "00000000-0000-0000-0000-000000000000";
    for (char& c : result) if (c != '-') c = hex[nibble(random)];
    result[14] = '4';
    result[19] = hex[8 + nibble(random) % 4];
    return result;
}

string title(const string& text) {
    auto begin = text.find_first_not_of(spaces);
    if (begin == missing) return "Untitled";
    string line = text.substr(begin, text.find_first_of("\r\n", begin) - begin);
    auto hashes = line.find_first_not_of('#');
    if (hashes >= 1 && hashes <= 6 && (line[hashes] == ' ' || line[hashes] == '\t')) {
        line.erase(0, line.find_first_not_of(spaces, hashes));
    } else {
        for (size_t i = 0; i + 1 < line.size(); ++i) {
            if ((line[i] == '.' || line[i] == '!' || line[i] == '?') &&
                (line[i + 1] == ' ' || line[i + 1] == '\t')) {
                line.resize(i + 1);
                break;
            }
        }
    }
    line.erase(line.find_last_not_of(spaces) + 1);
    size_t count = 0, cut = 0;
    for (size_t i = 0; i < line.size(); ++i) {
        if ((line[i] & 0xC0) == 0x80) continue;
        if (++count == 90) cut = i;
        if (count > 90) return line.substr(0, cut) + "…";
    }
    return line.empty() ? "Untitled" : line;
}

string filename(const string& text) {
    auto name = title(text);
    for (char& c : name) {
        if (static_cast<unsigned char>(c) < 32 || string("<>:\"/\\|?*").find(c) != missing)
            c = '_';
    }
    if (name.size() > 230) {
        size_t i = 230;
        while ((name[i] & 0xC0) == 0x80) --i;
        name.resize(i);
    }
    name.erase(name.find_last_not_of(" .") + 1);
    if (name.empty()) name = "Untitled";
    string stem = lower(name.substr(0, name.find('.')));
    stem.erase(stem.find_last_not_of(" ") + 1);
    if (stem == "con" || stem == "nul" || stem == "aux" || stem == "prn" ||
        (stem.size() == 4 && (stem.substr(0, 3) == "com" || stem.substr(0, 3) == "lpt") &&
         stem.back() >= '0' && stem.back() <= '9')) name = "_" + name;
    return name + ".txt";
}

void exportText(const fs::path& path, const string& text, bool replace) { writeFile(path, text, replace); }

string Library::encode(const Revision& r) {
    std::ostringstream stream;
    stream.imbue(std::locale::classic());
    stream << "{\"id\":" << quote(r.id) << ",\"revision\":" << quote(r.revision)
           << ",\"base\":" << (r.base.empty() ? "null" : quote(r.base)) << ",\"updated\":"
           << std::setprecision(std::numeric_limits<double>::max_digits10) << r.updated
           << ",\"text\":" << quote(*r.text) << "}";
    return stream.str();
}

Library::Revision Library::decode(const string& bytes) {
    Reader reader{bytes};
    Revision r{};
    std::set<string> seen;
    require(reader.take('{'));
    do {
        auto field = reader.value();
        require(seen.insert(field).second && reader.take(':'));
        if (field == "id") r.id = identifier(reader.value());
        else if (field == "revision") r.revision = identifier(reader.value());
        else if (field == "updated") r.updated = reader.seconds();
        else if (field == "text") r.text = reader.value();
        else if (field == "base") {
            if (reader.take('n')) require(reader.next() == 'u' && reader.next() == 'l' && reader.next() == 'l');
            else r.base = identifier(reader.value());
        } else require(false);
    } while (reader.take(','));
    require(reader.take('}') && bytes.find_first_not_of(spaces, reader.i) == missing);
    require(!r.id.empty() && !r.revision.empty() && seen.count("updated") && seen.count("text"));
    require(r.revision != r.base);
    validateUTF8(*r.text);
    return r;
}

Library::Library(fs::path root, fs::path sync)
    : local_(root / "Revisions"), sync_(std::move(sync)) {
    if (root.empty()) throw std::invalid_argument("Missing One storage location");
    fs::create_directories(local_);
    require(fs::is_directory(fs::symlink_status(local_)));
#ifndef _WIN32
    fs::permissions(local_, fs::perms::owner_all);
#endif
    exchange(local_, false);
}

// Traverse from roots only. A partial download (or cycle) stays invisible until
// the chain is complete. A later delivery can change which child inherits an ID.
void Library::index() {
    heads_.clear();
    identities_.clear();
    using Children = std::vector<const Revision*>;
    std::map<string, Children> roots, children;
    for (const auto& entry : records_) {
        const auto& r = entry.second;
        if (r.base.empty()) roots[r.id].push_back(&r);
        else {
            auto parent = records_.find(r.base);
            if (parent != records_.end() && parent->second.id == r.id)
                children[r.base].push_back(&r);
        }
    }
    Children queue;
    auto visit = [&](Children& group, const string& inherited) {
        auto first = std::min_element(group.begin(), group.end(), [](auto a, auto b) {
            return std::tie(a->updated, a->revision) < std::tie(b->updated, b->revision);
        });
        for (const auto* child : group) {
            auto& visible = identities_[child->revision];
            visible = child == *first ? inherited : child->revision;
            heads_[visible] = child->revision;
            queue.push_back(child);
        }
    };
    for (auto& root : roots) visit(root.second, root.first);
    for (size_t i = 0; i < queue.size(); ++i) {
        const auto& key = queue[i]->revision;
        auto found = children.find(key);
        if (found != children.end()) visit(found->second, identities_.at(key));
    }
    for (auto& entry : records_) {
        auto& r = entry.second;
        if (!identities_.count(entry.first) || heads_.at(identities_.at(entry.first)) != entry.first)
            r.text.reset();
        else if (!r.text) r.text = readText(r);
    }
}

string Library::readText(const Revision& r) const {
    if (r.text) return *r.text;
    auto loaded = decode(readFile(local_ / (r.revision + ".json")));
    require(loaded.revision == r.revision && loaded.id == r.id && loaded.base == r.base);
    return std::move(*loaded.text);
}

Note Library::makeNote(const Revision& r) const {
    auto text = readText(r);
    // A clear keeps the note discoverable by its last title.
    const auto* source = &r;
    string earlier;
    while (text.empty() && earlier.empty() && !source->base.empty()) {
        source = &records_.at(source->base);
        earlier = readText(*source);
    }
    const auto& words = text.empty() ? earlier : text;
    auto heading = title(words);
    auto tags = topics(words);
    return {identities_.at(r.revision), r.revision, std::move(text), std::move(heading),
            r.updated, std::move(tags)};
}

Note Library::save(string id, const string& text, string base) {
    validateUTF8(text);
    id = id.empty() ? uuid() : identifier(id);
    if (base.empty() && text.empty()) return {id, {}, {}, "Untitled", 0, {}};
    if (!base.empty()) {
        base = identifier(base);
        if (!identities_.count(base)) throw std::runtime_error("Missing original revision");
        const auto& parent = records_.at(base);
        if (parent.text && text == *parent.text) return makeNote(parent);
        id = parent.id; // The base can have moved to another visible branch after sync.
    }
    double now = std::chrono::duration<double>(std::chrono::system_clock::now().time_since_epoch()).count();
    const bool append = !base.empty() && heads_.at(identities_.at(base)) == base;
    if (!append && heads_.count(id)) {
        for (const auto& entry : records_) {
            const auto& sibling = entry.second;
            if (sibling.id == id && sibling.base == base && sibling.updated >= now)
                now = std::nextafter(sibling.updated, std::numeric_limits<double>::infinity());
        }
        require(std::isfinite(now));
    }
    Revision r{id, uuid(), base, text, now};
    writeFile(local_ / (r.revision + ".json"), encode(r));
    records_.emplace(r.revision, r);
    if (append || (base.empty() && !heads_.count(id))) {
        auto& visible = identities_[r.revision];
        visible = base.empty() ? id : identities_.at(base);
        heads_[visible] = r.revision;
        if (append) records_.at(base).text.reset();
    } else index();
    return makeNote(r);
}

std::optional<Note> Library::note(string id) const {
    if (id.empty()) return {};
    auto head = heads_.find(identifier(id));
    if (head == heads_.end()) return {};
    return makeNote(records_.at(head->second));
}

std::vector<Note> Library::history(string id, std::size_t limit) const {
    std::vector<Note> result;
    if (id.empty()) return result;
    auto head = heads_.find(identifier(id));
    if (head == heads_.end()) return result;
    for (string key = head->second; !key.empty() && result.size() < limit; key = records_.at(key).base) {
        result.push_back(makeNote(records_.at(key)));
        result.back().id = head->first;
    }
    return result;
}

std::vector<Note> Library::search(const string& query) const {
    auto phrase = lower(query);
    phrase.erase(0, phrase.find_first_not_of(spaces));
    phrase.erase(phrase.find_last_not_of(spaces) + 1);
    const auto related = topics(phrase);
    std::vector<Note> result;
    std::map<string, int> scores;
    for (const auto& head : heads_) {
        Note n = makeNote(records_.at(head.second));
        int score = 0;
        if (phrase.empty()) score = 1;
        else if (lower(n.title).find(phrase) != missing) score = 100;
        else if (lower(n.text).find(phrase) != missing) score = 80;
        else for (const auto& term : related)
            if (std::binary_search(n.tags.begin(), n.tags.end(), term)) ++score;
        if (score) {
            scores[n.revision] = score;
            result.push_back(std::move(n));
        }
    }
    std::sort(result.begin(), result.end(), [&](const Note& a, const Note& b) {
        return std::tie(scores.at(a.revision), a.updated, a.revision) >
               std::tie(scores.at(b.revision), b.updated, b.revision);
    });
    return result;
}

// A record enters the index only after a complete local write. Do independent
// imports and exports even if a different file has not finished downloading.
void Library::exchange(const fs::path& directory, bool remote) {
    std::set<string> seen;
    bool failed = false;
    const auto before = records_.size();
    std::error_code error;
    for (fs::directory_iterator file(directory), end; file != end; file.increment(error)) {
        const auto& path = file->path();
        if (path.extension() != ".json") continue;
        string key;
        try { key = identifier(path.stem().u8string()); }
        catch (const std::runtime_error&) { continue; } // unrelated file
        seen.insert(key);
        if (records_.count(key)) continue;
        try {
            auto bytes = readFile(path);
            auto value = decode(bytes);
            require(value.revision == key);
            if (remote) writeFile(local_ / (key + ".json"), bytes);
            value.text.reset();
            records_.emplace(key, std::move(value));
        } catch (const std::exception&) {
            failed = true;
        }
    }
    if (records_.size() != before) index();
    if (error) throw fs::filesystem_error("Cannot list revisions", directory, error);
    if (remote) {
        for (const auto& entry : records_) {
            if (seen.count(entry.first) || !identities_.count(entry.first)) continue;
            try {
                auto revision = entry.second;
                if (!revision.text) revision.text = readText(revision);
                writeFile(directory / (entry.first + ".json"), encode(revision));
            } catch (const std::exception&) {
                failed = true;
            }
        }
    }
    if (failed) throw std::runtime_error("Some One revisions could not be read or written");
}

void Library::syncNow() {
    exchange(local_, false);
    if (sync_.empty()) return;
    fs::create_directories(sync_);
    exchange(sync_, true);
}
} // namespace one
