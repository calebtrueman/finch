/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * dirhelper: makes a user's own folder in /var/folders, with those for temporary and cached files, when
 * confstr(_CS_DARWIN_USER_TEMP_DIR) and its like first need it. Only root can: /var/folders is root's, so
 * that no user can put a link or a folder in another's place.
 *
 * Its service has macOS's name, com.apple.bsd.dirhelper, which sandbox profiles allow. What is said to it is
 * Finch's own: an empty XPC dictionary, answered with "error", 0 or an errno. The folder is always that of the
 * user who asks, by the kernel's word. The client is _dirhelper.c in libsystem_coreservices.
 */
#include <bsm/libbsm.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pwd.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <xpc/xpc.h>

#include "../libsystem/coreservices/dirhelper_priv.h"

/* (libxpc's and libsystem_coreservices', not in the SDK) */
void xpc_dictionary_get_audit_token(xpc_object_t message, audit_token_t *token);
char *__user_local_dirname(uid_t uid, dirhelper_which_t which, char *path, size_t size);

static const struct {
	const char *name;
	mode_t mode;
} folders[] = {{"0", 0755}, {"T", 0700}, {"C", 0700}};
#define NFOLDERS (sizeof(folders) / sizeof(*folders))

/* What a user's folder holds, all of it the user's; the folder itself last. */
static int
fill(int fd, uid_t uid, gid_t gid)
{
	for (size_t i = 0; i < NFOLDERS; i++) {
		if (mkdirat(fd, folders[i].name, folders[i].mode) != 0 ||
		    fchownat(fd, folders[i].name, uid, gid, AT_SYMLINK_NOFOLLOW) != 0)
			return errno;
	}
	return fchmod(fd, 0755) != 0 || fchown(fd, uid, gid) != 0 ? errno : 0;
}

static int
make_folders(uid_t uid, gid_t gid)
{
	/* .../ab/cdefg.../0/: the bucket, the user's folder and one inside it */
	char path[PATH_MAX];
	if (!__user_local_dirname(uid, DIRHELPER_USER_LOCAL, path, sizeof(path)))
		return errno;
	path[strlen(path) - strlen(DIRHELPER_TOP_STR) - 1] = 0;
	char *name = strrchr(path, '/');
	*name++ = 0;
	if (mkdir(path, 0755) != 0 && errno != EEXIST)
		return errno;
	int bucket = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
	if (bucket < 0)
		return errno;
	int error = 0;
	struct stat st;
	if (fstatat(bucket, name, &st, AT_SYMLINK_NOFOLLOW) != 0) {
		/* Made under another name and moved: whoever finds the folder finds it whole. */
		char new[64];
		snprintf(new, sizeof(new), ".new.%u", uid);
		for (size_t i = 0; i < NFOLDERS; i++) { /* (what a crash left) */
			char left[80];
			snprintf(left, sizeof(left), "%s/%s", new, folders[i].name);
			unlinkat(bucket, left, AT_REMOVEDIR);
		}
		unlinkat(bucket, new, AT_REMOVEDIR);
		int fd = mkdirat(bucket, new, 0700) == 0 ? openat(bucket, new, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) : -1;
		error = fd < 0 ? errno : fill(fd, uid, gid);
		if (fd >= 0)
			close(fd);
		if (!error && renameat(bucket, new, bucket, name) != 0)
			error = errno;
	} else if (!S_ISDIR(st.st_mode)) {
		error = ENOTDIR;
	}
	close(bucket);
	return error;
}

int
main(void)
{
	umask(022);
	/* (one at a time) */
	dispatch_queue_t queue = dispatch_queue_create("org.finch.dirhelper", DISPATCH_QUEUE_SERIAL);
	xpc_connection_t listener = xpc_connection_create_mach_service(DIRHELPER_BOOTSTRAP_NAME, queue,
	    XPC_CONNECTION_MACH_SERVICE_LISTENER);
	xpc_connection_set_event_handler(listener, ^(xpc_object_t event) {
		if (xpc_get_type(event) != XPC_TYPE_CONNECTION)
			return;
		xpc_connection_t peer = (xpc_connection_t)event;
		xpc_connection_set_target_queue(peer, queue);
		xpc_connection_set_event_handler(peer, ^(xpc_object_t message) {
			if (xpc_get_type(message) != XPC_TYPE_DICTIONARY)
				return;
			xpc_object_t reply = xpc_dictionary_create_reply(message);
			if (!reply)
				return;
			audit_token_t token;
			xpc_dictionary_get_audit_token(message, &token);
			uid_t uid = audit_token_to_euid(token);
			struct passwd *user = getpwuid(uid);
			int error = make_folders(uid, user ? user->pw_gid : audit_token_to_egid(token));
			if (error)
				fprintf(stderr, "dirhelper: no folder for user %u: %s\n", uid, strerror(error));
			xpc_dictionary_set_int64(reply, "error", error);
			xpc_connection_send_message(peer, reply);
			xpc_release(reply);
		});
		xpc_connection_resume(peer);
	});
	xpc_connection_resume(listener);
	dispatch_main();
}
