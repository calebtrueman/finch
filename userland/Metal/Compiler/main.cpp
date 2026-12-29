// SPDX-License-Identifier: MIT OR Apache-2.0
// The service that compiles Metal's source for programs (com.apple.MTLCompilerService), apart from
// them: a program that's wrong enough to end the compiler, or to keep it busy, ends this and not
// the app. It has no files but the library's, and gives up on what takes too long or too much
// memory. (docs/design/METAL.md)
//
//   MTLCompilerService               the service, started by launchd
//   MTLCompilerService --pipe        one after another from the standard input (the host's tests):
//                                    a length (32 bits) and that many bytes, both ways
//   MTLCompilerService FILE [-v]     compiles a file; -v shows what comes out
//   MTLCompilerService FILE -o LIBRARY    makes a .metallib of it, with safe math (for Finch's own frameworks)
#include "compiler.h"
#include "wire.h"
#include <Block.h>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <dirent.h>
#include <libproc.h>
#include <mach-o/dyld.h>
#include <mutex>
#include <pthread.h>
#include <string_view>
#include <sys/resource.h>
#include <unistd.h>
#include <xpc/xpc.h>

namespace {

constexpr unsigned Seconds = 60;                     // for one program
constexpr uint64_t Memory = 3ull << 30;              // for all that's in work
constexpr size_t Longest = 64 << 20;                 // a request

msl::Headers headers;

std::string
contents(const std::string &path)
{
    std::string s;
    if (FILE *f = fopen(path.c_str(), "r")) {
        char piece[65536];
        for (size_t n; (n = fread(piece, 1, sizeof piece, f)) > 0;) s.append(piece, n);
        fclose(f);
    }
    return s;
}
void
load(const std::string &folder, const std::string &under)
{
    DIR *d = opendir((folder + "/" + under).c_str());
    if (!d) return;
    while (dirent *e = readdir(d)) {
        if (e->d_name[0] == '.') continue;
        if (e->d_type == DT_DIR) load(folder, under + e->d_name + "/");
        else headers.push_back({under + e->d_name, contents(folder + "/" + under + e->d_name)});
    }
    closedir(d);
}

void
put(std::string &to, std::string_view s)
{
    uint32_t n = (uint32_t)s.size();
    to.append((const char *)&n, 4), to.append(s);
}
bool
take(std::string_view &from, std::string_view &s)
{
    uint32_t n;
    if (from.size() < 4) return false;
    memcpy(&n, from.data(), 4), from.remove_prefix(4);
    if (n > from.size()) return false;
    s = from.substr(0, n), from.remove_prefix(n);
    return true;
}

std::string
answer(std::string_view request)
{
    msl::Options o;
    std::string source, reply;
    for (std::string_view name, value; take(request, name) && take(request, value);) {
        std::string v(value);
        if (name == "source") source = v;
        else if (name == "language") o.language = (unsigned)strtoul(v.c_str(), nullptr, 10);
        else if (name == "math") o.math = (unsigned)strtoul(v.c_str(), nullptr, 10);
        else if (name == "functions") o.precise = v == "1";
        else if (name == "macro") o.macros.push_back(v);
        else if (name == "dynamic") o.dynamic = true;
        else if (name == "installs") o.installName = v;
        else if (name == "uses") o.uses.push_back(v);
        else if (name == "symbol") o.symbols.push_back(v);
    }
    msl::Output out = msl::compile(source, o, headers, false);
    if (out.compiled) put(reply, "library"), put(reply, msl::library(out, o));
    put(reply, "messages"), put(reply, out.messages);
    return reply;
}

// Compiling goes deep: on threads with room for it.
struct Work { std::string request; void (^done)(std::string); std::atomic<bool> finished{false}; uint64_t started; Work *next; };
std::mutex lock;
Work *all;

void *
work(void *context)
{
    Work *w = (Work *)context;
    std::string reply = answer(w->request);
    {
        std::lock_guard<std::mutex> hold(lock);
        for (Work **at = &all; *at; at = &(*at)->next)
            if (*at == w) { *at = w->next; break; }
        if (w->finished.exchange(true)) return nullptr;
    }
    w->done(reply);
    Block_release(w->done);
    delete w;
    return nullptr;
}
void
begin(std::string request, void (^done)(std::string))
{
    Work *w = new Work{std::move(request), Block_copy(done), {false}, clock_gettime_nsec_np(CLOCK_UPTIME_RAW), nullptr};
    {
        std::lock_guard<std::mutex> hold(lock);
        w->next = all, all = w;
    }
    pthread_attr_t a;
    pthread_t t;
    pthread_attr_init(&a), pthread_attr_setstacksize(&a, 64 << 20), pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
    if (pthread_create(&t, &a, work, w)) _exit(1);
    pthread_attr_destroy(&a);
}

// Ends the process as soon as what it said has been sent, so that few come in between and are sent away.
dispatch_group_t sending;
void
leave()
{
    dispatch_group_wait(sending, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC));
    _exit(1);
}

