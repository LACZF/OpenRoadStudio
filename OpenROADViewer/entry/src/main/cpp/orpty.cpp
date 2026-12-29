// A real pty shell inside the application sandbox.
//
// The workbench used to ask a host daemon for a shell.  OHCodium/MKCode show
// that the app domain is allowed to open a pty and exec a system shell, so the
// terminal can live in the hap: openpty + fork + exec, and ArkTS polls the
// master fd.  No daemon, no network.

#include <hilog/log.h>
#include <napi/native_api.h>

#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <mutex>
#include <string>
#include <vector>

namespace {

constexpr const char *kTAG = "ORPty";
constexpr int kRunning = -2;

struct Pty {
    int master = -1;
    pid_t pid = -1;
    int status = kRunning;
    std::string pending;
};

// Try to drain queued input without blocking the ArkTS UI thread.
void flushPending(Pty &pty)
{
    while (!pty.pending.empty()) {
        const ssize_t n = write(pty.master, pty.pending.data(), pty.pending.size());
        if (n > 0) {
            pty.pending.erase(0, size_t(n));
            continue;
        }
        if (n < 0 && errno == EINTR) {
            continue;
        }
        break;
    }
}

std::mutex g_lock;
std::map<int, Pty> g_ptys;
int g_next = 1;

std::string getString(napi_env env, napi_value value)
{
    size_t len = 0;
    if (napi_get_value_string_utf8(env, value, nullptr, 0, &len) != napi_ok || len == 0) {
        return std::string();
    }
    std::vector<char> buf(len + 1, 0);
    napi_get_value_string_utf8(env, value, buf.data(), buf.size(), &len);
    return std::string(buf.data(), len);
}

// Collects the bytes of an ArrayBuffer or any typed array.
bool getBytes(napi_env env, napi_value value, const uint8_t **data, size_t *len)
{
    void *raw = nullptr;
    size_t size = 0;
    if (napi_get_arraybuffer_info(env, value, &raw, &size) == napi_ok) {
        *data = static_cast<const uint8_t *>(raw);
        *len = size;
        return true;
    }
    napi_typedarray_type type = napi_int8_array;
    void *typed = nullptr;
    size_t count = 0;
    if (napi_get_typedarray_info(env, value, &type, &count, &typed, nullptr, nullptr) == napi_ok) {
        *data = static_cast<const uint8_t *>(typed);
        *len = count;
        return true;
    }
    return false;
}

void setNonBlocking(int fd)
{
    const int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) {
        fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    }
}

