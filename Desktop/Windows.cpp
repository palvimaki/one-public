// One Public for Windows. Build with build-windows.cmd in a Developer Command Prompt.
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <commctrl.h>
#include <commdlg.h>
#include <richedit.h>
#include <shellapi.h>
#include <shlobj.h>
#include <uiautomation.h>
#include <wrl/client.h>
#include "One.hpp"
#include "Offers.hpp"
#include <atomic>
#include <algorithm>
#include <chrono>
#include <cwctype>
#include <ctime>
#include <fstream>
#include <future>
#include <memory>
#include <stdexcept>
#include <thread>
#include <type_traits>

namespace {
namespace fs = std::filesystem;
using std::wstring;
using std::string;
constexpr wchar_t windowClass[] = L"OnePublic.Editor";
constexpr COLORREF paper = RGB(26, 27, 29), ink = RGB(242, 235, 219),
    quiet = RGB(172, 171, 165), dim = RGB(88, 89, 87), raised = RGB(47, 49, 51),
    accent = RGB(235, 193, 139);
constexpr int limit = 16 * 1024 * 1024;
enum Control { New = 101, Load, Import, Export, History, Share, Ridge, Minimize, Close, Search, List, Editor };
enum Timer { Save = 1, Refresh, Fade, Sync };
enum class Page { Start, Write, Find, Versions };

wstring wide(const string& s) {
    if (s.empty()) return {};
    int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s.data(), int(s.size()), nullptr, 0);
    if (!n) throw std::runtime_error("Expected UTF-8 plain text.");
    wstring out(n, 0);
    MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s.data(), int(s.size()), out.data(), n);
    return out;
}

string bytes(const wstring& s) {
    if (s.empty()) return {};
    int n = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, s.data(), int(s.size()), nullptr, 0, nullptr, nullptr);
    if (!n) throw std::runtime_error("Incomplete text. Try typing the character again.");
    string out(n, 0);
    WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, s.data(), int(s.size()), out.data(), n, nullptr, nullptr);
    return out;
}

// Rich Edit uses a single CR per paragraph. Its offsets are in UTF-16 code units.
wstring normalize(wstring s, wchar_t newline) {
    if (s.size() > limit || s.find(L'\0') != wstring::npos)
        throw std::runtime_error("Open plain text with up to 16 million characters.");
    size_t dst = 0;
    for (size_t i = 0; i < s.size(); ++i) {
        wchar_t c = s[i];
        if (c == L'\r' && i + 1 < s.size() && s[i + 1] == L'\n') ++i;
        s[dst++] = (c == L'\r' || c == L'\n') ? newline : c;
    }
    s.resize(dst);
    return s;
}

wstring readText(const fs::path& path) {
    std::ifstream in(path, std::ios::binary | std::ios::ate);
    auto size = in.tellg();
    if (size < 0 || size > limit * 4) throw std::runtime_error("File unavailable or too large.");
    string s(static_cast<size_t>(size), 0);
    in.seekg(0);
    if (!in.read(s.data(), size)) throw std::runtime_error("Unable to read the entire file.");
    if (s.compare(0, 3, "\xEF\xBB\xBF") == 0) s.erase(0, 3);
    return normalize(wide(s), L'\r');
}

wstring richText(HWND edit) {
    GETTEXTLENGTHEX length{GTL_PRECISE | GTL_NUMCHARS, 1200};
    LRESULT n = SendMessageW(edit, EM_GETTEXTLENGTHEX, WPARAM(&length), 0);
    if (n < 0 || n > limit) throw std::runtime_error("Cannot read the editor.");
    wstring s(n + 1, 0);
    GETTEXTEX get{DWORD(s.size() * sizeof(wchar_t)), GT_DEFAULT, 1200, nullptr, nullptr};
    if (SendMessageW(edit, EM_GETTEXTEX, WPARAM(&get), LPARAM(s.data())) != n)
        throw std::runtime_error("Cannot read the entire draft.");
    s.resize(n);
    return s;
}

fs::path location(REFKNOWNFOLDERID folder) {
    PWSTR p = nullptr;
    if (FAILED(SHGetKnownFolderPath(folder, 0, nullptr, &p)))
        throw std::runtime_error("Windows could not locate your folder.");
    fs::path path(p);
    CoTaskMemFree(p);
    return path;
}

fs::path configured(const wchar_t* name) {
    wchar_t buffer[32768]{};
    DWORD n = GetEnvironmentVariableW(name, buffer, 32768);
    if (!n) return {};
    if (n >= 32768 || !fs::path(buffer).is_absolute())
        throw std::runtime_error("Use an absolute path for " + bytes(name) + ".");
    return buffer;
}

bool globalShortcutEnabled() {
    wchar_t value[2]{};
    return GetEnvironmentVariableW(L"ONE_PUBLIC_GLOBAL_SHORTCUT", value, 2) == 1 && value[0] == L'1';
}

