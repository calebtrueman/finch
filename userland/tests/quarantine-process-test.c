/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * Process quarantine (libquarantine's qtn_proc_* calls): what a process's record reads back
 * as, and which files it marks. WebKit's processes quarantine themselves and stop if they
 * can't. Each case runs in a child, since a process can't take its quarantine off again.
 *
 *   finch-quarantine-process-test [LIBRARY]
 *
 * The first line names the library; the rest should match macOS's.
 */
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <sys/xattr.h>
#include <unistd.h>

typedef void *record;
static record (*proc_alloc)(void);
static void (*proc_free)(record);
static int (*proc_init)(record);
static int (*proc_init_with_self)(record);
static int (*proc_init_with_pid)(record, pid_t);
static int (*proc_set_flags)(record, uint32_t);
static uint32_t (*proc_get_flags)(record);
static int (*proc_set_identifier)(record, const char *);
static const char *(*proc_get_identifier)(record);
static int (*proc_set_metadata)(record, const void *, size_t);
static const void *(*proc_get_metadata)(record);
static size_t (*proc_get_metadata_size)(record);
static int (*proc_apply_to_self)(record);

static void *
find(void *library, const char *name)
{
	void *function = dlsym(library, name);
	if (function == NULL) {
		printf("no %s\n", name);
		exit(1);
	}
	return function;
}

/* A file's record, with the time only as "set" or "zero". */
static void
show(const char *what, const char *path)
{
	char text[600], *time_field, *rest;
	ssize_t n = getxattr(path, "com.apple.quarantine", text, sizeof(text) - 1, 0, XATTR_NOFOLLOW);

	if (n < 0) {
		printf("  %s: %s\n", what, errno == ENOATTR ? "not quarantined" : strerror(errno));
		return;
	}
	text[n] = '\0';
	if ((time_field = strchr(text, ';')) == NULL || (rest = strchr(time_field + 1, ';')) == NULL) {
		printf("  %s: '%s'\n", what, text);
		return;
	}
	*time_field = '\0';
	printf("  %s: %s, time %s, '%s'\n", what, text,
	    strtoul(time_field + 1, NULL, 16) ? "set" : "zero", rest);
}

static void
show_self(const char *what, pid_t pid)
{
	record r = proc_alloc();
	int error = pid ? proc_init_with_pid(r, pid) : proc_init_with_self(r);

	/* 0x200 depends on what started the test */
	if (error) {
		printf("  %s: %d\n", what, error);
	} else {
		printf("  %s: flags %04x, identifier '%s', metadata %zu '%.*s'\n", what,
		    proc_get_flags(r) & ~0x200u, proc_get_identifier(r), proc_get_metadata_size(r),
		    (int)proc_get_metadata_size(r), (const char *)proc_get_metadata(r));
	}
	proc_free(r);
}

static void
touch(const char *path, int flags, const char *bytes)
{
	int fd = open(path, flags, 0644);

	if (fd < 0) {
		printf("  open %s: %s\n", path, strerror(errno));
		return;
	}
	if (bytes && write(fd, bytes, strlen(bytes)) < 0) {
		printf("  write %s: %s\n", path, strerror(errno));
	}
	close(fd);
}

static void
quarantined(uint32_t flags, const char *identifier, const char *metadata)
{
	record r = proc_alloc();
	char c;
	int fd, status;
	pid_t child;

	touch("before", O_CREAT | O_RDWR, "x");
	touch("before-read", O_CREAT | O_RDWR, "x");
	touch("before-renamed", O_CREAT | O_RDWR, "x");
	proc_init(r);
	printf("  set flags %d", proc_set_flags(r, flags));
	if (identifier) printf(", identifier %d", proc_set_identifier(r, identifier));
	if (metadata) printf(", metadata %d", proc_set_metadata(r, metadata, strlen(metadata)));
	printf(", apply %d\n", proc_apply_to_self(r));
	proc_free(r);
	show_self("itself", 0);
	show_self("by pid", getpid());

	touch("empty", O_CREAT | O_RDWR, NULL);
	show("created", "empty");
	touch("made", O_CREAT | O_RDWR, "x");
	show("created and written", "made");
	touch("before", O_RDWR, "y");
	show("an older file, written", "before");
	fd = open("before-read", O_RDONLY);
	(void)read(fd, &c, 1);
	close(fd);
	show("an older file, read", "before-read");
	rename("before-renamed", "renamed");
	show("an older file, renamed", "renamed");
	mkdir("folder", 0755);
	show("a folder", "folder");
	touch("folder/inside", O_CREAT | O_RDWR, "x");
	show("a file in it", "folder/inside");
	symlink("made", "link");
	show("a symbolic link", "link");
	errno = 0;
	status = removexattr("made", "com.apple.quarantine", 0);
	printf("  removing the record: %d\n", status);
	show("and then", "made");

	fflush(stdout);
	if ((child = fork()) == 0) {
		show_self("its child", 0);
		touch("child", O_CREAT | O_RDWR, "x");
		show("the child's file", "child");
		fflush(stdout);
		_exit(0);
	}
	waitpid(child, &status, 0);

	static const char *const files[] = { "before", "before-read", "before-renamed", "empty", "made",
		"renamed", "folder/inside", "link", "child" };
	for (size_t i = 0; i < sizeof(files) / sizeof(files[0]); i++) unlink(files[i]);
	rmdir("folder");
}

/* A second record: can it loosen the first? */
static void
twice(uint32_t first, uint32_t second)
{
	record r = proc_alloc();

	proc_init(r);
	proc_set_flags(r, first);
	proc_set_identifier(r, "org.finch.first");
	printf("  %04x: %d\n", first, proc_apply_to_self(r));
	proc_set_flags(r, second);
	proc_set_identifier(r, "org.finch.second");
	printf("  then %04x: %d\n", second, proc_apply_to_self(r));
	proc_free(r);
	show_self("itself", 0);
	touch("made", O_CREAT | O_RDWR, "x");
	show("created", "made");
	unlink("made");
}

static void
in_child(const char *title, void (^body)(void))
{
	pid_t child;
	int status = 0;

	printf("%s\n", title);
	fflush(stdout);
	if ((child = fork()) == 0) {
		body();
		fflush(stdout);
		_exit(0);
	}
	waitpid(child, &status, 0);
	if (status) printf("  ended with status %d\n", status);
}

int
main(int argc, char **argv)
{
	const char *path = argc > 1 ? argv[1] : "/usr/lib/system/libquarantine.dylib";
	void *library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
	const char *base = getenv("TMPDIR");
	char folder[1024];

	printf("library: %s\n", path);
	if (library == NULL) {
		printf("%s\n", dlerror());
		return 1;
	}
	proc_alloc = find(library, "_qtn_proc_alloc");
	proc_free = find(library, "_qtn_proc_free");
	proc_init = find(library, "_qtn_proc_init");
	proc_init_with_self = find(library, "_qtn_proc_init_with_self");
	proc_init_with_pid = find(library, "qtn_proc_init_with_pid");
	proc_set_flags = find(library, "_qtn_proc_set_flags");
	proc_get_flags = find(library, "_qtn_proc_get_flags");
	proc_set_identifier = find(library, "_qtn_proc_set_identifier");
	proc_get_identifier = find(library, "_qtn_proc_get_identifier");
	proc_set_metadata = find(library, "_qtn_proc_set_metadata");
	proc_get_metadata = find(library, "_qtn_proc_get_metadata");
	proc_get_metadata_size = find(library, "_qtn_proc_get_metadata_size");
	proc_apply_to_self = find(library, "_qtn_proc_apply_to_self");

	snprintf(folder, sizeof(folder), "%s/finch-quarantine-XXXXXX", base && *base ? base : "/private/tmp");
	if (mkdtemp(folder) == NULL || chdir(folder) != 0) {
		printf("no temporary folder: %s\n", strerror(errno));
		return 1;
	}
	in_child("downloads (1)", ^{ quarantined(1, NULL, NULL); });
	in_child("sandboxed (2), as WebKit's processes", ^{ quarantined(2, NULL, NULL); });
	in_child("sandboxed, with an identifier", ^{ quarantined(2, "org.finch.test", NULL); });
	in_child("escaped names", ^{ quarantined(3, "org finch;test\\", "a;b c"); });
	in_child("sandboxed, then downloads", ^{ twice(2, 1); });
	in_child("downloads, then sandboxed", ^{ twice(1, 2); });
	in_child("sandboxed, then none", ^{ twice(2, 0); });
	chdir("/");
	printf("folder removed: %d\n", rmdir(folder));
	return 0;
}
