/* Goes into each program that the tests start: writes down which lines were run, when it ends or becomes another one. */
#include <crt_externs.h>
#include <mach-o/loader.h>
#include <mach-o/getsect.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

struct line { unsigned file, line, run, free; };

static void keep(void) {
    unsigned long size = 0;
    const char *dir = getenv("LYN_COVERAGE");
    struct line *all = (struct line *)getsectiondata((const struct mach_header_64 *)_NSGetMachExecuteHeader(), "__DATA", "__lyncov", &size);
    char path[1024];
    if (!all || !dir) return;
    snprintf(path, sizeof path, "%s/%d.hits", dir, getpid());
    FILE *f = fopen(path, "a");
    if (!f) return;
    for (unsigned long i = 0; i < size / sizeof *all; i++)
        if (all[i].run) { fprintf(f, "%u %u\n", all[i].file, all[i].line); all[i].run = 0; }
    fclose(f);
}
__attribute__((destructor)) static void ends(void) { keep(); }
static int our_execve(const char *path, char *const argv[], char *const env[]) { keep(); return execve(path, argv, env); }
static void our_exit(int status) { keep(); _exit(status); }
__attribute__((used, section("__DATA,__interpose"))) static struct { const void *ours, *theirs; } instead[] = {
    {(const void *)our_execve, (const void *)execve}, {(const void *)our_exit, (const void *)_exit}};