// What can't be stopped takes the process with it: whoever asked hears why, and others ask again.
void *
watch(void *)
{
    for (;;) {
        usleep(100000);
        rusage_info_v2 r = {};
        proc_pid_rusage(getpid(), RUSAGE_INFO_V2, (rusage_info_t *)&r);
        bool large = r.ri_phys_footprint > Memory;
        uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        std::lock_guard<std::mutex> hold(lock);
        bool any = false;
        for (Work *w = all; w; w = w->next) {
            bool late = now - w->started > Seconds * 1000000000ull;
            if ((!late && !(large && !w->next)) || w->finished.exchange(true)) continue;      // (of many, the one that began first)
            std::string reply;
            put(reply, "messages"), put(reply, late ? "Compilation took too long" : "Compilation needs too much memory");
            w->done(reply), any = true;
        }
        if (any) leave();
    }
}

bool
whole(int f, void *to, size_t n, bool out)
{
    for (size_t at = 0; at < n;) {
        ssize_t k = out ? write(f, (char *)to + at, n - at) : read(f, (char *)to + at, n - at);
        if (k <= 0) return false;
        at += (size_t)k;
    }
    return true;
}

void
connected(xpc_connection_t peer)
{
    xpc_connection_set_event_handler(peer, ^(xpc_object_t message) {
      if (xpc_get_type(message) != XPC_TYPE_DICTIONARY) return;
      size_t length = 0;
      const void *data = xpc_dictionary_get_data(message, FINCH_METAL_REQUEST, &length);
      xpc_object_t reply = xpc_dictionary_create_reply(message);
      if (!reply) return;
      if (!data || length > Longest) {
          xpc_connection_send_message(peer, reply), xpc_release(reply);
          return;
      }
      xpc_retain(peer);
      xpc_transaction_begin();
      begin(std::string((const char *)data, length), ^(std::string s) {
        xpc_dictionary_set_data(reply, FINCH_METAL_REPLY, s.data(), s.size());
        dispatch_group_enter(sending);
        xpc_connection_send_message(peer, reply);
        xpc_connection_send_barrier(peer, ^{ dispatch_group_leave(sending); });
        xpc_release(reply), xpc_release(peer);
        xpc_transaction_end();
      });
    });
    xpc_connection_resume(peer);
}

}  // namespace

int
main(int argc, char **argv)
{
    sending = dispatch_group_create();
    // The library's files are in the bundle: Contents/Resources/include, or next to the program.
    char path[4096], real[4096];
    uint32_t size = sizeof path;
    if (_NSGetExecutablePath(path, &size) || !realpath(path, real)) return 1;
    std::string folder(real);
    folder.erase(folder.rfind('/'));
    load(folder + "/../Resources/include", "");
    if (headers.empty()) load(folder + "/include", "");
    rlimit none = {0, 0};
    setrlimit(RLIMIT_CORE, &none);
    pthread_t t;
    pthread_create(&t, nullptr, watch, nullptr);

    if (argc > 1 && !strcmp(argv[1], "--pipe")) {
        for (uint32_t n; whole(0, &n, 4, false);) {
            if (n > Longest) return 1;
            std::string request(n, 0);
            if (!whole(0, request.data(), n, false)) return 1;
            dispatch_semaphore_t ready = dispatch_semaphore_create(0);
            begin(std::move(request), ^(std::string s) {
              uint32_t k = (uint32_t)s.size();
              if (!whole(1, &k, 4, true) || !whole(1, s.data(), k, true)) _exit(1);
              dispatch_semaphore_signal(ready);
            });
            dispatch_semaphore_wait(ready, DISPATCH_TIME_FOREVER), dispatch_release(ready);
        }
        return 0;
    }
    if (argc > 1) {
        msl::Options o;
        bool keeps = argc == 4 && !strcmp(argv[2], "-o");
        if (keeps) o.math = 0;                       // infinities and what isn't a number count
        msl::Output out = msl::compile(contents(argv[1]), o, headers, argc > 2 && !keeps);
        if (keeps && out.compiled) {
            std::string library = msl::library(out, o);
            FILE *f = fopen(argv[3], "w");
            if (!f || fwrite(library.data(), 1, library.size(), f) != library.size() || fclose(f)) return 1;
        }
        fputs(out.messages.c_str(), stderr), fputs(out.text.c_str(), stdout);
        return !out.compiled;
    }
    xpc_main(connected);
}