// Read the selection through Windows accessibility. Never issue Copy, send keys,
// or read a password field. Providers are allowed to withhold their selection.
wstring selection(HWND foreground) {
    using Microsoft::WRL::ComPtr;
    ComPtr<IUIAutomation> client;
    ComPtr<IUIAutomationElement> element;
    ComPtr<IUIAutomationTextPattern> pattern;
    ComPtr<IUIAutomationTextRangeArray> ranges;
    ComPtr<IUIAutomationTextRange> range;
    BOOL secret = TRUE;
    if (!foreground || GetForegroundWindow() != foreground ||
        FAILED(CoCreateInstance(__uuidof(CUIAutomation), nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&client))) ||
        FAILED(client->GetFocusedElement(&element)) || !element ||
        FAILED(element->get_CurrentIsPassword(&secret)) || secret ||
        FAILED(element->GetCurrentPatternAs(UIA_TextPatternId, IID_PPV_ARGS(&pattern))) || !pattern ||
        FAILED(pattern->GetSelection(&ranges)) || !ranges ||
        FAILED(ranges->GetElement(0, &range)) || !range) return {};
    BSTR content = nullptr;
    if (GetForegroundWindow() != foreground ||
        FAILED(range->GetText(limit + 1, &content)) || !content) return {};
    wstring result(content, SysStringLen(content));
    SysFreeString(content);
    return GetForegroundWindow() == foreground ? result : wstring{};
}

void errorBox(HWND owner, const std::exception& e) {
    wstring reason = L"One Public could not complete this action.";
    try { reason = wide(e.what()); } catch (...) {}
    MessageBoxW(owner, reason.c_str(), L"One Public", MB_OK | MB_ICONWARNING);
}

void fill(HDC dc, RECT r, COLORREF color) {
    SetDCBrushColor(dc, color);
    FillRect(dc, &r, HBRUSH(GetStockObject(DC_BRUSH)));
}

void label(HDC dc, RECT r, HFONT font, COLORREF color, const wstring& s, UINT align = DT_LEFT) {
    auto before = SelectObject(dc, font);
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, color);
    DrawTextW(dc, s.c_str(), -1, &r, DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS | DT_NOPREFIX | align);
    SelectObject(dc, before);
}

wstring date(double seconds, bool time) {
    // The Windows calendar supports Unix timestamps through the year 3000.
    if (!(seconds >= 0 && seconds < 32535216000.0)) return L"Unknown date";
    std::time_t value = static_cast<std::time_t>(seconds);
    std::tm local{};
    wchar_t s[64]{};
    if (localtime_s(&local, &value) == 0)
        std::wcsftime(s, 64, time ? L"%H:%M:%S" : L"%a, %d %b %Y", &local);
    return s;
}

std::unique_ptr<one::Library> library;
HBRUSH background;
bool onlineFolder, syncError, bindingFailed;
void sync() {
    try { library->syncNow(); syncError = false; }
    catch (const std::exception&) { syncError = true; }
}

struct Panel;
HICON ridgeIcon{};
struct Window {
    std::unique_ptr<Panel> panel;
    unsigned long long generation{};
    void toolsPanel(int mode);
    HWND hwnd{}, edit{}, query{}, list{};
    HFONT body{}, ui{}, heading{};
    UINT dpi = 96;
    Page page = Page::Start;
    one::Note current;
    std::vector<one::Note> notes;
    bool dirty{}, updating{}, saveError{}, branched{};
    int opacity = 100;
    int clicks{};
    POINT last{};
    DWORD clickTime{};

    int px(int n) const { return MulDiv(n, dpi, 96); }
    HWND child(int id) const { return GetDlgItem(hwnd, id); }
    int margin(int width) const { return std::max(px(26), (width - px(716)) / 2); }
    bool browsing() const { return page == Page::Find || page == Page::Versions; }
    void fonts() {
        HFONT oldBody = body, oldUI = ui;
        if (heading) DeleteObject(heading);
        auto font = [&](int size, int weight, LPCWSTR face) {
            return CreateFontW(-px(size), 0, 0, 0, weight, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, face);
        };
        ui = font(15, FW_NORMAL, L"Segoe UI");
        body = font(22, FW_NORMAL, L"Georgia");
        heading = font(39, FW_NORMAL, L"Georgia");
        SendMessageW(query, WM_SETFONT, WPARAM(ui), TRUE);
        SendMessageW(edit, WM_SETFONT, WPARAM(body), TRUE);
        CHARFORMAT2W f{};
        f.cbSize = sizeof(f);
        f.dwMask = CFM_COLOR;
        f.crTextColor = ink;
        SendMessageW(edit, EM_SETCHARFORMAT, SCF_DEFAULT, LPARAM(&f));
        SendMessageW(edit, EM_SETCHARFORMAT, SCF_ALL, LPARAM(&f));
        SendMessageW(list, LB_SETITEMHEIGHT, 0, px(66));
        if (oldBody) DeleteObject(oldBody);
        if (oldUI) DeleteObject(oldUI);
    }

    void create();
    void layout();
    void paint();
    void draw(DRAWITEMSTRUCT& row);
    void show(Page next);
    void refresh();
    void choose();
    void write(one::Note note = {}, const wstring& seed = {});
    bool save(bool report = true);
    void insert(const std::vector<fs::path>& paths);
    void files(bool exporting);
    void action(int id);
    void fade(int value);
    LRESULT message(UINT msg, WPARAM w, LPARAM l);
    static LRESULT CALLBACK proc(HWND window, UINT msg, WPARAM w, LPARAM l);
    static LRESULT CALLBACK editor(HWND window, UINT msg, WPARAM w, LPARAM l, UINT_PTR, DWORD_PTR data);
};

#include "WindowsTools.hpp"

Window windows[2];
void fresh(const wstring& seed = {}, bool second = false);

