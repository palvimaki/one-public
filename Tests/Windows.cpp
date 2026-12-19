// Native smoke checks. Exercise the production Win32 helpers in this translation
// unit without opening the editor, accessing a real profile or starting a service.
#include "../Desktop/Windows.cpp"
#include <iostream>

namespace {
void require(bool ok, const char* message) {
    if (!ok) throw std::runtime_error(message);
}

template<class Action>
void rejects(Action action, const string& expected = {}) {
    try { action(); }
    catch (const std::exception& e) {
        require(string(e.what()).find(expected) != string::npos, "Wrong rejection");
        return;
    }
    throw std::runtime_error("Expected rejection");
}

void setting(const wchar_t* name, const wchar_t* value) {
    require(SetEnvironmentVariableW(name, value) != 0, "Test environment setup failed");
}

string message() {
    return one::streamMessage("Synthetic input\n\"ä\" & | " + string(131072, 'z'));
}

// Only this test executable is ever launched. Its output exceeds a pipe buffer.
int fixture(int argc) {
    if (argc != 1) return 2;
    std::cout << "{\"event\":\"progress\",\"data\":\"" << string(131072, 'x') << "\"}\n" << std::flush;
    string line;
    if (!std::getline(std::cin, line) || line + "\n" != message() || std::cin.peek() != EOF) return 3;
    std::cout << R"({"event":"result","result":{"status":"SUCCESS","response":"ok"}})" << '\n';
    return 0;
}

void smoke() {
    for (auto key : {L"ONE_PUBLIC_ASSISTANT", L"ONE_PUBLIC_SOURCE", L"ONE_PUBLIC_SYNC_DIR", L"ONE_PUBLIC_GLOBAL_SHORTCUT"})
        setting(key, L"");
    require(!globalShortcutEnabled() && configured(L"ONE_PUBLIC_SYNC_DIR").empty() &&
            tools::sources().empty(), "Unexpected external access");
    rejects(tools::executable);
    setting(L"ONE_PUBLIC_GLOBAL_SHORTCUT", L"10");
    require(!globalShortcutEnabled(), "Shortcut requires exactly 1");
    setting(L"ONE_PUBLIC_GLOBAL_SHORTCUT", L"1");
    require(globalShortcutEnabled(), "Shortcut opt-in failed");
    setting(L"ONE_PUBLIC_SYNC_DIR", L"relative");
    rejects([] { configured(L"ONE_PUBLIC_SYNC_DIR"); });
    setting(L"ONE_PUBLIC_ASSISTANT", L"relative.exe");
    rejects(tools::executable);

    require(normalize(wide("A\r\nB\nC\rÄ"), L'\r') == L"A\rB\rC\rÄ", "Newlines");
    rejects([] { wide("\xC0\x80"); });
    rejects([] { normalize(wstring(1, L'\0'), L'\n'); });
    rejects([] { bytes(wstring(1, wchar_t(0xd800))); });

    tools::WorkingFolder dir;
    auto file = dir.path / L"test ä.txt";
    one::exportText(file, "first", false);
    rejects([&] { one::exportText(file, "second", false); });
    require(readText(file) == L"first", "Exclusive export replaced existing text");
    one::exportText(file, "\xEF\xBB\xBF" "ä\r\nb", true);
    require(readText(file) == L"ä\rb", "Text import");
    fs::remove(file);

    auto desktop = dir.path / L"Desktop";
    fs::create_directory(desktop);
    setting(L"ONE_PUBLIC_SOURCE", dir.path.c_str());
    rejects(tools::sources);
    for (auto name : {"Windows.cpp", "WindowsTools.hpp", "Windows.rc", "One.cpp", "One.hpp", "Offers.hpp"})
        one::exportText(desktop / name, "synthetic", false);
    one::exportText(desktop / "unlisted.txt", "excluded", false);
    auto context = tools::sources();
    require(context.find("synthetic") != string::npos && context.find("excluded") == string::npos,
            "Unexpected source context");
    for (auto name : {"Windows.cpp", "WindowsTools.hpp", "Windows.rc", "One.cpp", "One.hpp", "Offers.hpp", "unlisted.txt"})
        fs::remove(desktop / name);
    fs::remove(desktop);
    auto count = one::Question{"word count", "two words", true}.plan("a b c", tools::sources);
    require(count.kind == one::Kind::Done && count.value.rfind("2 words", 0) == 0, "Local count");

    // Check stale edits even when the new document happens to contain identical text.
    Window owner;
    owner.page = Page::Write;
    Panel panel;
    panel.owner = &owner;
    panel.editable = true;
    ++owner.generation;
    rejects([&] { panel.apply(); }, "draft changed");

    wchar_t self[32768]{};
    DWORD n = GetModuleFileNameW(nullptr, self, 32768);
    require(n && n < 32768, "Cannot find test executable");
    setting(L"ONE_PUBLIC_ASSISTANT", (wstring(self) + L" --flag").c_str());
    rejects(tools::executable);
    setting(L"ONE_PUBLIC_ASSISTANT", self);
    auto exe = tools::executable();
    require(exe == self, "Unexpected helper");
    setting(L"ONE_PUBLIC_TEST_CHILD", L"1");
    auto stop = std::make_shared<std::atomic_bool>(true);
    rejects([&] { tools::run(exe, message(), stop); });
    *stop = false;
    require(tools::run(exe, message(), stop) == "ok", "Helper round trip");
}
}

int wmain(int argc, wchar_t**) {
    try {
        if (GetEnvironmentVariableW(L"ONE_PUBLIC_TEST_CHILD", nullptr, 0)) return fixture(argc);
        smoke();
        std::cout << "Windows checks passed.\n";
        return 0;
    } catch (const std::exception& e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
