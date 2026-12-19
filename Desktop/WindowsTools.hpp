// Included by Windows.cpp in its private namespace. Only the executable name
// travels on the command line. Send the actual request through a pipe.
namespace tools {
struct Handle {
    HANDLE value{};
    Handle() = default;
    Handle(const Handle&) = delete;
    Handle& operator=(const Handle&) = delete;
    void close() {
        if (value && value != INVALID_HANDLE_VALUE) CloseHandle(value);
        value = nullptr;
    }
    ~Handle() { close(); }
};

struct WorkingFolder {
    fs::path path = fs::temp_directory_path() / (L"OnePublic-" + wide(one::uuid()));
    WorkingFolder() {
        if (!fs::create_directory(path)) throw std::runtime_error("Cannot create the temporary workspace.");
    }
    ~WorkingFolder() {
        std::error_code ec;
        fs::remove(path, ec); // never recursively remove material left by another program
    }
};

fs::path executable() {
    auto path = configured(L"ONE_PUBLIC_ASSISTANT");
    if (_wcsicmp(path.extension().c_str(), L".exe") || !fs::is_regular_file(path))
        throw std::runtime_error("Word counts work locally. For other requests set ONE_PUBLIC_ASSISTANT to the full path of a trusted helper .exe and restart One Public.");
    return path;
}

// No directory traversal, linked files, private notes, settings or arbitrary attachments.
string sources() {
    auto root = configured(L"ONE_PUBLIC_SOURCE");
    if (root.empty()) return {};
    auto desktop = fs::canonical(root) / L"Desktop";
    if (fs::canonical(desktop) != desktop || (GetFileAttributesW(desktop.c_str()) & FILE_ATTRIBUTE_REPARSE_POINT))
        throw std::runtime_error("ONE_PUBLIC_SOURCE must contain a real Desktop folder.");
    string context;
    for (auto name : {"Windows.cpp", "WindowsTools.hpp", "Windows.rc", "One.cpp", "One.hpp", "Offers.hpp"}) {
        auto file = desktop / name;
        if (!fs::is_regular_file(fs::symlink_status(file)) || fs::canonical(file) != file ||
            (GetFileAttributesW(file.c_str()) & FILE_ATTRIBUTE_REPARSE_POINT) ||
            fs::hard_link_count(file) != 1 || fs::file_size(file) > 512 * 1024)
            throw std::runtime_error("Check the Windows sources under ONE_PUBLIC_SOURCE.");
        context += string("\nDesktop/") + name + "\n" + bytes(normalize(readText(file), L'\n'));
    }
    return context;
}

using Stop = std::shared_ptr<std::atomic_bool>;

void check(bool ok) {
    if (!ok) throw std::runtime_error("The assistant could not finish. Check your configured helper.");
}

string run(const fs::path& exe, const string& input, const Stop& stop) {
    WorkingFolder folder;
    Handle job, writer, reader, process, thread;
    job.value = CreateJobObjectW(nullptr, nullptr);
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION policy{};
    policy.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    check(SetInformationJobObject(job.value, JobObjectExtendedLimitInformation, &policy, sizeof(policy)));

    // Separate application name prevents path searching. Quote argv[0] for paths with spaces.
    wstring command = L"\"" + exe.native() + L"\"";
    {
        Handle inputRead, outputWrite, errors;
        SECURITY_ATTRIBUTES attr{sizeof(SECURITY_ATTRIBUTES), nullptr, TRUE};
        check(CreatePipe(&inputRead.value, &writer.value, &attr, 0));
        check(CreatePipe(&reader.value, &outputWrite.value, &attr, 0));
        check(SetHandleInformation(writer.value, HANDLE_FLAG_INHERIT, 0));
        check(SetHandleInformation(reader.value, HANDLE_FLAG_INHERIT, 0));
        errors.value = CreateFileW(L"NUL", GENERIC_WRITE, FILE_SHARE_WRITE | FILE_SHARE_READ,
                                   &attr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
        check(errors.value != INVALID_HANDLE_VALUE);
        // Inherit exactly these three handles, even if another window asks concurrently.
        SIZE_T size = 0;
        InitializeProcThreadAttributeList(nullptr, 1, 0, &size);
        std::vector<BYTE> storage(size);
        STARTUPINFOEXW startup{};
        startup.lpAttributeList = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(storage.data());
        check(InitializeProcThreadAttributeList(startup.lpAttributeList, 1, 0, &size));
        using Attributes = std::remove_pointer_t<LPPROC_THREAD_ATTRIBUTE_LIST>;
        std::unique_ptr<Attributes, decltype(&DeleteProcThreadAttributeList)>
            attributes(startup.lpAttributeList, DeleteProcThreadAttributeList);
        HANDLE handles[] = {inputRead.value, outputWrite.value, errors.value};
        check(UpdateProcThreadAttribute(attributes.get(), 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
                                        handles, sizeof(handles), nullptr, nullptr));
        auto& info = startup.StartupInfo;
        info.cb = sizeof(startup);
        info.dwFlags = STARTF_USESTDHANDLES;
        info.hStdInput = inputRead.value;
        info.hStdOutput = outputWrite.value;
        info.hStdError = errors.value;
        PROCESS_INFORMATION pi{};
        check(!*stop && CreateProcessW(exe.c_str(), command.data(), nullptr, nullptr, TRUE,
            CREATE_NO_WINDOW | CREATE_SUSPENDED | EXTENDED_STARTUPINFO_PRESENT,
            nullptr, folder.path.c_str(), &info, &pi));
        process.value = pi.hProcess;
        thread.value = pi.hThread;
        if (!AssignProcessToJobObject(job.value, process.value)) {
            TerminateProcess(process.value, 1); // only our own suspended child
            check(false);
        }
        check(ResumeThread(thread.value) != DWORD(-1));
    }

    // Write and drain concurrently. Closing the job interrupts a blocked write on cancellation.
    auto send = std::async(std::launch::async, [&] {
        DWORD n = 0;
        bool sent = WriteFile(writer.value, input.data(), DWORD(input.size()), &n, nullptr) && n == input.size();
        writer.close();
        return sent;
    });
    string output;
    try {
        auto deadline = GetTickCount64() + 315000;
        for (;;) {
            check(!*stop && GetTickCount64() < deadline);
            DWORD ready = 0;
            if (!PeekNamedPipe(reader.value, nullptr, 0, nullptr, &ready, nullptr)) break;
            if (!ready) {
                if (WaitForSingleObject(process.value, 25) == WAIT_OBJECT_0) {
                    if (!PeekNamedPipe(reader.value, nullptr, 0, nullptr, &ready, nullptr) || !ready) break;
                }
                continue;
            }
            char chunk[16384];
            DWORD n = 0;
            check(ReadFile(reader.value, chunk, std::min(ready, DWORD(sizeof(chunk))), &n, nullptr) && n);
            check(output.size() + n <= 32 * 1024 * 1024);
            output.append(chunk, n);
        }
        DWORD status = 1;
        check(WaitForSingleObject(process.value, 2000) == WAIT_OBJECT_0 &&
            GetExitCodeProcess(process.value, &status) && !status);
    } catch (...) {
        job.close();
        throw;
    }
    job.close();
    check(send.get());
    return one::answer(output);
}
} // namespace tools

struct Panel {
    int mode{};
    HWND dialog{};
    Window* owner{};
    wstring snapshot;
    CHARRANGE target{};
    unsigned long long generation{};
    tools::Stop stop;
    std::future<one::Step> reply;
    bool draftOpen{}, editable{}, whole{};
    void launch();
    void preview(bool chat);
    void finish();
    void apply();
    void showText(const wstring& text);
    static INT_PTR CALLBACK proc(HWND h, UINT m, WPARAM w, LPARAM l);
};

void Panel::showText(const wstring& text) {
    wstring display;
    for (auto c : normalize(text, L'\n')) {
        if (c == L'\n') display += L'\r';
        display += c;
    }
    if (!SetDlgItemTextW(dialog, 305, display.c_str()) ||
        GetWindowTextLengthW(GetDlgItem(dialog, 305)) != int(display.size()))
        throw std::runtime_error("Cannot display the entire response.");
    EnableWindow(GetDlgItem(dialog, 306), !display.empty());
}

void Panel::preview(bool chat) {
    string original = bytes(normalize(snapshot, L'\n'));
    auto text = wide(chat ? one::whatsapp(original) : one::xPost(original));
    auto count = std::count_if(text.begin(), text.end(), [](wchar_t c) { return !IS_LOW_SURROGATE(c); });
    showText(text);
    wstring caption = chat ? L"WhatsApp with backticks" : L"X preview";
    caption += L"     " + std::to_wstring(count) + L" characters";
    SetDlgItemTextW(dialog, 301, caption.c_str());
}

void Panel::launch() {
    if (reply.valid()) return;
    wchar_t prompt[8193]{};
    GetDlgItemTextW(dialog, 302, prompt, 8193);
    if (draftOpen && (generation != owner->generation || owner->page != Page::Write || richText(owner->edit) != snapshot))
        throw std::runtime_error("Your draft changed. Reopen Ask.");
    if (target.cpMin < 0 || target.cpMax < target.cpMin || size_t(target.cpMax) > snapshot.size())
        throw std::runtime_error("Select text in the draft and reopen Ask.");
    auto selected = snapshot.substr(target.cpMin, target.cpMax - target.cpMin);
    one::Question question{bytes(prompt), bytes(normalize(selected, L'\n')), draftOpen};
    editable = false;
    stop = std::make_shared<std::atomic_bool>(false);
    std::packaged_task<one::Step()> task([question, draft = bytes(normalize(snapshot, L'\n')), cancel = stop] {
        auto step = question.plan(draft, tools::sources);
        if (step.kind == one::Kind::Done) return step;
        auto exe = tools::executable();
        auto decision = tools::run(exe, step.value, cancel);
        tools::check(!*cancel);
        step = question.plan(draft, tools::sources, decision);
        if (step.kind != one::Kind::Done) step.value = tools::run(exe, step.value, cancel);
        return step;
    });
    auto pending = task.get_future();
    std::thread(std::move(task)).detach();
    reply = std::move(pending);
    showText(L"");
    EnableWindow(GetDlgItem(dialog, 307), FALSE);
    EnableWindow(GetDlgItem(dialog, 303), FALSE);
    EnableWindow(GetDlgItem(dialog, 302), FALSE);
    SetDlgItemTextW(dialog, 304, L"Waiting for a reply. Close to cancel.");
    SetTimer(dialog, 1, 150, nullptr);
}

void Panel::finish() {
    if (!reply.valid() || reply.wait_for(std::chrono::seconds(0)) != std::future_status::ready) return;
    KillTimer(dialog, 1);
    EnableWindow(GetDlgItem(dialog, 302), TRUE);
    EnableWindow(GetDlgItem(dialog, 303), TRUE);
    SetDlgItemTextW(dialog, 304, L"");
    auto result = reply.get();
    if (result.value.empty()) throw std::runtime_error("No reply. Your draft is unchanged.");
    showText(wide(result.value));
    bool current = owner->generation == generation;
    editable = draftOpen && result.edits() && current;
    whole = result.kind == one::Kind::EditAll || target.cpMin == target.cpMax;
    SetDlgItemTextW(dialog, 307, whole ? L"Replace draft" : L"Replace selection");
    ShowWindow(GetDlgItem(dialog, 307), editable ? SW_SHOWNA : SW_HIDE);
    EnableWindow(GetDlgItem(dialog, 307), editable);
    SetDlgItemTextW(dialog, 304, !result.edits() ? L"Answer only. Nothing changed." :
        current ? L"Review before applying." : L"Draft changed. Copy only.");
}

void Panel::apply() {
    if (!editable || reply.valid() || owner->generation != generation ||
        owner->page != Page::Write || richText(owner->edit) != snapshot)
        throw std::runtime_error("The draft changed. Ask again using the current text.");
    HWND output = GetDlgItem(dialog, 305);
    wstring result(GetWindowTextLengthW(output) + 1, 0);
    if (GetWindowTextW(output, result.data(), int(result.size())) != int(result.size() - 1))
        throw std::runtime_error("Cannot read the entire response.");
    result.pop_back();
    result = normalize(result, L'\r');
    CHARRANGE range = whole ? CHARRANGE{0, LONG(snapshot.size())} : target;
    if (result.empty() || result.size() + snapshot.size() - (range.cpMax - range.cpMin) > limit)
        throw std::runtime_error("This response cannot replace the requested text.");
    if (!owner->save()) return;
    SendMessageW(owner->edit, EM_EXSETSEL, 0, LPARAM(&range));
    SendMessageW(owner->edit, EM_REPLACESEL, TRUE, LPARAM(result.c_str()));
    owner->save();
    DestroyWindow(dialog);
}

INT_PTR CALLBACK Panel::proc(HWND h, UINT m, WPARAM w, LPARAM l) {
    auto self = reinterpret_cast<Panel*>(GetWindowLongPtrW(h, DWLP_USER));
    try {
        if (m == WM_INITDIALOG) {
            self = reinterpret_cast<Panel*>(l);
            SetWindowLongPtrW(h, DWLP_USER, LONG_PTR(self));
            self->dialog = h;
            bool share = self->mode == Share;
            SetWindowTextW(h, share ? L"One Public   /   Share" : L"One Public   /   Ask");
            SendDlgItemMessageW(h, 302, EM_SETLIMITTEXT, 8192, 0);
            SendDlgItemMessageW(h, 305, EM_SETLIMITTEXT, 2 * limit, 0);
            EnableWindow(GetDlgItem(h, 306), FALSE);
            EnableWindow(GetDlgItem(h, 307), share);
            if (share) {
                ShowWindow(GetDlgItem(h, 302), SW_HIDE);
                ShowWindow(GetDlgItem(h, 304), SW_HIDE);
                SetDlgItemTextW(h, 303, L"X");
                SetDlgItemTextW(h, 307, L"WhatsApp");
                RECT r{12, 38, 333, 219};
                MapDialogRect(h, &r);
                MoveWindow(GetDlgItem(h, 305), r.left, r.top, r.right-r.left, r.bottom-r.top, TRUE);
                RECT b{12, 227, 79, 246};
                MapDialogRect(h, &b);
                MoveWindow(GetDlgItem(h, 303), b.left, b.top, b.right-b.left, b.bottom-b.top, TRUE);
                b = {82, 227, 145, 246};
                MapDialogRect(h, &b);
                MoveWindow(GetDlgItem(h, 306), b.left, b.top, b.right-b.left, b.bottom-b.top, TRUE);
                self->preview(false);
            } else {
                ShowWindow(GetDlgItem(h, 307), SW_HIDE);
                SetDlgItemTextW(h, 301, GetEnvironmentVariableW(L"ONE_PUBLIC_ASSISTANT", nullptr, 0)
                    ? L"Word count stays local. Other requests may send your prompt, full draft or configured source files to an external service."
                    : L"Try word count for a local count. Other requests need a trusted helper set in ONE_PUBLIC_ASSISTANT.");
            }
            return TRUE;
        }
        if (!self) return FALSE;
        if (m == WM_NCDESTROY) {
            if (self->stop) *self->stop = true;
            self->snapshot.clear();
            self->dialog = nullptr;
            SetWindowLongPtrW(h, DWLP_USER, 0);
            return FALSE;
        }
        if (m == WM_CLOSE) { DestroyWindow(h); return TRUE; }
        if (m == WM_TIMER) { self->finish(); return TRUE; }
        if (m == WM_COMMAND) {
            switch (LOWORD(w)) {
            case IDCANCEL: DestroyWindow(h); return TRUE;
            case 303: if (self->mode == Share) self->preview(false); else self->launch(); return TRUE;
            case 306:
                SendDlgItemMessageW(h, 305, EM_SETSEL, 0, -1);
                SendDlgItemMessageW(h, 305, WM_COPY, 0, 0);
                return TRUE;
            case 307: if (self->mode == Share) self->preview(true); else self->apply(); return TRUE;
            }
        }
        if (m == WM_CTLCOLORDLG || m == WM_CTLCOLORSTATIC || m == WM_CTLCOLOREDIT) {
            SetTextColor(HDC(w), ink);
            SetBkColor(HDC(w), paper);
            return INT_PTR(background);
        }
    } catch (const std::exception& e) {
        errorBox(h, e);
        if (m == WM_INITDIALOG) DestroyWindow(h);
        return TRUE;
    }
    return FALSE;
}

void Window::toolsPanel(int mode) {
    if (panel && panel->dialog) { SetForegroundWindow(panel->dialog); return; }
    if (mode == Share && page != Page::Write) return;
    if (page == Page::Write && !save()) return;
    panel = std::make_unique<Panel>();
    panel->owner = this;
    panel->mode = mode;
    panel->generation = generation;
    panel->draftOpen = page == Page::Write;
    if (panel->draftOpen) {
        panel->snapshot = richText(edit);
        if (mode == Ridge) SendMessageW(edit, EM_EXGETSEL, 0, LPARAM(&panel->target));
    }
    if (!CreateDialogParamW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(202), hwnd, Panel::proc, LPARAM(panel.get())))
        throw std::runtime_error("Cannot open this panel.");
}