// open(cols, rows, cwd, home, viewerPort, binRoot, command, runtimeRoot) -> handle, or -1
napi_value Open(napi_env env, napi_callback_info info)
{
    size_t argc = 8;
    napi_value argv[8];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t cols = 120;
    int32_t rows = 40;
    int32_t viewerPort = 0;
    if (argc < 2 || napi_get_value_int32(env, argv[0], &cols) != napi_ok
        || napi_get_value_int32(env, argv[1], &rows) != napi_ok) {
        return nullptr;
    }
    if (argc >= 5) {
        napi_get_value_int32(env, argv[4], &viewerPort);
    }
    const std::string cwd = argc >= 3 ? getString(env, argv[2]) : std::string();
    const std::string home = argc >= 4 ? getString(env, argv[3]) : std::string();
    const std::string binRoot = argc >= 6 ? getString(env, argv[5]) : std::string();
    const std::string command = argc >= 7 ? getString(env, argv[6]) : std::string();
    const std::string runtimeRoot = argc >= 8 ? getString(env, argv[7]) : std::string();

    int master = posix_openpt(O_RDWR | O_NOCTTY | O_CLOEXEC);
    if (master < 0) {
        OH_LOG_Print(LOG_APP, LOG_ERROR, 0, kTAG, "posix_openpt failed errno=%{public}d", errno);
        napi_value out = nullptr;
        napi_create_int32(env, -1, &out);
        return out;
    }
    if (grantpt(master) != 0 || unlockpt(master) != 0) {
        OH_LOG_Print(LOG_APP, LOG_ERROR, 0, kTAG, "grant/unlock failed errno=%{public}d", errno);
        close(master);
        napi_value out = nullptr;
        napi_create_int32(env, -1, &out);
        return out;
    }
    fcntl(master, F_SETFD, FD_CLOEXEC);
    const char *slaveName = ptsname(master);
    const int slave = slaveName == nullptr ? -1 : open(slaveName, O_RDWR | O_NOCTTY | O_CLOEXEC);
    if (slave >= 0) {
        fcntl(slave, F_SETFD, FD_CLOEXEC);
    }
    if (slave < 0) {
        OH_LOG_Print(LOG_APP, LOG_ERROR, 0, kTAG, "open slave failed errno=%{public}d", errno);
        close(master);
        napi_value out = nullptr;
        napi_create_int32(env, -1, &out);
        return out;
    }
    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_col = uint16_t(cols);
    ws.ws_row = uint16_t(rows);
    ioctl(slave, TIOCSWINSZ, &ws);

    // Build everything the child needs before fork: after fork only
    // async-signal-safe calls are allowed.
    // HOME is the granted home folder (or the sandbox when not granted).  The
    // paths below let zsh source ~/.zshrc and pick up the user's tool dirs.
    std::string homeDir = home;
    std::string sHome = "HOME=" + homeDir;
    std::string sPath = "PATH=";
    const char *inheritedPath = getenv("PATH");
    if (inheritedPath != nullptr && inheritedPath[0] != '\0') {
        sPath += std::string(inheritedPath) + ":";
    }
    sPath += "/system/bin:/system/usr/bin:/usr/bin:/bin:/usr/local/bin:"
             "/data/app/bin:";
    if (!homeDir.empty()) {
        sPath += homeDir + "/.harmonybrew/bin:"
                 + homeDir + "/.local/bin:"
                 + homeDir + "/usr/local/bin:"
                 + homeDir + "/npm/bin:"
                 + homeDir + "/bin:";
    }
    sPath += "/storage/Users/currentUser/.harmonybrew/bin:"
             "/storage/Users/currentUser/.local/bin:"
             "/storage/Users/currentUser/bin";
    if (!binRoot.empty()) {
        sPath = "PATH=" + binRoot + "/bin:" + sPath.substr(5);
    }
    if (!runtimeRoot.empty()) {
        sPath = "PATH=" + runtimeRoot + "/bin:" + sPath.substr(5);
    }
    std::string sEnv = "ENV=" + homeDir + "/.zshrc";
    std::string sPort = "OPENROAD_VIEWER_PORT=" + std::to_string(viewerPort > 0 ? viewerPort : 45678);
    std::string sShell = "SHELL=" + (binRoot.empty() ? std::string("/system/bin/sh") : binRoot + "/bin/zsh");
    std::string sModulePath = "MODULE_PATH=" + binRoot + "/lib";
    std::string ldDirs;
    if (!runtimeRoot.empty()) {
        ldDirs += runtimeRoot + "/lib";
    }
    if (!binRoot.empty()) {
        if (!ldDirs.empty()) {
            ldDirs += ":";
        }
        ldDirs += binRoot + "/lib";
    }
    if (ldDirs.empty()) {
        ldDirs = "/system/lib64";
    }
    std::string sLdPath = "LD_LIBRARY_PATH=" + ldDirs;
    std::string sGitExec = "GIT_EXEC_PATH=" + binRoot + "/libexec/git-core";
    std::string sGitTpl = "GIT_TEMPLATE_DIR=" + binRoot + "/share/git-core/templates";
    std::string sZdot = "ZDOTDIR=" + binRoot + "/zdotdir";
    std::string sPythonHome = "PYTHONHOME=" + runtimeRoot + "/python";
    std::string sPythonPath = "PYTHONPATH=" + runtimeRoot
        + "/python/lib/python3.15:" + runtimeRoot + "/python/lib/python3.15/site-packages";
    std::string sQtPlugins = "QT_PLUGIN_PATH=" + runtimeRoot + "/plugins";
    std::string sQtPlatformPlugins = "QT_QPA_PLATFORM_PLUGIN_PATH=" + runtimeRoot + "/plugins/platforms";
    std::vector<std::string> envStore;
    envStore.push_back(sHome);
    envStore.push_back(sPath);
    envStore.push_back("TERM=xterm-256color");
    envStore.push_back("COLORTERM=truecolor");
    envStore.push_back("LANG=C.UTF-8");
    envStore.push_back(sPort);
    envStore.push_back("OPENROAD_USE_VIEWER=1");
    envStore.push_back(sEnv);
    envStore.push_back(sShell);
    envStore.push_back("USER=currentUser");
    envStore.push_back("LOGNAME=currentUser");
    if (!binRoot.empty()) {
        envStore.push_back(sModulePath);
        envStore.push_back(sGitExec);
        envStore.push_back(sGitTpl);
        envStore.push_back(sZdot);
    }
    if (!runtimeRoot.empty() || !binRoot.empty()) {
        envStore.push_back(sLdPath);
    }
    if (!runtimeRoot.empty()) {
        envStore.push_back(sPythonHome);
        envStore.push_back(sPythonPath);
        envStore.push_back(sQtPlugins);
        envStore.push_back(sQtPlatformPlugins);
        envStore.push_back("QT_QPA_FONTDIR=/system/fonts");
        envStore.push_back("OPENROAD_EXE=" + runtimeRoot + "/bin/openroad");
        envStore.push_back("OPENSTA_EXE=" + runtimeRoot + "/bin/sta");
        envStore.push_back("YOSYS_EXE=" + runtimeRoot + "/bin/yosys");
        envStore.push_back("PYTHON_EXE=" + runtimeRoot + "/bin/python3");
        envStore.push_back("FLOW_HOME=" + runtimeRoot + "/flow");
    }
    std::vector<char *> envp;
    for (auto &s : envStore) {
        envp.push_back(const_cast<char *>(s.c_str()));
    }
    envp.push_back(nullptr);
    std::string zshPath = binRoot.empty() ? std::string() : binRoot + "/bin/zsh";
    char *cwdPtr = cwd.empty() ? nullptr : const_cast<char *>(cwd.c_str());
    char *homePtr = homeDir.empty() ? nullptr : const_cast<char *>(homeDir.c_str());
    char *binPtr = binRoot.empty() ? nullptr : const_cast<char *>(binRoot.c_str());
    char *zshArgv[] = {const_cast<char *>("zsh"), const_cast<char *>("-l"),
                       const_cast<char *>("-i"), nullptr};
    char *shArgv[] = {const_cast<char *>("sh"), const_cast<char *>("-l"),
                      const_cast<char *>("-i"), nullptr};
    char *cmdPtr = command.empty() ? nullptr : const_cast<char *>(command.c_str());
    char *zshCmdArgv[] = {const_cast<char *>("zsh"), const_cast<char *>("-l"),
                          const_cast<char *>("-i"), const_cast<char *>("-c"),
                          cmdPtr, nullptr};
    char *shCmdArgv[] = {const_cast<char *>("sh"), const_cast<char *>("-l"),
                         const_cast<char *>("-i"), const_cast<char *>("-c"),
                         cmdPtr, nullptr};

    pid_t pid = fork();
    if (pid < 0) {
        OH_LOG_Print(LOG_APP, LOG_ERROR, 0, kTAG, "fork failed errno=%{public}d", errno);
        close(slave);
        close(master);
        napi_value out = nullptr;
        napi_create_int32(env, -1, &out);
        return out;
    }
    if (pid == 0) {
        setsid();
        ioctl(slave, TIOCSCTTY, 0);
        dup2(slave, STDIN_FILENO);
        dup2(slave, STDOUT_FILENO);
        dup2(slave, STDERR_FILENO);
        if (slave > STDERR_FILENO) {
            close(slave);
        }
        close(master);
        if (cwdPtr != nullptr && chdir(cwdPtr) != 0) {
            if (homePtr != nullptr && chdir(homePtr) != 0 && binPtr != nullptr) {
                chdir(binPtr);
            }
        }
        // Packaged zsh first: as an interactive login shell it reads ~/.zshrc,
        // which is where the user's PATH additions live.
        char **zargv = cmdPtr != nullptr ? zshCmdArgv : zshArgv;
        char **sargv = cmdPtr != nullptr ? shCmdArgv : shArgv;
        if (!zshPath.empty()) {
            execve(zshPath.c_str(), zargv, envp.data());
        }
        execve("/usr/local/bin/zsh", zargv, envp.data());
        execve("/usr/bin/zsh", zargv, envp.data());
        execve("/bin/zsh", zargv, envp.data());
        execve("/system/bin/zsh", zargv, envp.data());
        execve("/system/bin/sh", sargv, envp.data());
        _exit(127);
    }
    close(slave);
    setNonBlocking(master);

    int handle = 0;
    {
        std::lock_guard<std::mutex> lock(g_lock);
        handle = g_next++;
        Pty pty;
        pty.master = master;
        pty.pid = pid;
        g_ptys[handle] = pty;
    }
    OH_LOG_Print(LOG_APP, LOG_INFO, 0, kTAG, "opened handle=%{public}d pid=%{public}d %{public}dx%{public}d cwd=%{public}s",
                 handle, pid, cols, rows, cwd.c_str());
    napi_value out = nullptr;
    napi_create_int32(env, handle, &out);
    return out;
}

