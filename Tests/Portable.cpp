#include "../Desktop/One.hpp"
#include "../Desktop/Offers.hpp"

#include <algorithm>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <tuple>

namespace fs = std::filesystem;
using namespace std::string_literals;
using one::Library;
using std::string;

static void check(bool valid, const char* message) {
    if (!valid) throw std::runtime_error(message);
}

template<class Action>
static void expectError(Action action) {
    try { action(); } catch (const std::exception&) { return; }
    throw std::runtime_error("Expected failure");
}

static void questions() {
    using one::Question;
    using one::Kind;
    int loads = 0;
    auto source = [&]{ ++loads; return string("MySource.cpp"); };
    auto count = Question{"howmany words in this", "", true}.plan("one two three", source);
    check(count.kind == Kind::Done && count.value == "3 words in the draft.", "Local count");
    Question selected{"word count?", "fox", true};
    check(selected.plan("red fox",source).value == "1 word in the selection.", "Selection count");
    check(selected.plan("red fox",source,"COUNT_ALL").value == "2 words in the draft.", "Whole count");
    Question q{"Explain this", "RedFox", true};
    auto first = q.plan("SecretFox",source);
    check(first.kind == Kind::Route && first.value.find("Fox") == string::npos, "Private routing");
    auto answer = q.plan("SecretFox",source,"QUESTION");
    check(answer.kind == Kind::Answer && !answer.edits() && answer.value.find("SecretFox") != string::npos,
          "Writing question is read only");
    auto edit = q.plan("SecretFox",source,"EDIT");
    auto all = q.plan("SecretFox",source,"EDIT_ALL");
    check(edit.edits() && edit.value.find("RedFox") != string::npos, "Edit selection");
    check(all.edits() && all.kind == Kind::EditAll && all.value.find("RedFox") == string::npos, "Edit all");
    check(q.plan("SecretFox",source,"REPLY Please clarify").value == "Please clarify", "Clarification");
    check(q.plan("SecretFox",source,"unexpected").kind == Kind::Done, "Unknown request");
    check(Question{"Edit","",false}.plan("",source,"EDIT").kind == Kind::Done, "No open draft");
    check(loads == 0, "Text requests excluded source");
    auto app = q.plan("SecretFox",source,"APP");
    check(loads == 1 && app.kind == Kind::Answer && !app.edits() && app.value.find("Fox") == string::npos &&
          app.value.find("MySource.cpp") != string::npos, "App proposal excludes writing");
    const string ok = R"({"event":"result","result":{"status":"SUCCESS","response":"Kiitos!"}})" "\n";
    check(one::answer(ok) == "Kiitos!", "Accept result");
    expectError([&] { one::answer(ok + ok); });
    expectError([] { one::answer(R"({"event":"result","result":{"status":"ERROR","response":"text"}})"); });
}

static void offline(const fs::path& root) {
    const auto path = root / "writer";
    const auto unavailable = root / "unavailable";
    std::ofstream(unavailable) << "unavailable";
    Library writer(path, unavailable);
    auto empty = writer.save({}, "");
    check(empty.revision.empty() && writer.search().empty(), "No empty draft persisted");
    const auto words = "  # Summer flights\nLääkäri ✈️ \"quoted\" \\ slash /\r\n\t\0end"s;
    auto first = writer.save(empty.id, words);
    check(first.title == "Summer flights" && first.id == empty.id, "Heading");
    expectError([&] { writer.syncNow(); });
    check(writer.search("LÄÄKÄRI").size() == 1, "Finnish uppercase");
    check(writer.search("hospital").size() == 1, "Related term");
    check(writer.search("airline").size() == 1, "English stem");
    check(writer.search("unrelated").empty(), "No match");
    expectError([&] { writer.save(first.id, "Lost", one::uuid()); });
    expectError([&] { writer.save(first.id, "\xC0\x80", first.revision); });
    auto clear = writer.save(first.id, "", first.revision);
    check(clear.text.empty() && clear.title == first.title, "Cleared title");
    Library reopened(path);
    auto past = reopened.history(first.id);
    check(past.size() == 2 && past.front().revision == clear.revision &&
          past.back().text == words, "History after close");
    check(reopened.history(first.id, 1).size() == 1, "Limited history");
    auto restored = reopened.save(clear.id, past.back().text, clear.revision);
    check(restored.text == words && reopened.history(clear.id).size() == 3, "Restore");
    check(one::title("First sentence. Second.") == "First sentence.", "First sentence");
    check(one::filename("NUL") == "_NUL.txt", "Reserved name");
    check(one::filename("# A/B?") == "A_B_.txt", "Unsafe characters");
    auto target = root / fs::u8path("Päivä.explicit");
    one::exportText(target, "before", false);
    expectError([&] { one::exportText(target, "do not replace", false); });
    {
        std::ifstream original(target);
        check(string(std::istreambuf_iterator<char>(original), {}) == "before", "Exclusive export");
    }
    expectError([] { one::validateUTF8("\xF4\x90\x80\x80"); });
    one::exportText(target, words);
    std::ifstream file(target, std::ios::binary);
    check(string(std::istreambuf_iterator<char>(file), {}) == words, "Raw export");
}

