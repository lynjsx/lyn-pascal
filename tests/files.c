/* Says on stderr which files a program opens or looks for: tests/contract.mjs puts this in front of macOS's own functions. */
#include <dirent.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

#define INSTEAD(name) __attribute__((used)) static struct { const void *ours, *theirs; } of_##name \
    __attribute__((section("__DATA,__interpose"))) = {(const void *)(unsigned long)&our_##name, (const void *)(unsigned long)&name}

static void say(const char *what, const char *path) {
    char line[1200];
    if (path && *path) write(2, line, (size_t)snprintf(line, sizeof line, "FILE %s %s\n", what, path));
}
static int our_open(const char *path, int flags, ...) {
    va_list rest;
    va_start(rest, flags);
    int mode = va_arg(rest, int);
    va_end(rest);
    say("open", path);
    return open(path, flags, mode);
}
INSTEAD(open);
static int our_stat(const char *path, struct stat *st) { say("stat", path); return stat(path, st); }
INSTEAD(stat);
static int our_lstat(const char *path, struct stat *st) { say("lstat", path); return lstat(path, st); }
INSTEAD(lstat);
static int our_access(const char *path, int mode) { say("access", path); return access(path, mode); }
INSTEAD(access);
static DIR *our_opendir(const char *path) { say("opendir", path); return opendir(path); }
INSTEAD(opendir);