// read(handle) -> ArrayBuffer with pending bytes, or null.
napi_value Read(napi_env env, napi_callback_info info)
{
    napi_value nullValue = nullptr;
    napi_get_null(env, &nullValue);
    size_t argc = 1;
    napi_value argv[1];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t handle = -1;
    if (argc < 1 || napi_get_value_int32(env, argv[0], &handle) != napi_ok) {
        return nullValue;
    }
    int fd = -1;
    {
        std::lock_guard<std::mutex> lock(g_lock);
        auto it = g_ptys.find(handle);
        if (it == g_ptys.end()) {
            return nullValue;
        }
        flushPending(it->second);
        fd = it->second.master;
    }
    uint8_t buf[16384];
    const ssize_t n = read(fd, buf, sizeof(buf));
    if (n <= 0) {
        return nullValue;
    }
    void *data = nullptr;
    napi_value out = nullptr;
    if (napi_create_arraybuffer(env, size_t(n), &data, &out) == napi_ok && data != nullptr) {
        memcpy(data, buf, size_t(n));
        return out;
    }
    return nullValue;
}

// write(handle, bytes) -> bytes written
napi_value Write(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value argv[2];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t handle = -1;
    const uint8_t *data = nullptr;
    size_t len = 0;
    if (argc < 2 || napi_get_value_int32(env, argv[0], &handle) != napi_ok
        || !getBytes(env, argv[1], &data, &len)) {
        return nullptr;
    }
    {
        std::lock_guard<std::mutex> lock(g_lock);
        auto it = g_ptys.find(handle);
        if (it == g_ptys.end()) {
            return nullptr;
        }
        it->second.pending.append(reinterpret_cast<const char *>(data), len);
        flushPending(it->second);
    }
    napi_value out = nullptr;
    napi_create_int32(env, int32_t(len), &out);
    return out;
}

