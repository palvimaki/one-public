#include "One.hpp"
#include <algorithm>
#include <array>
#include <chrono>
#include <clocale>
#include <cstdint>
#include <cmath>
#include <cstring>
#include <ctime>
#include <cwctype>
#include <iostream>
#include <memory>
#include <poll.h>
#include <sstream>
#include <stdexcept>
#include <sys/stat.h>
#include "LinuxAgent.hpp"
#include <X11/Xatom.h>
#include <X11/Xft/Xft.h>
#include <X11/Xutil.h>
#include <X11/keysym.h>

namespace {
using namespace std;
namespace fs = filesystem;
using Clock = chrono::steady_clock;
using Moment = Clock::time_point;
constexpr int top = 72, pitch = 31, item = 54;
constexpr size_t limit = 16 * 1024 * 1024;

string env(const char *key) { auto p = getenv(key); return p ? p : ""; }
bool continuation(char ch) { return (ch & 0xc0) == 0x80; }
size_t before(const string &s, size_t i) {
    if (i) while (--i && continuation(s[i])) {}
    return i;
}
size_t after(const string &s, size_t i) {
    if (i < s.size()) while (++i < s.size() && continuation(s[i])) {}
    return i;
}
wchar_t rune(const string &s, size_t i) {
    mbstate_t state{};
    wchar_t result = 0;
    mbrtowc(&result, s.data() + i, s.size() - i, &state);
    return result;
}
bool blank(const string &s, size_t i) { return iswspace(rune(s, i)); }
int kind(const string &s, size_t i) {
    auto c = rune(s, i);
    return iswspace(c) ? 0 : (iswalnum(c) || c == '_') ? 1 : 2;
}

struct Buffer {
    string text;
    size_t anchor = 0, pos = 0;
    size_t left() const { return min(pos, anchor); }
    size_t right() const { return max(pos, anchor); }
    string selection() const { return text.substr(left(), right() - left()); }
    void go(size_t i, bool extend = false) { pos = min(i, text.size()); if (!extend) anchor = pos; }
    void selectAll() { anchor = 0; pos = text.size(); }
    void replace(const string &s) {
        size_t start = left();
        text.replace(start, right() - start, s);
        go(start + s.size());
    }
    size_t step(bool forward, bool word) const {
        auto i = pos;
        if (!word) return forward ? after(text, i) : before(text, i);
        if (forward) {
            int k = kind(text, i);
            while (i < text.size() && kind(text, i) == k) i = after(text, i);
            while (i < text.size() && blank(text, i)) i = after(text, i);
        } else {
            while (i && blank(text, before(text, i))) i = before(text, i);
            int k = kind(text, before(text, i));
            while (i && kind(text, before(text, i)) == k) i = before(text, i);
        }
        return i;
    }
    void clicks(int count) {
        if (text.empty() || count < 2) return;
        if (count >= 5) { selectAll(); return; }
        if (count == 2) {
            if (pos == text.size()) go(before(text, pos));
            int k = kind(text, pos);
            while (anchor && kind(text, before(text, anchor)) == k) anchor = before(text, anchor);
            while (pos < text.size() && kind(text, pos) == k) pos = after(text, pos);
        } else {
            string sep(count == 3 ? 1 : 2, '\n');
            auto a = pos >= sep.size() ? text.rfind(sep, pos - sep.size()) : string::npos;
            anchor = a == string::npos ? 0 : a + sep.size();
            pos = min(text.size(), text.find(sep, pos));
        }
    }
};

string plain(string s) {
    if (s.find('\0') != string::npos) throw runtime_error("Use UTF-8 text without null characters");
    try { one::validateUTF8(s); }
    catch (const exception &) { throw runtime_error("Use UTF-8 text"); }
    if (s.compare(0, 3, "\xef\xbb\xbf") == 0) s.erase(0, 3);
    size_t j = 0;
    for (size_t i = 0; i < s.size(); ++i) {
        if (s[i] == '\r' && s[i+1] == '\n') continue;
        s[j++] = s[i] == '\r' ? '\n' : s[i];
    }
    s.resize(j);
    return s;
}
string readFile(const fs::path &path) {
    return plain(one::linux_agent::readLocal(path, limit));
}

enum Page { Home, Load, Write, Import, Export, Ask };
enum Preview { NoPreview, Post, Chat, Suggestion, Answer };
struct Line { size_t begin, end; int width; };
struct Transfer {
    Atom selection = None, target = None;
    Time time = CurrentTime;
    Window sender = None;
    Page page = Home;
};
struct Pane {
    Transfer pending;
    Window win = 0;
    XIC input = nullptr;
    int w = 860, h = 660, scroll = 0, choice = 0, first = 0;
    Page page = Home, back = Home;
    Buffer draft, field;
    Preview preview = NoPreview;
    Buffer original;
    Page returnPage = Home;
    string reply, requested;
    one::Question question;
    one::Kind intent = one::Kind::Done;
    Preview replyKind = Answer;
    size_t start = 0, end = 0;
    unsigned long session = 0;
    string id, revision, message;
    vector<Buffer> undo, redo;
    vector<one::Note> notes;
    vector<Line> lines;
    bool dirty = false, focus = false, dragging = false, redraw = true, typing = false;
    int clicks = 0, lastX = 0, lastY = 0;
    Time lastClick = 0;
    Moment due{}, visible{}, lastEdit{};
    Buffer &active() { return page == Write ? draft : field; }
    int margin() const { return max(40, (w - 710) / 2); }
    int width() const { return w - 2*margin(); }
    int rows() const { return max(1, (h - top - 48) / pitch); }
    int capacity() const { return max(1, (h - 172) / item); }
    void show() { visible = Clock::now() + 1800ms; redraw = true; }
    void say(string s) { message = std::move(s); show(); }
};

Display *d;
int screen;
Window root, owner;
XIM im;
Atom closeAtom, clip, targets, utf8, dataAtom, instance;
array<Pane, 2> panes;
one::linux_agent::Job agent;
unsigned long session = 0, waiting = 0;
string copied;
XftFont *body, *small, *large;
XftColor ink, dim, gold, paper, mark, border;
array<XftColor, 7> fade;
XftDraw *canvas;
constexpr unsigned long bg = 0x191a1c;
map<string, int> advances;
bool offline = false, resident = false;
unique_ptr<one::Library> library;
Atom atom(const char *name) { return XInternAtom(d, name, False); }
XftColor color(int value) {
    XRenderColor c{(unsigned short)(((value >> 16) & 255)*257),
                   (unsigned short)(((value >> 8) & 255)*257),
                   (unsigned short)((value & 255)*257), 65535};
    XftColor out{};
    if (!XftColorAllocValue(d, DefaultVisual(d,screen), DefaultColormap(d,screen), &c, &out))
        throw runtime_error("Color unavailable");
    return out;
}
void box(int x, int y, int w, int h, const XftColor &c) {
    if (w > 0 && h > 0) XftDrawRect(canvas, &c, x, y, w, h);
}
int measure(XftFont *font, const string &s) {
    XGlyphInfo g{};
    XftTextExtentsUtf8(d, font, (const FcChar8*)s.data(), s.size(), &g);
    return g.xOff;
}
void label(int x, int y, const string &s, const XftColor &c, XftFont *font = nullptr) {
    XftDrawStringUtf8(canvas, &c, font ? font : small, x, y, (const FcChar8*)s.data(), s.size());
}
int glyphWidth(const string &s, size_t i) {
    static int ascii[128]{};
    unsigned char c = s[i];
    if (c < 128) {
        if (!ascii[c]) ascii[c] = measure(body, c == '\t' ? "    " : string(1,char(c)));
        return ascii[c];
    }
    string key = s.substr(i, after(s, i) - i);
    auto [it, fresh] = advances.emplace(key, 0);
    if (fresh) it->second = measure(body, key);
    return it->second;
}
int offset(const string &s, size_t start, size_t end) {
    int w = 0;
    for (size_t i = start; i < end; i = after(s, i)) w += glyphWidth(s, i);
    return w;
}
void layout(Pane &p) {
    auto &s = p.draft.text;
    p.lines.clear();
    size_t i = 0;
    for (;;) {
        size_t start = i, space = i;
        int w = 0;
        while (i < s.size() && s[i] != '\n') {
            int step = glyphWidth(s, i);
            if (w + step > p.width() && i != start) {
                if (space > start) { i = space; w = offset(s, start, i); }
                break;
            }
            w += step;
            if (blank(s, i)) space = after(s, i);
            i = after(s, i);
        }
        p.lines.push_back({start, i, w});
        if (i == s.size()) break;
        if (s[i] == '\n') ++i;
    }
}
int row(const Pane &p) {
    return int(upper_bound(p.lines.begin(), p.lines.end(), p.draft.pos,
        [](size_t i, Line l) { return i < l.begin; }) - p.lines.begin()) - 1;
}
size_t hit(const Pane &p, int line, int x) {
    auto l = p.lines[clamp(line, 0, int(p.lines.size()) - 1)];
    auto &s = p.draft.text;
    for (size_t i = l.begin; i < l.end; i = after(s,i)) {
        int step = glyphWidth(s, i);
        if (2*x < step) return i;
        x -= step;
    }
    return l.end;
}
void reveal(Pane &p) {
    if (p.page != Write) return;
    if (p.lines.empty()) layout(p);
    int line = row(p);
    p.scroll = min(line, max(line - p.rows() + 1, p.scroll));
}
string date(double timestamp) {
    auto t = time_t(timestamp);
    char out[80]{};
    auto day = localtime(&t);
    if (day) strftime(out, sizeof out, "%a %d %b %Y", day);
    return out;
}

void drawDraft(Pane &p) {
    auto &b = p.draft;
    int x = p.margin();
    if (p.lines.empty()) layout(p);
    for (int i = p.scroll; i < min(int(p.lines.size()), p.scroll + p.rows()); ++i) {
        Line l = p.lines[i];
        int y = top + (i - p.scroll) * pitch;
        if (b.left() <= l.end && b.right() > l.begin) {
            int a = offset(b.text, l.begin, max(l.begin, b.left()));
            int z = b.right() > l.end ? l.width + 6 : offset(b.text, l.begin, b.right());
            box(x + a, y, z - a, pitch, mark);
        }
        auto text = b.text.substr(l.begin, l.end - l.begin);
        for (auto j = text.find('\t'); j != string::npos; j = text.find('\t', j+4))
            text.replace(j, 1, "    ");
        label(x, y+22, text, ink, body);
        if (p.focus && i == row(p)) box(x + offset(b.text, l.begin, b.pos), y+3, 2, 24, gold);
    }
    if (int(p.lines.size()) > p.rows()) {
        int h = p.rows() * pitch;
        int n = int(p.lines.size());
        box(p.w - 8, top + int(1LL*h*p.scroll/n), 2, max(2, h*p.rows()/n), border);
    }
}
void drawField(Pane &p) {
    int x = p.margin(), y = p.page == Load ? 89 : p.h/2;
    auto &b = p.field;
    int cursor = offset(b.text, 0, b.pos);
    int base = x - max(0, cursor - p.width() + 8);
    box(x, y+14, p.width(), 1, border);
    if (p.page != Load) label(x, y-45, p.page == Export ? "Export text" : p.page == Ask ?
        "Ask   ·   Try “word count”" : "Import text", gold);
    if (b.text.empty()) label(x+6, y, p.page == Load ? "Search all writing" : p.page == Ask ?
        "Ask a question or request a change" : "File path", dim, body);
    int a = max(x, base + offset(b.text, 0, b.left()));
    int z = min(x+p.width(), base + offset(b.text, 0, b.right()));
    box(a, y-23, z-a, 32, mark);
    label(base, y, b.text, ink, body);
    box(0, y-24, x, 34, paper);
    box(x + p.width(), y-24, x, 34, paper);
    if (p.focus) box(base + cursor, y-20, 2, 25, gold);
    if (p.page == Ask) {
        if (env("ONE_PUBLIC_ASSISTANT").empty()) {
            label(x, y+42, "Word counts work locally. No assistant set.", gold);
            label(x, y+68, "Ctrl Enter counts. Esc cancels.", dim);
        } else {
            label(x, y+42, "Word counts stay local. Other requests may", gold);
            label(x, y+65, env("ONE_PUBLIC_SOURCE").empty()
                ? "share your whole draft with your assistant."
                : "share your full draft or configured source.", gold);
            label(x, y+95, "Ctrl Enter submits. Esc cancels.", dim);
        }
        return;
    }
    if (p.page != Load) {
        label(x, y+50, "Enter to continue      Esc to cancel", dim);
        return;
    }
    string prev;
    if (p.notes.empty()) label(x, 158, b.text.empty() ? "No recent writing" : "No results", dim);
    for (int i = p.first; i < min(int(p.notes.size()), p.first + p.capacity()); ++i) {
        int y = 124 + (i - p.first)*item;
        const auto &n = p.notes[i];
        string day = date(n.updated);
        if (i == p.choice) box(x-12, y, p.width()+24, item-3, mark);
        if (day != prev) label(x, y+30, day, dim);
        prev = day;
        string title = n.title;
        while (!title.empty() && measure(body, title) > p.width()-155)
            title.resize(before(title, title.size()));
        if (title.size() < n.title.size()) title += "…";
        label(x+140, y+32, title, ink, body);
    }
}
// Traced from Apple/Assets/Ridge.png, in the original 1250-pixel coordinates.
void ridgeMark(Pixmap pix, int x, int y, const XftColor &c) {
    auto gc = DefaultGC(d,screen);
    XSetForeground(d,gc,c.pixel);
    auto polygon = [&](initializer_list<XPoint> points, bool mirror) {
        vector<XPoint> scaled;
        for (auto pt : points) {
            int u = mirror ? 1250-pt.x : pt.x;
            scaled.push_back({short(x+(u-193)*26/864),short(y+(pt.y-210)*26/864)});
        }
        XFillPolygon(d,pix,gc,scaled.data(),int(scaled.size()),Convex,CoordModeOrigin);
    };
    for (bool mirror : {false,true}) {
        polygon({{572,210},{597,584},{492,748},{469,728},{413,536}},mirror);
        polygon({{392,576},{412,598},{466,802},{380,950},{345,920},{284,840},{285,798}},mirror);
        polygon({{193,985},{268,830},{283,846},{364,985}},mirror);
    }
    polygon({{486,985},{625,792},{765,985}},false);
}
bool applicable(const Pane &p) {
    return p.preview == Suggestion && p.original.text == p.requested;
}
void draw(Pane &p) {
    auto pix = XCreatePixmap(d, p.win, p.w, p.h, DefaultDepth(d,screen));
    canvas = XftDrawCreate(d, pix, DefaultVisual(d,screen), DefaultColormap(d,screen));
    box(0, 0, p.w, p.h, paper);
    int x = p.margin(), r = p.w - x;
    auto remaining = chrono::duration_cast<chrono::milliseconds>(p.visible - Clock::now()).count();
    auto level = p.page == Write ? clamp<long>(remaining / 40, 0, 6) : 6;
    auto &chrome = fade[level];
    bool controls = level > 0;
    if (p.preview) { level = 6; controls = true; }
    if (controls) {
        if (p.preview) {
            label(x,34,p.preview == Post ? "X" : p.preview == Chat ? "WhatsApp" :
                  p.preview == Answer ? "Answer" : "Writing   ·   Preview",gold);
            if (applicable(p)) label(r-149,34,"Apply",ink);
            label(r-78,34,"Back",ink);
        } else if (p.page == Home || p.page == Write) {
            ridgeMark(pix,x,15,level == 6 ? gold : chrome);
            if (p.page == Write && p.w >= 510) label(x+42,34,"Share",chrome);
        } else label(x,34,"One Public",gold);
        if (!p.preview && (p.page == Write || p.page == Load)) {
            label(r-230, 34, "New", chrome);
            label(r-165, 34, p.page == Write ? "Load" : "Import", chrome);
            label(r-90, 34, p.page == Write ? "Export" : "Back", chrome);
        }
        label(r-10, 35, "×", p.preview ? dim : chrome, body);
    }
    if (p.page == Home) {
        int m = p.w/2, y = p.h/2;
        label(m-measure(large, "One Public")/2, y-38, "One Public", ink, large);
        box(m-143, y+10, 135, 56, mark);
        box(m+8, y+10, 135, 56, border);
        label(m-76-measure(body,"New")/2, y+45, "New", gold, body);
        label(m+75-measure(body,"Load")/2, y+45, "Load", ink, body);
        label(m-99, y+102, "Ctrl N", dim);
        label(m+52, y+102, "Ctrl L", dim);
    } else if (p.page == Write) drawDraft(p);
    else drawField(p);
    if (p.preview == Post || p.preview == Chat) {
        auto n = count_if(p.draft.text.begin(), p.draft.text.end(), [](char c){ return !continuation(c); });
        label(x,p.h-20,to_string(n)+" characters      Tab   Switch format      Esc   Back",dim);
    } else if (p.preview) label(x,p.h-20,applicable(p) ? "Ctrl Enter   Apply      Esc   Back" :
        p.preview == Suggestion ? "Draft changed. Copy only.      Esc   Back" : "Copy only      Esc   Back",gold);
    else if (!p.message.empty()) label(x, p.h-20, p.message, gold);
    else if (!p.reply.empty()) label(x,p.h-20,"Reply ready      Ctrl R   Review",gold);
    else if (waiting && waiting == p.session) label(x,p.h-20,"Waiting for assistant",dim);
    else if (offline) label(x, p.h-20, "Sync unavailable   ·   Local storage only", gold);
    else if (p.page == Load) label(x, p.h-20, "↑ ↓   Choose        Enter   Open        Ctrl O   Import", dim);
    else if (p.page == Write && controls) {
        label(x, p.h-20, "Ctrl 2   Second window", chrome);
        label(r-75, p.h-20, p.dirty ? "Editing" : p.id.empty() ? "Draft" : "Saved", chrome);
    }
    XftDrawDestroy(canvas);
    XCopyArea(d, pix, p.win, DefaultGC(d,screen), 0, 0, p.w, p.h, 0, 0);
    XFreePixmap(d, pix);
    p.redraw = false;
}

void save(Pane &p) {
    if (!p.dirty) return;
    p.due = Clock::now() + 5s;
    auto n = library->save(p.id, p.draft.text, p.revision);
    p.id = n.id;
    p.revision = n.revision;
    p.dirty = false;
    p.redraw = true;
}
void reset(Pane &p, Page page) {
    save(p);
    p.pending = {};
    p.page = page;
    p.preview = NoPreview;
    p.original = {};
    p.reply.clear(); p.requested.clear();
    p.question = {};
    p.session = ++session;
    p.draft = {}; p.field = {}; p.id.clear(); p.revision.clear();
    p.scroll = p.choice = p.first = p.clicks = 0;
    p.typing = p.dragging = false;
    p.undo.clear(); p.redo.clear(); p.notes.clear(); p.lines.clear();
    p.say("");
}
void results(Pane &p) {
    p.notes = library->search(p.field.text);
    if (p.field.text.empty()) {
        auto oldest = time(nullptr) - 30*86400;
        p.notes.erase(remove_if(p.notes.begin(), p.notes.end(),
            [oldest](const auto &n){ return n.updated < oldest; }), p.notes.end());
    }
    p.first = p.choice = 0;
}
void load(Pane &p) { reset(p, Load); results(p); }
void openNote(Pane &p) {
    if (p.notes.empty()) return;
    auto n = library->note(p.notes.at(p.choice).id).value();
    auto history = library->history(n.id,129);
    reset(p, Write);
    p.id = n.id; p.revision = n.revision;
    p.draft = {n.text};
    size_t bytes = 0;
    for (size_t i = 1; i < history.size() && bytes < limit && i <= 128; ++i) {
        auto &s = history[i].text;
        bytes += s.size();
        p.undo.push_back({s, s.size(), s.size()});
    }
    reverse(p.undo.begin(), p.undo.end());
    reveal(p);
}
void edited(Pane &p) {
    p.message.clear();
    p.redraw = true;
    if (p.page == Load) results(p);
    if (p.page != Write) return;
    p.visible = min(p.visible, Clock::now() + 260ms);
    p.lastEdit = Clock::now();
    if (!p.dirty) p.due = p.lastEdit + 450ms;
    p.dirty = true;
    p.lines.clear();
    reveal(p);
}
void replace(Pane &p, string s, bool typing = false) {
    if (p.preview) return;
    if (p.page == Home) reset(p, Write);
    auto &b = p.active();
    if (p.page != Write) {
        if (s.find('\n') != string::npos && (p.page == Import || p.page == Export))
            throw runtime_error("Enter a single file path");
        std::replace(s.begin(), s.end(), '\n', ' ');
        if (b.text.size() - (b.right()-b.left()) + s.size() > 4096)
            throw runtime_error("Path, request or search too long");
    } else {
        // A fast select-all and clear can arrive before the first autosave.
        if (p.dirty && b.left() == 0 && b.right() == b.text.size() && !b.text.empty()) save(p);
        if (!typing || !p.typing || b.anchor != b.pos || Clock::now() - p.lastEdit > 700ms) {
            p.undo.push_back(b);
            while (p.undo.size() > 128 || (p.undo.size() > 1 && p.undo.size()*b.text.size() > limit))
                p.undo.erase(p.undo.begin());
        }
        p.redo.clear();
        p.typing = typing;
    }
    b.replace(s);
    edited(p);
}
void undo(Pane &p, bool redo) {
    auto &from = redo ? p.redo : p.undo;
    auto &to = redo ? p.undo : p.redo;
    if (p.preview || p.page != Write || from.empty()) return;
    if (p.dirty && !p.draft.text.empty() && from.back().text.empty()) save(p);
    to.push_back(std::move(p.draft));
    p.draft = std::move(from.back());
    from.pop_back();
    p.typing = false;
    edited(p);
}
void preview(Pane &p, Preview kind) {
    if (!p.preview) {
        if (p.page != Home && p.page != Write) return;
        save(p);
        p.original = std::move(p.draft);
        p.returnPage = p.page;
    }
    p.preview = kind;
    p.page = Write;
    p.draft = {kind == Post ? one::xPost(p.original.text) :
               kind == Chat ? one::whatsapp(p.original.text) : p.reply};
    p.lines.clear();
    p.scroll = 0;
    p.say("");
    reveal(p);
}
void dismiss(Pane &p, bool apply = false) {
    if (!p.preview || (apply && !applicable(p))) return;
    p.page = p.returnPage;
    p.draft = std::move(p.original);
    p.preview = NoPreview;
    p.lines.clear();
    p.scroll = 0;
    p.say("");
    if (apply) {
        p.draft.anchor = p.start;
        p.draft.pos = p.end;
        replace(p,p.reply);
        p.reply.clear(); p.requested.clear();
    } else reveal(p);
}
void ask(Pane &p) {
    if (p.preview || (p.page != Write && p.page != Home)) return;
    if (agent.pid) throw runtime_error("Assistant is still working");
    save(p);
    p.back = p.page;
    p.page = Ask;
    p.field = {};
    p.say("");
}
bool advance(Pane &p, optional<string> decision = {}) {
    auto step = p.question.plan(p.requested, [] {
        auto root = env("ONE_PUBLIC_SOURCE");
        return root.empty() ? string{} : one::linux_agent::source(root);
    }, decision);
    p.intent = step.kind;
    p.replyKind = step.edits() ? Suggestion : Answer;
    if (step.kind == one::Kind::EditAll) { p.start = 0; p.end = p.requested.size(); }
    if (step.kind != one::Kind::Route) {
        p.question = {};
        if (!step.edits()) p.requested.clear();
    }
    if (step.kind == one::Kind::Done) { p.reply = plain(step.value); return false; }
    agent.start(env("ONE_PUBLIC_ASSISTANT"),env("HOME"),step.value);
    return true;
}
void sendRequest(Pane &p) {
    if (agent.pid) throw runtime_error("Assistant is still working");
    p.reply.clear();
    p.requested = p.draft.text;
    p.question = {p.field.text, p.draft.selection(), p.back == Write};
    p.start = p.draft.left();
    p.end = p.draft.right();
    if (p.start == p.end) { p.start = 0; p.end = p.draft.text.size(); }
    waiting = advance(p) ? p.session : 0;
    p.page = p.back;
    p.field = {};
    p.say("");
    if (!waiting) preview(p,Answer);
}
void receiveReply() {
    try {
        auto response = agent.pollReply();
        if (!response) return;
        for (auto &p: panes) if (p.win && p.session == waiting) {
            if (p.intent == one::Kind::Route) {
                if (advance(p,response)) return;
            } else p.reply = plain(*response);
            p.say("");
        }
    } catch (const exception &e) {
        for (auto &p: panes) if (p.win && p.session == waiting) {
            p.question = {};
            p.requested.clear();
            p.say(e.what());
        }
    }
    waiting = 0;
}
void filePrompt(Pane &p, Page page) {
    if (p.preview || p.page == Ask) return;
    if (page == Export && p.page != Write) return;
    if (p.page == Import || p.page == Export) return;
    save(p);
    p.back = p.page;
    p.page = page;
    fs::path dir = fs::path(env("HOME")) / "Documents";
    if (!fs::is_directory(dir)) dir = env("HOME");
    p.field = {(dir / (page == Export ? one::filename(p.draft.text) : "")).string()};
    p.field.go(p.field.text.size());
    if (page == Export) p.field.anchor = dir.string().size()+1;
    p.say("");
}
void submit(Pane &p) {
    if (p.page == Ask || p.preview) return;
    if (p.page == Load) { openNote(p); return; }
    if (p.page == Home) { reset(p, Write); return; }
    if (p.page == Write) { replace(p, "\n"); return; }
    fs::path file = p.field.text;
    if (p.field.text.compare(0,2,"~/") == 0) file = fs::path(env("HOME")) / p.field.text.substr(2);
    if (file.filename().empty()) throw runtime_error("Enter a file name");
    if (p.page == Export) {
        if (!file.has_extension()) file += ".txt";
        one::exportText(file, p.draft.text, false);
        p.page = Write;
        p.say("Exported   " + file.filename().string());
    } else {
        auto text = readFile(file);
        if (p.back != Write) reset(p, Write);
        p.page = Write;
        replace(p, text);
    }
}

void openWindow(Pane &p) {
    if (p.win) {
        XMapRaised(d,p.win);
        XSetInputFocus(d,p.win,RevertToParent,CurrentTime);
        return;
    }
    int shift = &p == &panes[1] ? 44 : 0;
    p.w = min(p.w, max(440, DisplayWidth(d,screen)-100));
    p.h = min(p.h, max(320, DisplayHeight(d,screen)-100));
    p.win = XCreateSimpleWindow(d,root,(DisplayWidth(d,screen)-p.w)/2+shift,
        (DisplayHeight(d,screen)-p.h)/2+shift,p.w,p.h,0,0,bg);
    XStoreName(d,p.win,"One Public");
    XClassHint cls{const_cast<char*>("one-public"),const_cast<char*>("OnePublic")};
    XSetClassHint(d,p.win,&cls);
    XSizeHints size{};
    size.flags = PMinSize; size.min_width = 440; size.min_height = 320;
    XSetWMNormalHints(d,p.win,&size);
    unsigned long motif[] = {2,0,0,0,0}, version = 5;
    Atom hints = atom("_MOTIF_WM_HINTS");
    XChangeProperty(d,p.win,hints,hints,32,PropModeReplace,(unsigned char*)motif,5);
    XChangeProperty(d,p.win,atom("XdndAware"),XA_ATOM,32,PropModeReplace,(unsigned char*)&version,1);
    XSetWMProtocols(d,p.win,&closeAtom,1);
    XSelectInput(d,p.win,ExposureMask | KeyPressMask | StructureNotifyMask | ButtonPressMask |
                 ButtonReleaseMask | PointerMotionMask | FocusChangeMask);
    if (im) p.input = XCreateIC(im,XNInputStyle,XIMPreeditNothing|XIMStatusNothing,
                                XNClientWindow,p.win,XNFocusWindow,p.win,nullptr);
    XMapRaised(d,p.win);
    p.show();
}
void closeWindow(Pane &p) {
    save(p);
    if (p.input) XDestroyIC(p.input);
    XDestroyWindow(d,p.win);
    p = Pane{};
}

void send(Window to, Atom type, long a=0, long b=0, long c=0, long e=0, long f=0, Window subject=0) {
    XEvent msg{};
    msg.xclient.type = ClientMessage;
    msg.xclient.window = subject ? subject : to;
    msg.xclient.message_type = type;
    msg.xclient.format = 32;
    array<long,5> data{a,b,c,e,f};
    copy(data.begin(),data.end(),msg.xclient.data.l);
    XSendEvent(d,to,False,subject ? SubstructureRedirectMask | SubstructureNotifyMask : 0,&msg);
}
void copyText(const Buffer &b) {
    if (b.anchor == b.pos) return;
    if (b.right()-b.left() >= size_t(XMaxRequestSize(d)-64)*4)
        throw runtime_error("Selection too large for clipboard. Use Export");
    copied = b.selection();
    XSetSelectionOwner(d,clip,owner,CurrentTime);
}
void provide(XSelectionRequestEvent &q) {
    XEvent event{};
    auto &r = event.xselection;
    r.type = SelectionNotify; r.display = d; r.selection = q.selection;
    r.requestor = q.requestor; r.target = q.target; r.time = q.time;
    Atom property = q.property == None ? q.target : q.property;
    Atom offered[] = {targets,utf8};
    if (q.selection == clip && q.target == targets) {
        XChangeProperty(d,q.requestor,property,XA_ATOM,32,PropModeReplace,(unsigned char*)offered,2);
        r.property = property;
    } else if (q.selection == clip && q.target == utf8 && copied.size() < size_t(XMaxRequestSize(d)-64)*4) {
        XChangeProperty(d,q.requestor,property,utf8,8,PropModeReplace,
                        (const unsigned char*)copied.data(),copied.size());
        r.property = property;
    }
    XSendEvent(d,q.requestor,False,0,&event);
}
// Conversion is asynchronous. Bind its reply to the request and original page.
// A second window can be reused for a different draft while a paste is pending.
void requestText(Pane &p, Atom selection, Atom target, Time time, Window sender = None) {
    if (p.preview) return;
    p.pending = {selection, target, time, sender, p.page};
    XConvertSelection(d,selection,target,dataAtom,p.win,time);
}
void fresh(Time capture = CurrentTime) {
    Pane &p = panes[0].win && panes[0].page != Home ? panes[1] : panes[0];
    reset(p,Write);
    bool selected = capture && XGetSelectionOwner(d,XA_PRIMARY) != None;
    openWindow(p);
    if (selected) requestText(p,XA_PRIMARY,utf8,capture);
}
string files(string uris) {
    string text;
    istringstream lines(uris);
    for (string line; getline(lines,line);) {
        if (line.empty() || line[0] == '#') continue;
        if (line.back() == '\r') line.pop_back();
        if (line.compare(0,8,"file:///") != 0) throw runtime_error("Only local files can be imported");
        string path;
        for (size_t i=7;i<line.size();++i) {
            if (line[i] != '%') path += line[i];
            else {
                if (i+2 >= line.size() || !isxdigit((unsigned char)line[i+1]) ||
                    !isxdigit((unsigned char)line[i+2])) throw runtime_error("Invalid file path");
                char c = char(stoi(line.substr(i+1,2),nullptr,16));
                if (!c) throw runtime_error("Invalid file path");
                path += c;
                i += 2;
            }
        }
        if (!text.empty()) text += "\n";
        text += readFile(path);
        if (text.size() > limit) throw runtime_error("Drop up to 16 MiB at a time");
    }
    return text;
}
struct Drop {
    Window from = None;
    Atom type = None;
} drop;
void receive(Pane &p, XSelectionEvent &e) {
    auto request = p.pending;
    if (!request.selection || request.selection != e.selection ||
        request.target != e.target || request.time != e.time) return;
    p.pending = {};
    bool dropping = request.sender != None;
    try {
        if (p.page != request.page || p.preview) throw runtime_error("Destination changed. Try again");
        if (!e.property || e.property != dataAtom) throw runtime_error("Plain text unavailable");
        Atom type;
        int format;
        unsigned long n, remaining;
        unsigned char *ptr = nullptr;
        int status = XGetWindowProperty(d,p.win,e.property,0,limit/4,True,AnyPropertyType,
                                        &type,&format,&n,&remaining,&ptr);
        unique_ptr<unsigned char, decltype(&XFree)> data(ptr, XFree);
        if (status || !ptr || format != 8 || remaining || type == atom("INCR"))
            throw runtime_error("Use Import for large selections");
        auto text = plain(string((char*)ptr,n));
        if (dropping && e.target == atom("text/uri-list")) text = files(text);
        if (e.selection == XA_PRIMARY && (p.page != Write || !p.draft.text.empty())) return;
        if (dropping && p.page == Load) reset(p, Write);
        if (!text.empty()) replace(p,text);
    } catch (...) {
        if (dropping) send(request.sender,atom("XdndFinished"),p.win);
        throw;
    }
    if (dropping) send(request.sender,atom("XdndFinished"),p.win,1,atom("XdndActionCopy"));
}
void client(Pane &p, XClientMessageEvent &e) {
    auto *v = e.data.l;
    auto type = e.message_type;
    if (type == atom("WM_PROTOCOLS") && Atom(v[0]) == closeAtom) { closeWindow(p); return; }
    if (type == atom("XdndEnter")) {
        drop = {Window(v[0]),None};
        auto pick = [](Atom candidate) {
            if (candidate == atom("text/uri-list") ||
                (!drop.type && (candidate == utf8 || candidate == atom("text/plain;charset=utf-8") ||
                                candidate == atom("text/plain")))) drop.type = candidate;
        };
        if (v[1] & 1) {
            Atom actual;
            int format;
            unsigned long n, more;
            unsigned char *data = nullptr;
            if (!XGetWindowProperty(d,drop.from,atom("XdndTypeList"),0,128,False,XA_ATOM,
                                    &actual,&format,&n,&more,&data) && format == 32)
                for (unsigned long i=0;i<n;++i) pick(((Atom*)data)[i]);
            if (data) XFree(data);
        } else for (int i=2;i<=4;++i) pick(v[i]);
    } else if (type == atom("XdndPosition") || type == atom("XdndDrop")) {
        bool accept = Window(v[0]) == drop.from && drop.type && !p.preview &&
                      (p.page == Write || p.page == Home || p.page == Load);
        if (type == atom("XdndPosition"))
            send(v[0],atom("XdndStatus"),p.win,accept ? 3 : 2,0,0,accept ? atom("XdndActionCopy") : 0);
        else if (accept) requestText(p,atom("XdndSelection"),drop.type,uint32_t(v[2]),drop.from);
        else send(v[0],atom("XdndFinished"),p.win);
    }
}
void choose(Pane &p, int index) {
    p.choice = clamp(index,0,max(0,int(p.notes.size())-1));
    p.first = min(p.choice,max(p.first,p.choice-p.capacity()+1));
}
void cancel(Pane &p) {
    if (p.preview) { dismiss(p); return; }
    if (p.page == Import || p.page == Export || p.page == Ask) {
        p.page = p.back; p.field = {}; p.say("");
        if (p.page == Load) results(p);
    } else if (p.page == Load) reset(p,Home);
    else p.say("");
}
void key(Pane &p, XKeyEvent &e) {
    char text[1024];
    KeySym sym = NoSymbol;
    Status status = 0;
    int n = p.input ? Xutf8LookupString(p.input,&e,text,sizeof text,&sym,&status)
                    : XLookupString(&e,text,sizeof text,&sym,nullptr);
    if (status == XBufferOverflow) return;
    bool ctrl = e.state & ControlMask, shift = e.state & ShiftMask;
    if (ctrl && (sym == XK_Return || sym == XK_KP_Enter)) {
        if (p.preview) dismiss(p,true);
        else if (p.page == Ask) sendRequest(p);
        return;
    }
    if (p.preview) {
        if (sym == XK_Tab && (p.preview == Post || p.preview == Chat)) {
            preview(p,p.preview == Post ? Chat : Post);
            return;
        }
        if (sym == XK_BackSpace || sym == XK_Delete || sym == XK_Tab) return;
    }
    bool forward = sym == XK_Right || sym == XK_Delete;
    auto &b = p.active();
    if (ctrl) {
        auto k = XLookupKeysym(&e,0);
        switch (k) {
        case XK_b: fresh(e.time); return;
        case XK_k: case XK_j: ask(p); return;
        case XK_p: if (p.page == Write && !p.preview) preview(p,Post); return;
        case XK_r: if (!p.preview && !p.reply.empty()) preview(p,p.replyKind); return;
        case XK_n: fresh(); return;
        case XK_2:
            if (panes[1].win) openWindow(panes[1]);
            else { reset(panes[1],Write); openWindow(panes[1]); }
            return;
        case XK_l: load(p); return;
        case XK_s: save(p); p.say(""); return;
        case XK_w: closeWindow(p); return;
        case XK_q:
            for (auto &window: panes) if (window.win) save(window);
            for (auto &window: panes) if (window.win) closeWindow(window);
            resident = false;
            return;
        case XK_o: filePrompt(p,Import); return;
        case XK_e: filePrompt(p,Export); return;
        case XK_a: b.selectAll(); reveal(p); return;
        case XK_c: copyText(b); return;
        case XK_x: if (!p.preview && b.anchor != b.pos) { copyText(b); replace(p,""); } return;
        case XK_v: requestText(p,clip,utf8,e.time); return;
        case XK_z: undo(p,shift); return;
        case XK_y: undo(p,true); return;
        }
    }
    if (sym == XK_Escape) { cancel(p); return; }
    if (sym == XK_Return || sym == XK_KP_Enter) { submit(p); return; }
    if (sym == XK_Tab && p.page == Write) { replace(p,"\t"); return; }
    if (!ctrl && !(e.state & Mod1Mask) && n > 0 && (unsigned char)text[0] >= 32 && text[0] != 127) {
        replace(p,plain(string(text,n)),true);
        return;
    }
    if (p.page == Home) return;
    p.typing = false;
    bool write = p.page == Write;
    int line = write ? row(p) : 0;
    switch (sym) {
    case XK_BackSpace: case XK_Delete:
        if (b.pos == b.anchor) b.go(b.step(forward,ctrl), true);
        if (b.pos != b.anchor) replace(p,"");
        return;
    case XK_Left: case XK_Right:
        b.go(!shift && b.pos != b.anchor ? (forward ? b.right() : b.left()) : b.step(forward,ctrl),shift);
        break;
    case XK_Home: b.go(write && !ctrl ? p.lines.at(line).begin : 0,shift); break;
    case XK_End: b.go(write && !ctrl ? p.lines.at(line).end : b.text.size(),shift); break;
    case XK_Up: case XK_Down: case XK_Page_Up: case XK_Page_Down: {
        int step = sym == XK_Up || sym == XK_Page_Up ? -1 : 1;
        if (sym == XK_Page_Up || sym == XK_Page_Down) step *= write ? p.rows() : p.capacity();
        if (p.page == Load) choose(p,p.choice+step);
        if (write) b.go(hit(p,line+step,offset(b.text,p.lines.at(line).begin,b.pos)),shift);
        break;
    }
    }
    reveal(p);
}
void pointer(Pane &p, XButtonEvent &e) {
    int x = e.x, y = e.y, r = p.w - p.margin();
    if (e.button == Button4 || e.button == Button5) {
        int step = e.button == Button4 ? -3 : 3;
        if (p.page == Write) p.scroll = clamp(p.scroll+step,0,max(0,int(p.lines.size())-p.rows()));
        if (p.page == Load) choose(p,p.choice+step);
        return;
    }
    if (e.button != Button1) return;
    if (y < 52) {
        if (x >= r-27 && x <= r+22) { closeWindow(p); return; }
        int left = p.margin();
        if (p.preview) {
            if (x >= r-95) dismiss(p);
            else if (x >= r-166) dismiss(p,true);
            return;
        }
        if (p.page == Write || p.page == Home) {
            if (x >= left-8 && x < left+35) { ask(p); return; }
            if (p.page == Write && p.w >= 510 && x >= left+35 && x < left+101) { preview(p,Post); return; }
        }
        if ((p.page == Load || p.page == Write) && x >= r-244 && x < r-27) {
            if (x < r-183) fresh();
            else if (x < r-107) { if (p.page == Write) load(p); else filePrompt(p,Import); }
            else if (p.page == Write) filePrompt(p,Export);
            else cancel(p);
            return;
        }
    }
    if (y < 52 || (x >= p.w-14 && y >= p.h-14)) {
        XUngrabPointer(d,e.time);
        send(root,atom("_NET_WM_MOVERESIZE"),e.x_root,e.y_root,y < 52 ? 8 : 4,1,1,p.win);
        return;
    }
    if (!p.reply.empty() && !p.preview && y >= p.h-45) {
        preview(p,p.replyKind);
        return;
    }
    if (p.page == Home) {
        if (y >= p.h/2+10 && y <= p.h/2+66 && abs(x-p.w/2) <= 143) {
            if (x < p.w/2) reset(p,Write);
            else load(p);
        }
        return;
    }
    if (p.page == Load && y >= 124) {
        int index = (y-124)/item;
        if (index < p.capacity() && p.first+index < int(p.notes.size())) {
            p.choice = p.first + index;
            openNote(p);
        }
        return;
    }
    if (p.page != Write) {
        auto &b = p.field;
        int target = x - p.margin() + max(0,offset(b.text, 0, b.pos) - p.width() + 8);
        size_t i = 0;
        for (; i < b.text.size(); i = after(b.text,i)) {
            int w = glyphWidth(b.text,i);
            if (2*target < w) break;
            target -= w;
        }
        b.go(i,e.state & ShiftMask);
        return;
    }
    p.typing = false;
    p.clicks = e.time-p.lastClick <= 420 && abs(x-p.lastX)<=5 && abs(y-p.lastY)<=5
        ? p.clicks%5+1 : 1;
    p.lastClick = e.time;
    p.lastX = x; p.lastY = y;
    p.draft.go(hit(p,p.scroll + (y-top)/pitch,x-p.margin()),e.state & ShiftMask);
    p.draft.clicks(p.clicks);
    if (p.clicks > 1) copyText(p.draft);
    p.dragging = p.clicks == 1;
}
void dispatch(Pane &p, XEvent &e) {
    p.redraw = true;
    if (p.page == Write && p.lines.empty()) layout(p);
    switch (e.type) {
    case ClientMessage: client(p,e.xclient); break;
    case KeyPress: key(p,e.xkey); break;
    case ButtonPress: p.show(); pointer(p,e.xbutton); break;
    case ButtonRelease: p.dragging = false; break;
    case MotionNotify:
        p.show();
        if (p.dragging && p.page == Write) {
            int y = e.xmotion.y;
            if (y < top && p.scroll) --p.scroll;
            if (y > p.h-48 && p.scroll + p.rows() < int(p.lines.size())) ++p.scroll;
            p.draft.go(hit(p,p.scroll + (y-top)/pitch,e.xmotion.x-p.margin()),true);
        }
        break;
    case FocusIn:
        p.focus = true;
        if (p.input) XSetICFocus(p.input);
        break;
    case FocusOut:
        p.focus = false;
        p.dragging = false;
        if (p.input) XUnsetICFocus(p.input);
        save(p);
        break;
    case ConfigureNotify:
        if (p.w != e.xconfigure.width || p.h != e.xconfigure.height) {
            p.w = e.xconfigure.width; p.h = e.xconfigure.height;
            p.lines.clear();
            reveal(p);
        }
        break;
    case SelectionNotify: receive(p,e.xselection); break;
    }
}
void syncLibrary() {
    try { library->syncNow(); offline = false; }
    catch (const exception &) { offline = true; }
    for (auto &p: panes) if (p.win) {
        p.redraw = true;
        if (p.page == Load) {
            int selection = p.choice;
            results(p);
            choose(p,selection);
        }
    }
}
bool shortcut = true;
int handleError(Display *, XErrorEvent *e) {
    if (e->error_code == BadAccess) shortcut = false;
    else if (e->error_code != BadWindow) cerr << "One Public: X error " << int(e->error_code) << '\n';
    return 0;
}
fs::path libraryDirectory() {
    fs::path home = env("HOME"), dir = env("XDG_DATA_HOME");
    if (!home.is_absolute()) throw runtime_error("HOME must be an absolute path");
    if (!dir.is_absolute()) dir = home / ".local/share";
    dir /= "OnePublic";
    if (fs::is_symlink(dir)) throw runtime_error("Choose a local data directory without links");
    return dir;
}
fs::path syncDirectory() {
    fs::path dir = env("ONE_PUBLIC_SYNC_DIR");
    if (!dir.empty() && !dir.is_absolute()) throw runtime_error("Use an absolute sync directory");
    return dir;
}
bool globalShortcut() { return env("ONE_PUBLIC_GLOBAL_SHORTCUT") == "1"; }
int run() {
    if (!setlocale(LC_CTYPE,"") || MB_CUR_MAX < 4) setlocale(LC_CTYPE,"C.UTF-8");
    umask(0077);
    d = XOpenDisplay(nullptr);
    if (!d) throw runtime_error("An X11 or XWayland display is required");
    XSetErrorHandler(handleError);
    screen = DefaultScreen(d);
    root = RootWindow(d,screen);
    clip = atom("CLIPBOARD"); utf8 = atom("UTF8_STRING"); targets = atom("TARGETS");
    dataAtom = atom("_ONE_PUBLIC_TEXT"); closeAtom = atom("WM_DELETE_WINDOW");
    instance = atom("_ONE_PUBLIC_INSTANCE");
    owner = XCreateSimpleWindow(d,root,0,0,1,1,0,0,0);
    XGrabServer(d);
    Window existing = XGetSelectionOwner(d,instance);
    if (!existing) XSetSelectionOwner(d,instance,owner,CurrentTime);
    XUngrabServer(d);
    if (existing) {
        send(existing,instance);
        XCloseDisplay(d);
        return 0;
    }
    library = make_unique<one::Library>(libraryDirectory(),syncDirectory());
    syncLibrary();
    auto nextSync = Clock::now()+15s;
    XSetLocaleModifiers("");
    im = XOpenIM(d,nullptr,nullptr,nullptr);
    body = XftFontOpenName(d,screen,"sans-serif:pixelsize=19");
    small = XftFontOpenName(d,screen,"sans-serif:pixelsize=14");
    large = XftFontOpenName(d,screen,"serif:pixelsize=54");
    if (!body || !small || !large) throw runtime_error("System fonts unavailable");
    paper = color(bg); ink = color(0xf1ebe0); gold = color(0xebc992);
    dim = color(0xb4afa8); mark = color(0x484035); border = color(0x313336);
    for (int i=0;i<=6;++i) {
        int value = 0;
        for (int shift: {0,8,16}) {
            int a = (bg >> shift) & 255, b = (0xb4afa8 >> shift) & 255;
            value |= (a + (b-a)*i/6) << shift;
        }
        fade[i] = color(value);
    }
    // XCopyArea should not generate another paint event.
    XSetGraphicsExposures(d,DefaultGC(d,screen),False);
    if (globalShortcut()) {
        auto code = XKeysymToKeycode(d,XK_b);
        if (code) for (int mask: {0,LockMask,Mod2Mask,LockMask|Mod2Mask})
            XGrabKey(d,code,ControlMask|mask,root,False,GrabModeAsync,GrabModeAsync);
        XSync(d,False);
        resident = code && shortcut;
        if (!resident) {
            if (code) XUngrabKey(d,code,AnyModifier,root);
            panes[0].say("Ctrl B is in use. Ctrl N works inside One Public");
        }
    }
    panes[0].session = ++session;
    openWindow(panes[0]);
    while (resident || panes[0].win || panes[1].win) {
        while (XPending(d)) {
            XEvent e;
            XNextEvent(d,&e);
            if (XFilterEvent(&e,None)) continue;
            if (e.type == SelectionRequest) { provide(e.xselectionrequest); continue; }
            if ((resident && e.type == KeyPress && e.xkey.window == root) ||
                (e.type == ClientMessage && e.xclient.window == owner && e.xclient.message_type == instance)) {
                try { fresh(e.type == KeyPress ? e.xkey.time : CurrentTime); }
                catch (const exception &ex) { panes[1].say(ex.what()); }
                continue;
            }
            for (auto &p: panes) if (p.win && p.win == e.xany.window) {
                try { dispatch(p,e); }
                catch (const exception &ex) { p.say(ex.what()); }
                break;
            }
        }
        auto now = Clock::now();
        if (now >= nextSync) { syncLibrary(); nextSync = now + 15s; }
        if (agent.pid) receiveReply();
        int wait = agent.pid ? 200 : 1000;
        for (auto &p: panes) if (p.win) {
            if (p.dirty) wait = min(wait,100);
            if (p.dirty && now >= p.due) {
                try { save(p); }
                catch (const exception &ex) { p.say(ex.what()); }
            }
            if (p.visible != Moment{} && p.page == Write) {
                if (now >= p.visible) { p.redraw = true; p.visible = {}; }
                else if (p.visible-now <= 280ms) { p.redraw = true; wait = min(wait,40); }
                else wait = min(wait, int(chrono::duration_cast<chrono::milliseconds>(p.visible-now).count()) - 260);
            }
            if (p.redraw) draw(p);
        }
        XFlush(d);
        pollfd fd{ConnectionNumber(d),POLLIN,0};
        if (!XPending(d) && (resident || panes[0].win || panes[1].win)) poll(&fd,1,wait);
    }
    syncLibrary();
    if (im) XCloseIM(im);
    XCloseDisplay(d);
    return 0;
}
} // namespace

int main() {
    try { return run(); }
    catch (const std::exception &error) { std::cerr << "One Public: " << error.what() << '\n'; return 1; }
}