void Window::create() {
    dpi = GetDpiForWindow(hwnd);
    auto add = [&](LPCWSTR type, int id, DWORD style, LPCWSTR name = L"") {
        HWND h = CreateWindowExW(0, type, name, WS_CHILD | WS_TABSTOP | style, 0, 0, 0, 0,
            hwnd, HMENU(INT_PTR(id)), GetModuleHandleW(nullptr), nullptr);
        if (!h) throw std::runtime_error("Windows could not open the editor.");
        return h;
    };
    add(L"BUTTON", New, BS_OWNERDRAW, L"New");
    add(L"BUTTON", Load, BS_OWNERDRAW, L"Load");
    add(L"BUTTON", Import, BS_OWNERDRAW, L"Import");
    add(L"BUTTON", Export, BS_OWNERDRAW, L"Export");
    add(L"BUTTON", History, BS_OWNERDRAW, L"History");
    add(L"BUTTON", Share, BS_OWNERDRAW, L"Share");
    add(L"BUTTON", Ridge, BS_OWNERDRAW, L"Ask");
    add(L"BUTTON", Minimize, BS_OWNERDRAW, L"Minimize");
    add(L"BUTTON", Close, BS_OWNERDRAW, L"Close");
    query = add(L"EDIT", Search, ES_AUTOHSCROLL);
    SendMessageW(query, EM_SETLIMITTEXT, 1024, 0);
    list = add(L"LISTBOX", List, WS_VSCROLL | LBS_NOINTEGRALHEIGHT | LBS_NOTIFY | LBS_OWNERDRAWFIXED);
    edit = add(MSFTEDIT_CLASS, Editor, ES_MULTILINE | ES_AUTOVSCROLL | ES_WANTRETURN | ES_NOHIDESEL);
    if (SendMessageW(edit, EM_SETTEXTMODE, TM_PLAINTEXT | TM_MULTILEVELUNDO | TM_MULTICODEPAGE, 0))
        throw std::runtime_error("Windows could not start a plain text editor.");
    SendMessageW(edit, EM_EXLIMITTEXT, 0, limit);
    SendMessageW(edit, EM_SETBKGNDCOLOR, 0, paper);
    SendMessageW(edit, EM_SETEVENTMASK, 0, ENM_CHANGE);
    if (!SetWindowSubclass(edit, editor, 1, DWORD_PTR(this)))
        throw std::runtime_error("Windows could not set up editor input.");
    DragAcceptFiles(hwnd, TRUE);
    DragAcceptFiles(edit, TRUE);
    fonts();
    show(Page::Start);
}

void Window::layout() {
    if (!edit || IsIconic(hwnd)) return;
    RECT rect{};
    GetClientRect(hwnd, &rect);
    int w = rect.right, h = rect.bottom, x = margin(w), width = w - x * 2;
    auto place = [&](int id, bool visible, int left, int top, int cw, int ch) {
        HWND c = child(id);
        if (visible) MoveWindow(c, left, top, cw, ch, TRUE);
        ShowWindow(c, visible ? SW_SHOWNA : SW_HIDE);
    };
    bool start = page == Page::Start, writing = page == Page::Write;
    int column = std::min(px(73), (w - px(136)) / 6);
    for (int id = New; id <= Share; ++id) {
        bool visible = id <= Import || writing;
        int left = start ? w / 2 + px((id - New) * 102 - 151) : px(8) + (id - New) * column;
        place(id, visible, left, start ? h / 2 : px(10), (start ? px(98) : column), px(start ? 44 : 36));
    }
    place(Ridge, true, w - px(126), px(10), px(40), px(36));
    place(Minimize, true, w - px(82), px(10), px(34), px(36));
    place(Close, true, w - px(48), px(10), px(34), px(36));
    place(Search, page == Page::Find, x, px(91), width, px(28));
    int top = page == Page::Find ? px(136) : px(100);
    place(List, browsing(), x, top, width, h - top - px(48));
    place(Editor, writing, x, px(77), width, h - px(135));
    InvalidateRect(hwnd, nullptr, TRUE);
}

void Window::paint() {
    PAINTSTRUCT ps{};
    HDC dc = BeginPaint(hwnd, &ps);
    RECT r{};
    GetClientRect(hwnd, &r);
    int w = r.right, h = r.bottom, x = margin(w);
    fill(dc, r, paper);
    if (page == Page::Start) {
        label(dc, {0, h/2-px(97), w, h/2-px(35)}, heading, ink, L"One Public", DT_CENTER);
        label(dc, {0, h/2+px(65), w, h/2+px(100)}, ui, quiet, L"Drop a text file here", DT_CENTER);
    } else if (browsing()) {
        label(dc, {x, px(54), w-x, px(85)}, ui, quiet,
            page == Page::Find ? L"Search all notes" : L"History     Choose a version to restore");
        if (page == Page::Find) fill(dc, {x, px(122), w-x, px(123)}, dim);
    }
    wstring status;
    if (saveError) status = L"Could not save. Press Ctrl+S to retry.";
    else if (branched) status = L"Concurrent edits kept in a separate note.";
    else if (syncError) status = L"Sync unavailable. Your changes stay on this PC.";
    else if (page == Page::Start && bindingFailed) status = L"Global Ctrl+B is in use. Use Ctrl+N in One Public.";
    else if (page == Page::Find && notes.empty()) status = L"No matches. Try searching by topic or title.";
    else if (page == Page::Versions && notes.empty()) status = L"No saved versions yet.";
    else if (page == Page::Find && GetWindowTextLengthW(query) == 0) status = L"Recent notes from the last 30 days. Search to see older notes.";
    else if (page == Page::Start) status = onlineFolder ? L"Folder sync on" : L"Only on this PC";
    label(dc, {x, h-px(44), w-x, h-px(6)}, ui, saveError || syncError ? accent : quiet, status, DT_CENTER);
    EndPaint(hwnd, &ps);
}