// resize(handle, cols, rows)
napi_value Resize(napi_env env, napi_callback_info info)
{
    size_t argc = 3;
    napi_value argv[3];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t handle = -1;
    int32_t cols = 0;
    int32_t rows = 0;
    if (argc < 3 || napi_get_value_int32(env, argv[0], &handle) != napi_ok
        || napi_get_value_int32(env, argv[1], &cols) != napi_ok
        || napi_get_value_int32(env, argv[2], &rows) != napi_ok) {
        return nullptr;
    }
    std::lock_guard<std::mutex> lock(g_lock);
    auto it = g_ptys.find(handle);
    if (it == g_ptys.end()) {
        return nullptr;
    }
    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_col = uint16_t(cols);
    ws.ws_row = uint16_t(rows);
    ioctl(it->second.master, TIOCSWINSZ, &ws);
    return nullptr;
}

// exited(handle) -> exit code, or -1 while the shell is still running.
napi_value Exited(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t handle = -1;
    if (argc < 1 || napi_get_value_int32(env, argv[0], &handle) != napi_ok) {
        return nullptr;
    }
    int code = -1;
    std::lock_guard<std::mutex> lock(g_lock);
    auto it = g_ptys.find(handle);
    if (it == g_ptys.end()) {
        napi_value out = nullptr;
        napi_create_int32(env, -1, &out);
        return out;
    }
    if (it->second.status == kRunning) {
        int status = 0;
        const pid_t r = waitpid(it->second.pid, &status, WNOHANG);
        if (r == it->second.pid) {
            if (WIFEXITED(status)) {
                it->second.status = WEXITSTATUS(status);
            } else if (WIFSIGNALED(status)) {
                it->second.status = 128 + WTERMSIG(status);
            } else {
                it->second.status = -1;
            }
        }
    }
    if (it->second.status != kRunning) {
        code = it->second.status;
    }
    napi_value out = nullptr;
    napi_create_int32(env, code, &out);
    return out;
}

