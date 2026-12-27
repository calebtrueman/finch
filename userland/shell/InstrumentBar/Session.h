/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Logging out, restarting and shutting down, from the launcher (docs/design/FIELDWORK.md). */
#import <Cocoa/Cocoa.h>
#include "../../WindowServer/FinchWSProtocol.h"

/* There's a login window to log out to: someone logged in there. */
BOOL session_open(void);

/* "Log Out" and the like, for a request (FWS_SESSION_*). */
NSString *session_verb(int request);

/* Asks the user, then every app of the session to quit; when all have, the login window is
   asked to do the rest. An app that says no, or nothing, stops it. */
void session_ask(int request);