void Window::draw(DRAWITEMSTRUCT& row) {
    RECT r = row.rcItem;
    HDC dc = row.hDC;
    bool chosen = (row.itemState & ODS_SELECTED) != 0;
    fill(dc, r, chosen ? raised : paper);
    if (row.CtlID == List) {
        if (row.itemID >= notes.size()) return;
        auto& note = notes[row.itemID];
        auto day = date(note.updated, false);
        r.left += px(10);
        r.right -= px(10);
        RECT line = r;
        line.bottom = line.top + px(26);
        if (!row.itemID || day != date(notes[row.itemID - 1].updated, false))
            label(dc, line, ui, accent, day);
        label(dc, line, ui, quiet, date(note.updated, true), DT_RIGHT);
        r.top = line.bottom;
        label(dc, r, body, ink, wide(note.title));
    } else {
        wchar_t name[24]{};
        GetWindowTextW(row.hwndItem, name, 24);
        wstring s = row.CtlID == Close ? L"\u00d7" : row.CtlID == Minimize ? L"\u2212" : name;
        COLORREF color = page == Page::Start && row.CtlID == New ? accent : ink;
        if (opacity < 100 && !chosen) {
            auto tint = [&](int from, int to) { return from + (to - from) * opacity / 100; };
            color = RGB(tint(GetRValue(paper), GetRValue(ink)), tint(GetGValue(paper), GetGValue(ink)),
                tint(GetBValue(paper), GetBValue(ink)));
        }
        if (row.CtlID == Ridge && ridgeIcon)
            DrawIconEx(dc, r.left + px(5), r.top + px(3), ridgeIcon, px(30), px(30), 0, nullptr, DI_NORMAL);
        else label(dc, r, ui, color, s, DT_CENTER);
        if (row.itemState & ODS_FOCUS) DrawFocusRect(dc, &r);
    }
}

void Window::fade(int value) {
    if (value == 100) KillTimer(hwnd, Fade);
    if (value == opacity) return;
    opacity = value;
    for (int i = New; i <= Close; ++i) InvalidateRect(child(i), nullptr, FALSE);
}

void Window::show(Page next) {
    KillTimer(hwnd, Refresh);
    ++generation;
    page = next;
    fade(100);
    if (page == Page::Find) SetWindowTextW(query, L"");
    layout();
    if (browsing()) refresh();
    else {
        SendMessageW(list, LB_RESETCONTENT, 0, 0);
        notes.clear();
    }
    SetFocus(page == Page::Write ? edit : page == Page::Find ? query :
        page == Page::Versions ? list : child(New));
}

void Window::refresh() {
    KillTimer(hwnd, Refresh);
    if (!browsing()) return;
    wchar_t search[1025]{};
    GetWindowTextW(query, search, 1025);
    notes = page == Page::Find ? library->search(bytes(search)) : library->history(current.id);
    if (page == Page::Find && !search[0]) {
        double cutoff = double(std::time(nullptr)) - 30 * 86400;
        notes.erase(std::remove_if(notes.begin(), notes.end(),
            [=](const auto& n) { return n.updated < cutoff; }), notes.end());
    }
    SendMessageW(list, WM_SETREDRAW, FALSE, 0);
    SendMessageW(list, LB_RESETCONTENT, 0, 0);
    for (size_t i = 0; i < notes.size(); ++i) SendMessageW(list, LB_ADDSTRING, 0, LPARAM(i));
    SendMessageW(list, LB_SETCURSEL, 0, 0);
    SendMessageW(list, WM_SETREDRAW, TRUE, 0);
    InvalidateRect(list, nullptr, TRUE);
    InvalidateRect(hwnd, nullptr, TRUE);
}

void Window::choose() {
    if (!browsing()) return;
    if (GetFocus() == query) refresh();
    auto i = size_t(SendMessageW(list, LB_GETCURSEL, 0, 0));
    if (i >= notes.size()) return;
    if (page == Page::Find) return write(notes[i]);
    auto restored = normalize(wide(notes[i].text), L'\r');
    show(Page::Write);
    if (restored == richText(edit)) return;
    SendMessageW(edit, EM_SETSEL, 0, -1);
    SendMessageW(edit, EM_REPLACESEL, TRUE, LPARAM(restored.c_str()));
    save();
}

