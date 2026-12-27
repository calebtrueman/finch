/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-login-driver: the hands and eyes of tools/vm/test-graphical-login.sh, run as root in the
 * guest beside the system's own window server.
 *
 *   window TITLE SECONDS   wait until a window of that title is on the screen
 *   active NAME SECONDS    wait until the process of that name is the active app
 *   type TEXT | typefile PATH   as if typed, a key at a time (a file's text keeps a password
 *                          out of the console and the process list)
 *   key CODE CHARACTER [MODIFIERS]   one key: its virtual key code, its character's number, CGEventFlags
 *   click X Y              points, y down
 *   secure | session | locked   exit 0 when secure event input is on, a session is open, the screen is locked
 *   admits UID             exit 0 when the server admits a process of that user's
 */
#include <libproc.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "../WindowServer/FinchWSProtocol.h"

bool FWSConnect(void);
void FWSPostEvent(const FWSEvent *e);
FWSWindowInfo *FWSCopyWindowList(uint32_t *count);
bool FWSGetInputState(FWSInputState *st);

static void
key(uint32_t code, uint16_t c, uint64_t modifiers)
{
	FWSEvent e = {.type = FWS_EVENT_KEY_DOWN, .key_code = code, .modifiers = modifiers, .length = 1, .characters = {c}, .unmodified = {c}};
	FWSPostEvent(&e);
	e.type = FWS_EVENT_KEY_UP;
	FWSPostEvent(&e);
	usleep(100000);
}

static bool
window(const char *title)
{
	uint32_t n;
	bool found = false;
	FWSWindowInfo *w = FWSCopyWindowList(&n);
	for (uint32_t i = 0; w && i < n; i++)
		found |= w[i].on_screen && !strcmp(w[i].title, title);
	free(w);
	return found;
}

static bool
active(const char *name)
{
	FWSInputState st;
	char got[256] = "";
	return FWSGetInputState(&st) && st.active_pid > 0 && proc_name(st.active_pid, got, sizeof got) > 0 && !strcmp(got, name);
}

int
main(int argc, char **argv)
{
	const char *cmd = argc > 1 ? argv[1] : "";
	FWSInputState st = {0};

	if (!strcmp(cmd, "admits") && argc == 3) {
		uid_t uid = (uid_t)atoi(argv[2]);
		if (setgid(20) || setuid(uid))
			return 2;
		return FWSConnect() && FWSGetInputState(&st) ? 0 : 1;
	}
	if ((!strcmp(cmd, "window") || !strcmp(cmd, "active")) && argc == 4) {
		for (int i = 0; i < atoi(argv[3]) * 5; i++, usleep(200000))
			if (FWSConnect() && (*cmd == 'w' ? window(argv[2]) : active(argv[2])))
				return 0;
		return 1;
	}
	if (!FWSConnect()) {
		fprintf(stderr, "no window server\n");
		return 2;
	}
	if (!strcmp(cmd, "secure"))
		return FWSGetInputState(&st) && (st.flags & FWS_INPUT_SECURE) ? 0 : 1;
	if (!strcmp(cmd, "session"))
		return FWSGetInputState(&st) && (st.flags & FWS_INPUT_SESSION) ? 0 : 1;
	if (!strcmp(cmd, "locked"))
		return FWSGetInputState(&st) && (st.flags & FWS_INPUT_LOCKED) ? 0 : 1;
	if (!strcmp(cmd, "key") && (argc == 4 || argc == 5)) {
		key((uint32_t)atoi(argv[2]), (uint16_t)atoi(argv[3]), argc == 5 ? strtoull(argv[4], NULL, 0) : 0);
	} else if ((!strcmp(cmd, "type") || !strcmp(cmd, "typefile")) && argc == 3) {
		char text[256] = "";
		FILE *f = cmd[4] ? fopen(argv[2], "r") : NULL;
		if (cmd[4] ? !f || !fgets(text, sizeof text, f) : strlcpy(text, argv[2], sizeof text) >= sizeof text)
			return 2;
		for (const char *c = text; *c && *c != '\n'; c++)
			key(0, (uint8_t)*c, 0);
	} else if (!strcmp(cmd, "click") && argc == 4) {
		FWSEvent e = {.screen_x = atof(argv[2]), .screen_y = atof(argv[3])};
		const uint32_t types[] = {FWS_EVENT_MOUSE_MOVED, FWS_EVENT_LEFT_DOWN, FWS_EVENT_LEFT_UP};
		for (int i = 0; i < 3; i++, usleep(100000)) {
			e.type = types[i];
			FWSPostEvent(&e);
		}
	} else {
		fprintf(stderr, "usage: see login-driver.c\n");
		return 2;
	}
	FWSGetInputState(&st); /* (an answer: the server has had what was sent) */
	return 0;
}
