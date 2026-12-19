#pragma once

#include <cstddef>
#include <filesystem>
#include <map>
#include <optional>
#include <string>
#include <vector>

// Text is UTF-8. Pass native filesystem paths (wide strings on Windows).
namespace one {
struct Note {
    std::string id, revision, text, title;
    double updated = 0; // Unix seconds
    std::vector<std::string> tags;
};

void validateUTF8(const std::string& text); // throws on malformed input
std::string jsonString(const std::string& value);
std::string readString(const std::string& bytes, std::size_t& pos);
std::string uuid();
std::size_t wordCount(const std::string& text);
std::string title(const std::string& text);
std::string filename(const std::string& text); // includes .txt
void exportText(const std::filesystem::path& path, const std::string& text, bool replace = true);

class Library {
public:
    // Local storage under root/Revisions. sync is the exact optional exchange directory.
    explicit Library(std::filesystem::path root, std::filesystem::path sync = {});
    // Use the returned identity and revision for subsequent saves, including after forks.
    Note save(std::string id, const std::string& text, std::string base = {});
    std::optional<Note> note(std::string id) const;
    std::vector<Note> search(const std::string& query = {}) const;
    std::vector<Note> history(std::string id, std::size_t limit = std::string::npos) const; // newest first, including current
    void syncNow(); // errors throw std::exception, local writes remain available offline

private:
    struct Revision {
        std::string id, revision, base;
        std::optional<std::string> text; // only current tips remain in memory
        double updated;
    };
    using Records = std::map<std::string, Revision>;
    std::filesystem::path local_, sync_;
    Records records_;
    std::map<std::string, std::string> heads_, identities_;
    void index();
    std::string readText(const Revision& r) const;
    Note makeNote(const Revision& r) const;
    static std::string encode(const Revision& r);
    static Revision decode(const std::string& bytes);
    void exchange(const std::filesystem::path& directory, bool remote);
};
} // namespace one