void Window::write(one::Note note, const wstring& seed) {
    auto content = normalize(note.revision.empty() ? seed : wide(note.text), L'\r');
    if (!save()) return;
    // Rebuild a bounded native undo stack. Every older revision stays in History.
    std::vector<wstring> undo;
    if (!note.revision.empty()) {
        auto versions = library->history(note.id, 80);
        size_t used = content.size();
        if (!versions.empty() && versions.front().revision == note.revision) {
            for (size_t i = 1; i < versions.size() && i < 80; ++i) {
                if ((used += versions[i].text.size()) > limit) break;
                undo.push_back(normalize(wide(versions[i].text), L'\r'));
            }
        }
    }
    updating = true;
    SendMessageW(edit, WM_SETREDRAW, FALSE, 0);
    // WM_SETTEXT treats some plain text beginning with an RTF signature as formatting.
    auto replace = [&](const wstring& text, bool remember) {
        SendMessageW(edit, EM_SETSEL, 0, -1);
        SendMessageW(edit, EM_REPLACESEL, remember, LPARAM(text.c_str()));
        SendMessageW(edit, EM_STOPGROUPTYPING, 0, 0);
    };
    SendMessageW(edit, EM_EMPTYUNDOBUFFER, 0, 0);
    bool remember = false;
    for (auto it = undo.rbegin(); it != undo.rend(); ++it) {
        replace(*it, remember);
        remember = true;
    }
    replace(content, remember);
    SendMessageW(edit, WM_SETREDRAW, TRUE, 0);
    InvalidateRect(edit, nullptr, TRUE);
    SendMessageW(edit, EM_SETSEL, 0, 0);
    SendMessageW(edit, EM_SCROLLCARET, 0, 0);
    updating = false;
    current = std::move(note);
    clicks = 0;
    branched = saveError = false;
    dirty = !seed.empty();
    show(Page::Write);
    if (dirty) save();
}

bool Window::save(bool report) {
    KillTimer(hwnd, Save);
    if (!dirty) return true;
    try {
        auto updated = library->save(current.id, bytes(normalize(richText(edit), L'\n')), current.revision);
        if (!current.revision.empty() && current.id != updated.id) branched = true;
        current = std::move(updated);
        dirty = saveError = false;
        InvalidateRect(hwnd, nullptr, TRUE);
        return true;
    } catch (const std::exception& e) {
        saveError = true;
        InvalidateRect(hwnd, nullptr, TRUE);
        if (report) errorBox(hwnd, e);
        return false;
    }
}

void Window::insert(const std::vector<fs::path>& paths) {
    wstring content;
    for (const auto& path : paths) {
        if (!content.empty()) content += L"\r\r";
        content += readText(path);
        if (content.size() > limit) throw std::runtime_error("Files too large to import together.");
    }
    if (page != Page::Write) return write({}, content);
    CHARRANGE range{};
    SendMessageW(edit, EM_EXGETSEL, 0, LPARAM(&range));
    if (richText(edit).size() + content.size() > limit + size_t(range.cpMax - range.cpMin))
        throw std::runtime_error("Too much text to add to this draft.");
    SetFocus(edit);
    if (!content.empty() && save()) SendMessageW(edit, EM_REPLACESEL, TRUE, LPARAM(content.c_str()));
}

void Window::files(bool exporting) {
    if (!save()) return;
    std::vector<wchar_t> path(65536);
    OPENFILENAMEW dialog{};
    dialog.lStructSize = sizeof(dialog);
    dialog.hwndOwner = hwnd;
    dialog.lpstrFile = path.data();
    dialog.nMaxFile = DWORD(path.size());
    auto documents = location(FOLDERID_Documents);
    dialog.lpstrInitialDir = documents.c_str();
    dialog.Flags = OFN_EXPLORER | OFN_NOCHANGEDIR | OFN_PATHMUSTEXIST;
    if (exporting) {
        auto name = wide(one::filename(current.text));
        std::copy(name.begin(), name.end(), path.begin());
        dialog.lpstrFilter = L"Text (*.txt)\0*.txt\0All files\0*.*\0";
        dialog.Flags |= OFN_OVERWRITEPROMPT;
        if (GetSaveFileNameW(&dialog)) one::exportText(path.data(), current.text);
    } else {
        dialog.lpstrFilter = L"Plain text\0*.txt;*.md;*.csv;*.log\0All files\0*.*\0";
        dialog.Flags |= OFN_ALLOWMULTISELECT | OFN_FILEMUSTEXIST;
        if (GetOpenFileNameW(&dialog)) {
            std::vector<fs::path> paths;
            fs::path first(path.data());
            for (auto p = path.data() + first.native().size() + 1; *p; p += wcslen(p) + 1)
                paths.push_back(first / p);
            if (paths.empty()) paths.push_back(first);
            insert(paths);
        }
    }
    if (CommDlgExtendedError()) throw std::runtime_error("Cannot open this file selection.");
}

void Window::action(int id) {
    switch (id) {
    case New: fresh(); break;
    case Load:
        if (save()) {
            sync();
            show(Page::Find);
            current = {};
            branched = false;
            SetWindowTextW(edit, L"");
            SendMessageW(edit, EM_EMPTYUNDOBUFFER, 0, 0);
        }
        break;
    case History: if (page == Page::Write && save()) show(Page::Versions); break;
    case Import: files(false); break;
    case Export: if (page == Page::Write) files(true); break;
    case Share: case Ridge: toolsPanel(id); break;
    case Minimize: ShowWindow(hwnd, SW_MINIMIZE); break;
    case Close: SendMessageW(hwnd, WM_CLOSE, 0, 0); break;
    }
}