// close(handle)
napi_value Close(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t handle = -1;
    if (argc < 1 || napi_get_value_int32(env, argv[0], &handle) != napi_ok) {
        return nullptr;
    }
    Pty pty;
    {
        std::lock_guard<std::mutex> lock(g_lock);
        auto it = g_ptys.find(handle);
        if (it == g_ptys.end()) {
            return nullptr;
        }
        pty = it->second;
        g_ptys.erase(it);
    }
    if (pty.pid > 0) {
        kill(pty.pid, SIGKILL);
        int status = 0;
        waitpid(pty.pid, &status, 0);
    }
    if (pty.master >= 0) {
        close(pty.master);
    }
    return nullptr;
}


napi_value Chmod(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value argv[2];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t mode = 0;
    if (argc < 2 || napi_get_value_int32(env, argv[1], &mode) != napi_ok) {
        return nullptr;
    }
    const std::string path = getString(env, argv[0]);
    int rc = -1;
    if (!path.empty()) {
        rc = chmod(path.c_str(), static_cast<mode_t>(mode));
    }
    napi_value out = nullptr;
    napi_create_int32(env, rc, &out);
    return out;
}

// run(cwd, argsBlob, binRoot, home, timeoutMs) -> ArrayBuffer
// Header: i32 status, u32 stdoutLen, u32 stderrLen; then stdout, stderr.
// argsBlob is the argument list joined with '\n'.
struct GitRunOutcome {
    bool ok = false;
    int code = -1;
    std::string out;
    std::string err;
};

