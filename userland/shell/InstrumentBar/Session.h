/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Locking the screen, logging out, restarting and shutting down, from the launcher and the keyboard (docs/design/FIELDWORK.md). */
#import <Cocoa/Cocoa.h>
#include "../../WindowServer/FinchWSProtocol.h"

/* There's a login window to log out to: someone logged in there. */
BOOL session_open(void);

/* What there is to do with a session, in the menu's order: FWS_SESSION_* */
extern const int kSessionRequests[4];

/* What a request is called in a menu. */
NSString *session_title(int request);

/* For a bar whose session is open. Control-Command-Q locks the screen, Shift-Command-Q asks to log out, and with
   Option too it doesn't ask, whatever app is active; Q is where the keyboard layout has it. The screen
   also locks when nobody has touched the computer for a while, and when it sleeps. */
void session_begin(void);

/* The keyboard layouts there are, the one in use checked; an item's representedObject is for session_set_layout. */
NSMenu *session_layouts(id target, SEL action);
void session_set_layout(id source);
/* After how many seconds without input the screen locks; 0: never. It's com.apple.screensaver's idleTime. */
NSInteger session_idle(void);
void session_set_idle(NSInteger seconds);

/* Locks the screen, at once. Or asks the user (unless `sure`), then every app of the session to quit; when all have, the login window is
   asked to do the rest. An app that says no, or nothing, stops it. */
void session_ask(int request, BOOL sure);