LRESULT CALLBACK Window::editor(HWND window, UINT msg, WPARAM w, LPARAM l, UINT_PTR, DWORD_PTR data) {
    auto& self = *reinterpret_cast<Window*>(data);
    try {
        if (msg == WM_DROPFILES) return SendMessageW(self.hwnd, msg, w, l);
        if (msg == WM_MOUSEMOVE) self.fade(100);
        if (msg == WM_KEYDOWN) self.clicks = 0;
        // A rapid type-and-clear must still leave a recoverable first version.
        if (self.dirty && self.current.revision.empty() &&
            (msg == WM_UNDO || msg == EM_UNDO || msg == WM_CUT || msg == WM_CLEAR || msg == WM_PASTE ||
            (msg == WM_KEYDOWN && (w == VK_BACK || w == VK_DELETE ||
                ((GetKeyState(VK_CONTROL) & 0x8000) && (w == 'X' || w == 'Z')))))) {
            if (!self.save()) return 0;
        }
        if ((msg == WM_LBUTTONDOWN || msg == WM_LBUTTONDBLCLK) && !(w & (MK_SHIFT | MK_CONTROL))) {
            DWORD now = GetMessageTime();
            POINT point{short(LOWORD(l)), short(HIWORD(l))};
            if (now - self.clickTime > GetDoubleClickTime() || self.clicks >= 5 ||
                abs(point.x - self.last.x) > GetSystemMetrics(SM_CXDOUBLECLK) / 2 ||
                abs(point.y - self.last.y) > GetSystemMetrics(SM_CYDOUBLECLK) / 2) self.clicks = 0;
            self.clickTime = now;
            self.last = point;
            if (++self.clicks == 1) return DefSubclassProc(window, WM_LBUTTONDOWN, w, l);
            SetFocus(window);
            auto text = richText(window);
            LONG n = LONG(text.size());
            POINTL pt{point.x, point.y};
            LONG pos = std::clamp(LONG(SendMessageW(window, EM_CHARFROMPOS, 0, LPARAM(&pt))), 0L, n);
            LONG begin = 0, end = n;
            if (self.clicks == 2) {
                // Use the system word rules, including non-Latin scripts.
                DefSubclassProc(window, WM_LBUTTONDBLCLK, w, l);
                CHARRANGE range{};
                SendMessageW(window, EM_EXGETSEL, 0, LPARAM(&range));
                begin = range.cpMin;
                end = std::min(n, range.cpMax);
                while (end > begin && iswspace(text[end-1])) --end;
            } else if (self.clicks == 3) {
                LONG line = LONG(SendMessageW(window, EM_EXLINEFROMCHAR, 0, pos));
                begin = LONG(SendMessageW(window, EM_LINEINDEX, line, 0));
                end = std::min(n, begin + LONG(SendMessageW(window, EM_LINELENGTH, pos, 0)));
            } else if (self.clicks == 4) {
                begin = end = pos;
                while (begin > 0 && text[begin-1] != L'\r') --begin;
                while (end < n && text[end] != L'\r') ++end;
            }
            SendMessageW(window, EM_SETSEL, begin, end);
            if (end > begin) SendMessageW(window, WM_COPY, 0, 0);
            return 0;
        }
    } catch (const std::exception& e) { errorBox(self.hwnd, e); return 0; }
    return DefSubclassProc(window, msg, w, l);
}