static void branches(const fs::path& root) {
    auto sync = root / "Revisions";
    Library a(root / "a", sync), b(root / "b", sync);
    const auto first = a.save({}, "Original");
    a.syncNow();
    b.syncNow();
    check(b.note(first.id)->text == "Original", "Initial import");
    const auto left = a.save(first.id, "Left", first.revision);
    const auto right = b.save(first.id, "Right", first.revision);
    const auto next = b.save(first.id, "Third", right.revision);
    b.syncNow();
    a.syncNow();
    b.syncNow();
    const bool leftFirst = std::tie(left.updated, left.revision) < std::tie(right.updated, right.revision);
    const auto branch = leftFirst ? right.revision : left.revision;
    for (auto* library : {&a, &b}) {
        check(library->search().size() == 2, "Two offline edits");
        check(library->note(first.id)->text == (leftFirst ? "Left" : "Third"), "Original identity");
        check(library->note(branch)->text == (leftFirst ? "Third" : "Left"), "Fork identity");
        check(library->history(branch).back().revision == first.revision, "Shared history");
    }
    const auto late = b.save(first.id, "Late", next.revision);
    check(late.id == (leftFirst ? branch : first.id), "Stale window kept its branch");
    const auto nested = a.save(late.id, "Another child", right.revision);
    check(nested.id == nested.revision, "Nested fork");
    a.syncNow();
    b.syncNow();
    a.syncNow();
    Library third(root / "third", sync);
    third.syncNow();
    check(third.search().size() == 3, "All forks after replay");
    check(third.history(late.id).size() == 4 && third.note(nested.id)->text == "Another child", "Nested replay");
}

static void exchange(const fs::path& root) {
    auto sync = root / "Incoming";
    fs::create_directory(sync);
    Library reader(root / "reader", sync);
    const string id = one::uuid();
    const string parent = one::uuid();
    const string winner = "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA";
    const string other = "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB";
    auto put = [&](const string& rev, const string& base, const string& text) {
        std::ofstream(sync / (rev + ".json")) << "{ \"updated\": 1.7512e9, \"text\": \"" << text
            << "\", \"base\":" << (base.empty() ? "null" : "\"" + base + "\"")
            << ", \"revision\":\"" << rev << "\", \"id\":\"" << id << "\" }\n";
    };
    put(other, parent, "Second");
    reader.syncNow();
    check(reader.search().empty(), "Missing parent");
    put(parent, "", "Parent");
    reader.syncNow();
    check(reader.note(id)->text == "Second", "Late parent");
    put(winner, parent, R"(\ud83c\udf31\n\u00e4\/\t)");
    put(one::uuid(), parent, R"(\udc00)");
    const auto own = reader.save({}, "Still writing");
    expectError([&] { reader.syncNow(); });
    check(reader.note(id)->text == "🌱\nä/\t", "Tie by revision, surrogate pair");
    check(reader.note(other)->text == "Second", "Late winning sibling");
    check(fs::exists(sync / (own.revision + ".json")), "Valid export despite bad peer");
    check(Library(root / "reader").search().size() == 3, "Malformed file excluded");
}

int main(int argc, char** argv) {
    try {
        check(argc == 2, "Pass a scratch directory");
        auto root = fs::u8path(argv[1]) / one::uuid();
        fs::create_directories(root);
        questions();
        offline(root);
        branches(root);
        exchange(root);
        std::cout << "Portable assistant, library, export, offline fork and exchange tests passed\n";
    } catch (const std::exception& e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
