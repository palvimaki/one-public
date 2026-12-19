// Exercise the real editor state and child process protocol without opening a display.
#define main linuxMain
#include "../Desktop/Linux.cpp"
#undef main
#include <cassert>

extern "C" void XftTextExtentsUtf8(Display*, XftFont*, const FcChar8*, int n, XGlyphInfo *out) {
    *out = {};
    out->xOff = n ? 10 : 0;
}

namespace {
template<class F> void rejected(F action) {
    try { action(); } catch (const std::exception&) { return; }
    throw std::runtime_error("Expected failure");
}

int helper(int argc) {
    if (argc != 1 || getenv("ONE_PUBLIC_ASSISTANT")) return 2;
    string line, extra, response;
    if (!getline(cin,line) || getline(cin,extra) || line.find("\"event\":\"user\"") == string::npos) return 3;
    auto has = [&](const char* s){ return line.find(s) != string::npos; };
    if (has("draftOpen")) {
        if (has("Synthetic draft") || has("Sample source")) return 4;
        response = has("app feature") ? "APP" : "EDIT";
    } else if (has("app feature")) {
        if (has("Synthetic draft") || !has("Sample source")) return 5;
        response = "Proposal";
    } else {
        if (!has("Synthetic draft") || has("Sample source")) return 6;
        response = "Example";
    }
    cout << "{\"event\":\"result\",\"result\":{\"status\":\"SUCCESS\",\"response\":"
         << one::jsonString(response) << "}}\n";
    return 0;
}

void finish(Pane &p) {
    for (int i=0; i<500 && agent.pid; ++i) {
        receiveReply();
        if (agent.pid) usleep(10000);
    }
    if (agent.pid || p.reply.empty()) throw runtime_error("Helper test failed. " + p.message);
    preview(p,p.replyKind);
}

void exercise(const fs::path& home, const fs::path& executable) {
    setenv("HOME",home.c_str(),1);
    for (auto k : {"ONE_PUBLIC_SYNC_DIR","ONE_PUBLIC_SOURCE","ONE_PUBLIC_ASSISTANT",
                   "ONE_PUBLIC_GLOBAL_SHORTCUT","XDG_DATA_HOME"}) unsetenv(k);
    assert(!globalShortcut() && syncDirectory().empty());
    assert(libraryDirectory() == home/".local/share/OnePublic");
    setenv("XDG_DATA_HOME",home.c_str(),1);
    setenv("ONE_PUBLIC_GLOBAL_SHORTCUT","1",1);
    assert(globalShortcut() && libraryDirectory() == home/"OnePublic");
    setenv("ONE_PUBLIC_SYNC_DIR","relative",1);
    rejected([]{ syncDirectory(); });
    unsetenv("ONE_PUBLIC_SYNC_DIR");
    library = make_unique<one::Library>(libraryDirectory(),syncDirectory());
    assert(plain("\xef\xbb\xbfKävely\r\n東京\r") == "Kävely\n東京\n");
    rejected([]{ plain("\xf4\x90\x80\x80"); });
    rejected([]{ plain(string("a\0b",3)); });
    Buffer b{"Kävely rannalla.\nToinen rivi.\n\nLoppu."};
    b.go(1); b.clicks(2); assert(b.selection()=="Kävely");
    b.go(1); b.clicks(3); assert(b.selection()=="Kävely rannalla.");
    b.go(4); b.clicks(4); assert(b.selection()=="Kävely rannalla.\nToinen rivi.");
    b.go(1); b.clicks(5); assert(b.selection()==b.text);
    b.go(3); assert(b.step(false,false)==1);

    auto &p = panes[0];
    p.win = 1;
    replace(p,"Synthetic draft");
    p.draft.selectAll(); replace(p,"");
    save(p);
    assert(library->history(p.id).size()==2);
    load(p); openNote(p); undo(p,false);
    assert(p.draft.text=="Synthetic draft");
    save(p);
    fs::rename(libraryDirectory()/"Revisions",home/"parked");
    replace(p,"!");
    rejected([&]{ reset(p,Home); });
    assert(p.dirty && p.draft.text=="Synthetic draft!");
    fs::rename(home/"parked",libraryDirectory()/"Revisions");
    undo(p,false); save(p);
    filePrompt(p,Export); p.field.text=(home/"export").string(); submit(p);
    assert(readFile(home/"export.txt") == "Synthetic draft");
    filePrompt(p,Export); p.field.text=(home/"export").string();
    rejected([&]{ submit(p); }); cancel(p);
    fs::create_symlink(home/"export.txt",home/"alias");
    rejected([&]{ readFile(home/"alias"); });
    rejected([&]{ one::linux_agent::readLocal(home/"export.txt",4); });
    if (mkfifo((home/"fifo").c_str(),0600)) throw runtime_error("mkfifo failed");
    rejected([&]{ readFile(home/"fifo"); });
    one::exportText(home/"A B","One");
    assert(files("file://"+home.string()+"/A%20B\r\nfile://"+home.string()+"/export.txt\r\n")
        == "One\nSynthetic draft");

    p.draft.go(0); p.draft.go(9,true);
    ask(p); replace(p,"word count"); sendRequest(p);
    assert(!agent.pid && p.draft.text=="1 word in the selection.");
    dismiss(p);
    ask(p); replace(p,"rewrite");
    rejected([&]{ sendRequest(p); });
    setenv("ONE_PUBLIC_ASSISTANT","relative",1);
    rejected([&]{ sendRequest(p); });
    auto program = home/"helper program";
    fs::create_symlink(executable,program);
    setenv("ONE_PUBLIC_ASSISTANT",program.c_str(),1);
    fs::create_directory(home/"Desktop");
    for (auto name : {"Linux.cpp","LinuxAgent.hpp","Offers.hpp","One.cpp","One.hpp"})
        one::exportText(home/"Desktop"/name,"Sample source");
    setenv("ONE_PUBLIC_SOURCE",home.c_str(),1);
    sendRequest(p); finish(p);
    assert(applicable(p)); dismiss(p,true);
    assert(p.draft.text=="Example draft");
    undo(p,false);
    assert(p.draft.text=="Synthetic draft");
    ask(p); replace(p,"app feature"); sendRequest(p); finish(p);
    assert(!applicable(p) && p.draft.text=="Proposal");
    dismiss(p);
    ask(p); replace(p,"rewrite"); sendRequest(p);
    p.draft.go(p.draft.text.size()); replace(p,"!");
    finish(p);
    assert(!applicable(p)); dismiss(p,true);
    assert(p.preview==Suggestion); dismiss(p);
    assert(p.draft.text=="Synthetic draft!");
    library.reset();
}
} // namespace

int main(int argc, char **argv) {
    if (fs::path(argv[0]).filename()=="helper program") return helper(argc);
    if (!setlocale(LC_CTYPE,"C.UTF-8")) setlocale(LC_CTYPE,"en_US.UTF-8");
    auto path = (fs::temp_directory_path()/"OnePublic-test.XXXXXX").string();
    if (!mkdtemp(path.data())) return 1;
    try {
        exercise(path,fs::canonical(argv[0]));
        fs::remove_all(path);
        cout << "Linux editor checks passed\n";
    } catch (const exception &e) {
        cerr << e.what() << '\n';
        return 1;
    }
}
