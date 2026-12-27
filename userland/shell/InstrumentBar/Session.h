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

/* Control-Command-Q locks the screen, Shift-Command-Q asks to log out, and with Option too it doesn't
   ask: while there's a session, whatever app is active. */
void session_keys(void);

/* Locks the screen, at once. Or asks the user (unless `sure`), then every app of the session to quit; when all have, the login window is
   asked to do the rest. An app that says no, or nothing, stops it. */
void session_ask(int request, BOOL sure);