GitRunOutcome runGitProcess(const std::string &cwd, const std::string &argsBlob,
                            const std::string &binRoot, const std::string &home,
                            int32_t timeoutMs)
{
    GitRunOutcome res;
    const std::string gitPath = binRoot + "/bin/git";
    std::vector<std::string> argStore;
    argStore.push_back("git");
    size_t start = 0;
    while (start <= argsBlob.size()) {
        size_t end = argsBlob.find('\n', start);
        if (end == std::string::npos) {
            end = argsBlob.size();
        }
        argStore.push_back(argsBlob.substr(start, end - start));
        if (end == argsBlob.size()) {
            break;
        }
        start = end + 1;
    }
    std::vector<char *> childArgv;
    for (auto &a : argStore) {
        childArgv.push_back(const_cast<char *>(a.c_str()));
    }
    childArgv.push_back(nullptr);

    std::string sPath = "PATH=" + binRoot + "/bin:/system/bin:/usr/bin:/bin";
    std::string sHome = "HOME=" + home;
    std::string sGitExec = "GIT_EXEC_PATH=" + binRoot + "/libexec/git-core";
    std::string sGitTpl = "GIT_TEMPLATE_DIR=" + binRoot + "/share/git-core/templates";
    std::string sLdPath = "LD_LIBRARY_PATH=" + binRoot + "/lib";
    std::vector<std::string> envStore = {
        sPath, sHome, "LANG=C", "LC_ALL=C", "GIT_TERMINAL_PROMPT=0",
        "GIT_OPTIONAL_LOCKS=0", sGitExec, sGitTpl, sLdPath
    };
    std::vector<char *> childEnvp;
    for (auto &s : envStore) {
        childEnvp.push_back(const_cast<char *>(s.c_str()));
    }
    childEnvp.push_back(nullptr);

    int outPipe[2] = {-1, -1};
    int errPipe[2] = {-1, -1};
    if (pipe(outPipe) != 0) {
        return res;
    }
    if (pipe(errPipe) != 0) {
        close(outPipe[0]);
        close(outPipe[1]);
        return res;
    }
    int devNull = open("/dev/null", O_RDONLY);
    pid_t pid = fork();
    if (pid < 0) {
        close(outPipe[0]);
        close(outPipe[1]);
        close(errPipe[0]);
        close(errPipe[1]);
        if (devNull >= 0) close(devNull);
        return res;
    }
    if (pid == 0) {
        if (devNull >= 0) {
            dup2(devNull, STDIN_FILENO);
            close(devNull);
        }
        dup2(outPipe[1], STDOUT_FILENO);
        dup2(errPipe[1], STDERR_FILENO);
        close(outPipe[0]);
        close(outPipe[1]);
        close(errPipe[0]);
        close(errPipe[1]);
        if (!cwd.empty() && chdir(cwd.c_str()) != 0) {
            if (!home.empty()) chdir(home.c_str());
        }
        execve(gitPath.c_str(), childArgv.data(), childEnvp.data());
        const int err = errno;
        char msg[160];
        int n = snprintf(msg, sizeof(msg), "execve %s failed errno=%d\n",
            gitPath.c_str(), err);
        if (n > 0) {
            ssize_t ignored = write(STDERR_FILENO, msg, size_t(n));
            (void)ignored;
        }
        _exit(127);
    }
    close(outPipe[1]);
    close(errPipe[1]);
    if (devNull >= 0) close(devNull);
    setNonBlocking(outPipe[0]);
    setNonBlocking(errPipe[0]);

    constexpr size_t kCap = 2 * 1024 * 1024;
    bool outOpen = true;
    bool errOpen = true;
    bool timedOut = false;
    const auto deadline = std::chrono::steady_clock::now()
        + std::chrono::milliseconds(timeoutMs > 0 ? timeoutMs : 15000);
    while (outOpen || errOpen) {
        struct pollfd fds[2];
        nfds_t nfds = 0;
        if (outOpen) {
            fds[nfds].fd = outPipe[0];
            fds[nfds].events = POLLIN;
            fds[nfds].revents = 0;
            nfds++;
        }
        if (errOpen) {
            fds[nfds].fd = errPipe[0];
            fds[nfds].events = POLLIN;
            fds[nfds].revents = 0;
            nfds++;
        }
        const int r = poll(fds, nfds, 50);
        if (r > 0) {
            for (nfds_t i = 0; i < nfds; i++) {
                if (!(fds[i].revents & (POLLIN | POLLHUP | POLLERR))) {
                    continue;
                }
                const bool isOut = fds[i].fd == outPipe[0];
                int fd = isOut ? outPipe[0] : errPipe[0];
                char buf[8192];
                ssize_t n = read(fd, buf, sizeof(buf));
                if (n > 0) {
                    std::string &dst = isOut ? res.out : res.err;
                    if (dst.size() < kCap) {
                        dst.append(buf, size_t(n) > kCap - dst.size()
                            ? kCap - dst.size() : size_t(n));
                    }
                } else if (n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR)) {
                    if (isOut) outOpen = false; else errOpen = false;
                }
            }
        } else if (r < 0 && errno != EINTR) {
            break;
        }
        if (std::chrono::steady_clock::now() >= deadline) {
            timedOut = true;
            break;
        }
    }
    if (timedOut) {
        kill(pid, SIGKILL);
    }
    close(outPipe[0]);
    close(errPipe[0]);
    int status = 0;
    pid_t waited = -1;
    int waitErr = 0;
    for (int attempt = 0; attempt < 20; attempt++) {
        waited = waitpid(pid, &status, 0);
        if (waited == pid) {
            break;
        }
        waitErr = errno;
        if (waitErr != EINTR) {
            break;
        }
    }
    int code = -1;
    if (waited == pid) {
        if (WIFEXITED(status)) {
            code = WEXITSTATUS(status);
        } else if (WIFSIGNALED(status)) {
            code = 128 + WTERMSIG(status);
        }
    }
    if (timedOut) {
        code = 124;
    }
    if (code != 0) {
        OH_LOG_Print(LOG_APP, LOG_WARN, 0, kTAG,
            "run failed code=%{public}d errno=%{public}d stderr=%{public}s",
            code, waitErr, res.err.c_str());
    }
    res.ok = true;
    res.code = code;
    return res;
}

napi_value makeRunResult(napi_env env, const GitRunOutcome &res)
{
    napi_value nullValue = nullptr;
    napi_get_null(env, &nullValue);
    const uint32_t outLen = uint32_t(res.out.size());
    const uint32_t errLen = uint32_t(res.err.size());
    const uint32_t total = 12 + outLen + errLen;
    void *raw = nullptr;
    napi_value out = nullptr;
    if (napi_create_arraybuffer(env, total, &raw, &out) != napi_ok || raw == nullptr) {
        return nullValue;
    }
    uint8_t *p = static_cast<uint8_t *>(raw);
    int32_t codeLE = res.code;
    memcpy(p, &codeLE, 4);
    memcpy(p + 4, &outLen, 4);
    memcpy(p + 8, &errLen, 4);
    if (outLen > 0) memcpy(p + 12, res.out.data(), outLen);
    if (errLen > 0) memcpy(p + 12 + outLen, res.err.data(), errLen);
    return out;
}