LRESULT Window::message(UINT msg, WPARAM w, LPARAM l) {
    switch (msg) {
    case WM_CREATE:
        create();
        SetTimer(hwnd, Sync, 30000, nullptr);
        return 0;
    case WM_GETMINMAXINFO:
        reinterpret_cast<MINMAXINFO*>(l)->ptMinTrackSize = {px(550), px(320)};
        return 0;
    case WM_NCCALCSIZE:
        if (w) return 0;
        break;
    case WM_NCHITTEST: {
        POINT p{short(LOWORD(l)), short(HIWORD(l))};
        ScreenToClient(hwnd, &p);
        RECT r{};
        GetClientRect(hwnd, &r);
        if (!IsZoomed(hwnd)) {
            int edge = px(7);
            bool left = p.x < edge, right = p.x >= r.right-edge;
            if (p.y < edge) return left ? HTTOPLEFT : right ? HTTOPRIGHT : HTTOP;
            if (p.y >= r.bottom-edge) return left ? HTBOTTOMLEFT : right ? HTBOTTOMRIGHT : HTBOTTOM;
            if (left || right) return left ? HTLEFT : HTRIGHT;
        }
        bool blank = ChildWindowFromPointEx(hwnd, p, CWP_SKIPINVISIBLE) == hwnd;
        return blank && p.y < px(60) ? HTCAPTION : HTCLIENT;
    }
    case WM_DPICHANGED: {
        dpi = LOWORD(w);
        fonts();
        auto& r = *reinterpret_cast<RECT*>(l);
        SetWindowPos(hwnd, nullptr, r.left, r.top, r.right-r.left, r.bottom-r.top, SWP_NOZORDER);
        return 0;
    }
    case WM_SIZE: layout(); return 0;
    case WM_ERASEBKGND: return 1;
    case WM_PAINT: paint(); return 0;
    case WM_DRAWITEM: draw(*reinterpret_cast<DRAWITEMSTRUCT*>(l)); return TRUE;
    case WM_MEASUREITEM: reinterpret_cast<MEASUREITEMSTRUCT*>(l)->itemHeight = px(66); return TRUE;
    case WM_CTLCOLORLISTBOX:
    case WM_CTLCOLOREDIT:
        SetTextColor(HDC(w), ink);
        SetBkColor(HDC(w), paper);
        return LRESULT(background);
    case WM_NCMOUSEMOVE: case WM_MOUSEMOVE: fade(100); break;
    case WM_SETFOCUS:
        if (edit) SetFocus(page == Page::Write ? edit : page == Page::Find ? query :
            page == Page::Versions ? list : child(New));
        return 0;
    case WM_ACTIVATE:
        if (LOWORD(w) == WA_INACTIVE) save(false);
        break;
    case WM_DROPFILES: {
        HDROP drop = HDROP(w);
        std::vector<fs::path> paths;
        UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
        for (UINT i = 0; i < count; ++i) {
            UINT n = DragQueryFileW(drop, i, nullptr, 0);
            wstring path(n + 1, 0);
            path.resize(DragQueryFileW(drop, i, path.data(), n + 1));
            paths.emplace_back(path);
        }
        DragFinish(drop);
        if (!paths.empty()) insert(paths);
        return 0;
    }
    case WM_COMMAND:
        if (LOWORD(w) == Editor && HIWORD(w) == EN_CHANGE && page == Page::Write && !updating) {
            ++generation;
            dirty = true;
            SetTimer(hwnd, Save, 500, nullptr);
            SetTimer(hwnd, Fade, 28, nullptr);
        } else if (LOWORD(w) == Search && HIWORD(w) == EN_CHANGE && page == Page::Find) {
            SetTimer(hwnd, Refresh, 100, nullptr);
        } else if (LOWORD(w) == List && HIWORD(w) == LBN_DBLCLK) choose();
        else if (HIWORD(w) == BN_CLICKED) action(LOWORD(w));
        return 0;
    case WM_TIMER:
        if (w == Save && dirty) save(false);
        if (w == Refresh) refresh();
        if (w == Fade) {
            fade(std::max(15, opacity - 5));
            if (opacity == 15) KillTimer(hwnd, Fade);
        }
        if (w == Sync && (!windows[0].hwnd || this == windows) && !windows[0].dirty && !windows[1].dirty) {
            sync();
            for (auto& view : windows) if (view.hwnd) InvalidateRect(view.hwnd, nullptr, TRUE);
        }
        return 0;
    case WM_QUERYENDSESSION: return save(false);
    case WM_CLOSE:
        if (save()) DestroyWindow(hwnd);
        return 0;
    case WM_DESTROY:
        DeleteObject(ui);
        DeleteObject(body);
        DeleteObject(heading);
        if (!windows[this == windows ? 1 : 0].hwnd) PostQuitMessage(0);
        return 0;
    case WM_NCDESTROY: {
        auto window = hwnd;
        SetWindowLongPtrW(window, GWLP_USERDATA, 0);
        hwnd = nullptr;
        return DefWindowProcW(window, msg, w, l);
    }
    }
    return DefWindowProcW(hwnd, msg, w, l);
}

LRESULT CALLBACK Window::proc(HWND window, UINT msg, WPARAM w, LPARAM l) {
    if (msg == WM_NCCREATE) {
        auto self = static_cast<Window*>(reinterpret_cast<CREATESTRUCTW*>(l)->lpCreateParams);
        self->hwnd = window;
        SetWindowLongPtrW(window, GWLP_USERDATA, LONG_PTR(self));
    }
    auto self = reinterpret_cast<Window*>(GetWindowLongPtrW(window, GWLP_USERDATA));
    if (!self) return DefWindowProcW(window, msg, w, l);
    try { return self->message(msg, w, l); }
    catch (const std::exception& e) { errorBox(window, e); return msg == WM_CREATE ? -1 : 0; }
}

void open(Window& view) {
    if (!view.hwnd) {
        view = Window{};
        int scale = GetDpiForSystem();
        RECT area{};
        SystemParametersInfoW(SPI_GETWORKAREA, 0, &area, 0);
        int width = std::min(int(area.right-area.left), MulDiv(872, scale, 96));
        int height = std::min(int(area.bottom-area.top), MulDiv(660, scale, 96));
        int shift = &view == windows ? 0 : MulDiv(36, scale, 96);
        int x = std::min(int(area.right)-width, int(area.left+area.right-width)/2 + shift);
        int y = std::min(int(area.bottom)-height, int(area.top+area.bottom-height)/2 + shift);
        if (!CreateWindowExW(WS_EX_APPWINDOW, windowClass, L"One Public",
            WS_POPUP | WS_THICKFRAME | WS_SYSMENU | WS_MINIMIZEBOX | WS_MAXIMIZEBOX | WS_CLIPCHILDREN,
            x, y, width, height,
            nullptr, nullptr, GetModuleHandleW(nullptr), &view))
            throw std::runtime_error("Unable to create the writing window.");
    }
    ShowWindow(view.hwnd, IsIconic(view.hwnd) ? SW_RESTORE : SW_SHOW);
    SetForegroundWindow(view.hwnd);
}

void fresh(const wstring& seed, bool second) {
    bool occupied = windows[0].hwnd &&
        (windows[0].page == Page::Write || windows[0].page == Page::Versions);
    auto& view = windows[second || occupied ? 1 : 0];
    open(view);
    view.write({}, seed);
}

