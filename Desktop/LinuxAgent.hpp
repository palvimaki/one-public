#pragma once
#include "Offers.hpp"
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <fcntl.h>
#include <memory>
#include <signal.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

namespace one {
namespace linux_agent {
namespace fs = std::filesystem;
using File = std::unique_ptr<FILE, decltype(&fclose)>;

// Inspect the opened file. A FIFO must never block the editor, and a growing
// file must never turn a bounded import into an unbounded allocation.
inline std::string readLocal(const fs::path& path, size_t limit) {
    int fd = open(path.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) throw std::runtime_error("Choose a readable local file, not a link");
    File input(fdopen(fd, "rb"), fclose);
    if (!input) { close(fd); throw std::runtime_error("Cannot open file"); }
    struct stat info{};
    if (fstat(fd, &info) || !S_ISREG(info.st_mode) || info.st_size < 0 || uintmax_t(info.st_size) > limit)
        throw std::runtime_error("Choose a smaller regular text file");
    std::string text(size_t(info.st_size), '\0');
    if (fread(text.data(), 1, text.size(), input.get()) != text.size() ||
        fgetc(input.get()) != EOF || ferror(input.get()))
        throw std::runtime_error("Cannot read file or size changed");
    return text;
}

inline std::string source(fs::path root) {
    if (!root.is_absolute() || fs::is_symlink(root))
        throw std::runtime_error("Set ONE_PUBLIC_SOURCE to an absolute source folder");
    if (fs::is_directory(root/"Desktop")) root /= "Desktop";
    if (fs::is_symlink(root)) throw std::runtime_error("Choose a local source folder");
    std::string source;
    for (auto name : {"Linux.cpp","LinuxAgent.hpp","Offers.hpp","One.cpp","One.hpp"}) {
        auto text = readLocal(root/name, 1024*1024);
        validateUTF8(text);
        source += std::string("\nFile ") + name + "\n" + text;
    }
    return source;
}

// Only an explicitly trusted helper. Restricted environment, no shell or
// command-line text. The executable still has the user's account permissions.
struct Job {
    using Clock = std::chrono::steady_clock;
    static constexpr long limit = 16*1024*1024;
    pid_t pid = 0;
    File output{nullptr, fclose};
    Clock::time_point deadline;

    void stop() {
        if (!pid) return;
        kill(pid, SIGKILL);
        while (waitpid(pid, nullptr, 0) < 0 && errno == EINTR) {}
        pid = 0;
        output.reset();
    }
    ~Job() { stop(); }

    void start(const fs::path& cli, const fs::path& home, const std::string& payload) {
        if (pid) throw std::runtime_error("Assistant is still working");
        if (!cli.is_absolute() || !fs::is_regular_file(cli) || access(cli.c_str(),X_OK))
            throw std::runtime_error("Set ONE_PUBLIC_ASSISTANT to an absolute executable path");
        File input(std::tmpfile(),fclose);
        output.reset(std::tmpfile());
        if (!input || !output || fwrite(payload.data(),1,payload.size(),input.get()) != payload.size()
            || fflush(input.get()) || fseek(input.get(),0,SEEK_SET))
            throw std::runtime_error("Cannot prepare the request");
        std::string userHome = "HOME=" + home.string();
        const char* environment[] = {userHome.c_str(),"PATH=/usr/bin:/bin","LANG=C.UTF-8",nullptr};
        deadline = Clock::now() + std::chrono::minutes(5);
        pid = fork();
        if (pid < 0) {
            pid = 0;
            throw std::runtime_error("Cannot start assistant");
        }
        if (pid) return;
        // Move both streams above stderr even when launched with closed descriptors.
        int in = fcntl(fileno(input.get()), F_DUPFD_CLOEXEC, 3);
        int out = fcntl(fileno(output.get()), F_DUPFD_CLOEXEC, 3);
        fclose(input.release());
        fclose(output.release());
        rlimit cap{limit,limit};
        if (in < 0 || out < 0 || chdir("/") || setrlimit(RLIMIT_FSIZE,&cap) ||
            dup2(in,0) < 0 || dup2(out,1) < 0) _exit(126);
        close(2);
        if (open("/dev/null",O_WRONLY) != 2) _exit(126);
        execle(cli.c_str(),cli.c_str(),static_cast<char*>(nullptr),environment);
        _exit(127);
    }
    std::optional<std::string> pollReply() {
        if (!pid) return {};
        int code = 0;
        auto id = waitpid(pid,&code,WNOHANG);
        if (!id || (id < 0 && errno == EINTR)) {
            if (Clock::now() < deadline) return {};
            stop();
            throw std::runtime_error("Assistant timed out");
        }
        pid = 0;
        File result = std::move(output);
        if (id < 0 || !WIFEXITED(code) || WEXITSTATUS(code) || fseek(result.get(),0,SEEK_END))
            throw std::runtime_error("Assistant failed. Check the configured program");
        auto n = ftell(result.get());
        if (n <= 0 || n > limit || fseek(result.get(),0,SEEK_SET))
            throw std::runtime_error("Incomplete or oversized reply");
        std::string stream(size_t(n),'\0');
        if (fread(stream.data(),1,stream.size(),result.get()) != stream.size())
            throw std::runtime_error("Cannot read the reply");
        validateUTF8(stream);
        return answer(stream);
    }
};
} // namespace linux_agent
} // namespace one