napi_value Run(napi_env env, napi_callback_info info)
{
    size_t argc = 5;
    napi_value argv[5];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    napi_value nullValue = nullptr;
    napi_get_null(env, &nullValue);
    int32_t timeoutMs = 15000;
    if (argc < 5 || napi_get_value_int32(env, argv[4], &timeoutMs) != napi_ok) {
        timeoutMs = 15000;
    }
    if (argc < 3) {
        return nullValue;
    }
    const std::string cwd = getString(env, argv[0]);
    const std::string argsBlob = getString(env, argv[1]);
    const std::string binRoot = getString(env, argv[2]);
    const std::string home = argc >= 4 ? getString(env, argv[3]) : std::string();
    const GitRunOutcome res = runGitProcess(cwd, argsBlob, binRoot, home, timeoutMs);
    if (!res.ok) {
        return nullValue;
    }
    return makeRunResult(env, res);
}

struct RunAsyncData {
    napi_env env = nullptr;
    napi_deferred deferred = nullptr;
    napi_async_work work = nullptr;
    std::string cwd;
    std::string argsBlob;
    std::string binRoot;
    std::string home;
    int32_t timeoutMs = 15000;
    GitRunOutcome res;
};

void RunAsyncExecute(napi_env env, void *data)
{
    (void)env;
    RunAsyncData *ctx = static_cast<RunAsyncData *>(data);
    ctx->res = runGitProcess(ctx->cwd, ctx->argsBlob, ctx->binRoot, ctx->home,
                             ctx->timeoutMs);
}

void RunAsyncComplete(napi_env env, napi_status status, void *data)
{
    RunAsyncData *ctx = static_cast<RunAsyncData *>(data);
    napi_value nullValue = nullptr;
    napi_get_null(env, &nullValue);
    napi_value result = nullValue;
    if (status == napi_ok && ctx->res.ok) {
        result = makeRunResult(env, ctx->res);
    }
    napi_resolve_deferred(env, ctx->deferred, result);
    napi_delete_async_work(env, ctx->work);
    delete ctx;
}

// runAsync(cwd, argsBlob, binRoot, home, timeoutMs) -> Promise<ArrayBuffer | null>
napi_value RunAsync(napi_env env, napi_callback_info info)
{
    size_t argc = 5;
    napi_value argv[5];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t timeoutMs = 15000;
    if (argc < 5 || napi_get_value_int32(env, argv[4], &timeoutMs) != napi_ok) {
        timeoutMs = 15000;
    }
    RunAsyncData *ctx = new RunAsyncData();
    ctx->env = env;
    ctx->timeoutMs = timeoutMs;
    if (argc >= 3) {
        ctx->cwd = getString(env, argv[0]);
        ctx->argsBlob = getString(env, argv[1]);
        ctx->binRoot = getString(env, argv[2]);
        ctx->home = argc >= 4 ? getString(env, argv[3]) : std::string();
    }
    napi_value promise = nullptr;
    if (napi_create_promise(env, &ctx->deferred, &promise) != napi_ok) {
        delete ctx;
        napi_value nullValue = nullptr;
        napi_get_null(env, &nullValue);
        return nullValue;
    }
    napi_value name = nullptr;
    napi_create_string_utf8(env, "orpty.runAsync", NAPI_AUTO_LENGTH, &name);
    if (napi_create_async_work(env, nullptr, name, RunAsyncExecute, RunAsyncComplete,
                               ctx, &ctx->work) != napi_ok) {
        napi_reject_deferred(env, ctx->deferred, promise);
        delete ctx;
        napi_value nullValue = nullptr;
        napi_get_null(env, &nullValue);
        return nullValue;
    }
    napi_queue_async_work(env, ctx->work);
    return promise;
}

napi_value Init(napi_env env, napi_value exports)
{
    napi_property_descriptor desc[] = {
        {"open", nullptr, Open, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"chmod", nullptr, Chmod, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"run", nullptr, Run, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"runAsync", nullptr, RunAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"read", nullptr, Read, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"write", nullptr, Write, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"resize", nullptr, Resize, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"exited", nullptr, Exited, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"close", nullptr, Close, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}

napi_module g_module = {
    1,
    0,
    nullptr,
    Init,
    "orpty",
    nullptr,
    {0},
};

}  // namespace

extern "C" __attribute__((constructor)) void RegisterOrPtyModule(void)
{
    napi_module_register(&g_module);
}