void capture(HWND foreground, bool external) {
    for (auto& view : windows) if (view.hwnd && foreground == view.hwnd) {
        if (view.page != Page::Write) return fresh();
        CHARRANGE range{};
        SendMessageW(view.edit, EM_EXGETSEL, 0, LPARAM(&range));
        return fresh(richText(view.edit).substr(range.cpMin, range.cpMax - range.cpMin));
    }
    if (!external) return;
    // A slow or unresponsive provider must not hang the writer.
    std::packaged_task<wstring()> task([foreground] {
        if (FAILED(CoInitializeEx(nullptr, COINIT_MULTITHREADED))) return wstring{};
        auto result = selection(foreground);
        CoUninitialize();
        return result;
    });
    auto result = task.get_future();
    std::thread(std::move(task)).detach();
    fresh(result.wait_for(std::chrono::milliseconds(350)) == std::future_status::ready ? result.get() : L"");
}

bool keys(Window& view, WPARAM key) {
    if ((GetKeyState(VK_CONTROL) & 0x8000) && !(GetKeyState(VK_MENU) & 0x8000)) {
        switch (key) {
        case 'K':
        case 'J':
        case 'R': view.toolsPanel(Ridge); return true;
        case 'P': view.toolsPanel(Share); return true;
        case 'N': fresh(); return true;
        case 'B': capture(view.hwnd, false); return true;
        case '2': fresh({}, true); return true;
        case 'W': view.action(Close); return true;
        case 'L': view.action(Load); return true;
        case 'O': view.action(Import); return true;
        case 'E': view.action(Export); return true;
        case 'H': view.action(History); return true;
        case 'S': if (view.save()) sync(); return true;
        case 'A': SendMessageW(GetFocus(), EM_SETSEL, 0, -1); return true;
        }
    }
    if (key == VK_RETURN && GetFocus() == view.child(New)) { fresh(); return true; }
    if (key == VK_ESCAPE && view.browsing()) {
        view.show(view.page == Page::Versions ? Page::Write : Page::Start);
        return true;
    }
    if (key == VK_RETURN && (GetFocus() == view.query || GetFocus() == view.list)) {
        view.choose();
        return true;
    }
    if (key == VK_DOWN && GetFocus() == view.query) {
        view.refresh();
        SetFocus(view.list);
        return true;
    }
    return false;
}

int run() {
    tools::Handle instance;
    instance.value = CreateMutexW(nullptr, FALSE, L"Local\\OnePublic.Editor");
    if (!instance.value) throw std::runtime_error("Cannot check for another copy of One Public.");
    if (GetLastError() == ERROR_ALREADY_EXISTS) {
        if (auto existing = FindWindowW(windowClass, nullptr)) {
            ShowWindow(existing, SW_RESTORE);
            SetForegroundWindow(existing);
        }
        return 0;
    }
    if (!LoadLibraryExW(L"Msftedit.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32))
        throw std::runtime_error("Windows Rich Edit is unavailable.");
    auto module = GetModuleHandleW(nullptr);
    auto resource = FindResourceW(module, MAKEINTRESOURCEW(201), RT_RCDATA);
    if (resource) {
        auto png = static_cast<BYTE*>(LockResource(LoadResource(module, resource)));
        if (png) ridgeIcon = CreateIconFromResourceEx(png, SizeofResource(module, resource),
            TRUE, 0x30000, 72, 72, LR_DEFAULTCOLOR);
    }
    WNDCLASSW cls{};
    cls.hIcon = ridgeIcon;
    cls.hInstance = GetModuleHandleW(nullptr);
    cls.lpfnWndProc = Window::proc;
    cls.lpszClassName = windowClass;
    cls.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    if (!RegisterClassW(&cls)) throw std::runtime_error("Cannot register the writing window.");
    auto folder = configured(L"ONE_PUBLIC_SYNC_DIR");
    onlineFolder = !folder.empty();
    library = std::make_unique<one::Library>(location(FOLDERID_LocalAppData) / L"OnePublic", folder);
    background = CreateSolidBrush(paper);
    const bool enabled = globalShortcutEnabled();
    bindingFailed = enabled && !RegisterHotKey(nullptr, 1, MOD_CONTROL | MOD_NOREPEAT, 'B');
    open(windows[0]);
    sync();
    MSG msg{};
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        try {
            if (msg.message == WM_HOTKEY && msg.wParam == 1 && enabled && !bindingFailed) {
                capture(GetForegroundWindow(), true);
                continue;
            }
            bool handled = false;
            for (auto& v : windows) if (v.panel && v.panel->dialog && IsDialogMessageW(v.panel->dialog, &msg)) {
                handled = true;
                break;
            }
            if (handled) continue;
            HWND owner = GetAncestor(msg.hwnd, GA_ROOT);
            Window* view = nullptr;
            for (auto& v : windows) if (v.hwnd && v.hwnd == owner) view = &v;
            if (view) {
                if (msg.message == WM_MOUSEMOVE) view->fade(100);
                if (msg.message == WM_KEYDOWN && keys(*view, msg.wParam)) continue;
                if (msg.hwnd != view->edit && IsDialogMessageW(owner, &msg)) continue;
            }
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        } catch (const std::exception& e) { errorBox(nullptr, e); }
    }
    if (enabled && !bindingFailed) UnregisterHotKey(nullptr, 1);
    sync();
    DeleteObject(background);
    if (ridgeIcon) DestroyIcon(ridgeIcon);
    return 0;
}
} // namespace

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    HRESULT init = OleInitialize(nullptr);
    int status = 1;
    try { status = run(); }
    catch (const std::exception& e) { errorBox(nullptr, e); }
    if (SUCCEEDED(init)) OleUninitialize();
    return status;
}
