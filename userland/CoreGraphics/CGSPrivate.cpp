/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Private window-server calls apps make directly (Apple's CGS* and CPS*, which its
 * CoreGraphics re-exports from SkyLight), answered from Finch's window-server client.
 * Signatures are Apple's, read from its binaries.
 */
#include "CGInternal.h"
#include "../WindowServer/FinchWSProtocol.h"
#include <stdatomic.h>
#include <unistd.h>

typedef int CGSConnectionID;
typedef uint32_t CGSWindowID;

/* Carbon's process serial number, as the CPS calls take it. */
typedef struct {
    uint32_t hi, lo;
} CPSProcessSerNum;

extern "C" {
CGSConnectionID CGSMainConnectionID(void);
CGSConnectionID _CGSDefaultConnection(void);
CGError CGSSetWindowWarp(CGSConnectionID cid, CGSWindowID wid, int width, int height, const void *mesh);
CGError CGSSetSecureEventInput(CGSConnectionID cid, bool enabled);
CGError CGSSetWindowBackgroundBlurRadiusWithOpacityHint(CGSConnectionID cid, CGSWindowID wid, int radius,
                                                        CGFloat opacityHint);
CGError CGSSetWindowBackgroundBlurRadius(CGSConnectionID cid, CGSWindowID wid, int radius);
int32_t CPSGetCurrentProcess(CPSProcessSerNum *psn);
int32_t CPSStealKeyFocus(CPSProcessSerNum *psn);
int32_t CPSReleaseKeyFocus(CPSProcessSerNum *psn);
bool FWSSecureEventInputEnabled(void);
void FWSSetSecureInput(bool on);
bool FWSGetInputState(FWSInputState *out);
bool FWSConnect(void);
bool FWSConnectionsDenied(void);
}

/* One connection per process: its ID is the process's (none for one that keeps from the window server). */
CGSConnectionID
CGSMainConnectionID(void)
{
    FWSConnect();
    return FWSConnectionsDenied() ? 0 : (CGSConnectionID)getpid();
}

CGSConnectionID
_CGSDefaultConnection(void)
{
    return CGSMainConnectionID();
}

/* A window drawn through a mesh, which Finch's window server can't: only taking the mesh
   away succeeds. */
CGError
CGSSetWindowWarp(CGSConnectionID cid, CGSWindowID wid, int width, int height, const void *mesh)
{
    return !width && !height ? kCGErrorSuccess : kCGErrorNotImplemented;
}

/* Finch's window server has no windows of other shapes than their own drawing gives. */
extern "C" CGError
CGSSetWindowClipShape(CGSConnectionID cid, CGSWindowID wid, CFTypeRef region)
{
    return region ? kCGErrorNotImplemented : kCGErrorSuccess;
}

static atomic_int secure_input;

/* Secure keyboard entry (Terminal's, password fields'): counted, as Apple's is. While it's on
   and one of this process's windows has the keyboard, the window server keeps the keys from
   every other process (FWS_INPUT_SECURE). */
CGError
CGSSetSecureEventInput(CGSConnectionID cid, bool enabled)
{
    int was = atomic_load(&secure_input);
    if (!enabled && was == 0)
        return kCGErrorSuccess;
    was = enabled ? atomic_fetch_add(&secure_input, 1) : atomic_fetch_sub(&secure_input, 1);
    if (was == (enabled ? 0 : 1))
        FWSSetSecureInput(enabled);
    return kCGErrorSuccess;
}

bool
FWSSecureEventInputEnabled(void)
{
    FWSInputState state;
    return atomic_load(&secure_input) > 0 || (FWSGetInputState(&state) && (state.flags & FWS_INPUT_SECURE));
}

/* A window's background blur: Finch's window server composites without blur yet. */
CGError
CGSSetWindowBackgroundBlurRadiusWithOpacityHint(CGSConnectionID cid, CGSWindowID wid, int radius, CGFloat opacityHint)
{
    return kCGErrorSuccess;
}

CGError
CGSSetWindowBackgroundBlurRadius(CGSConnectionID cid, CGSWindowID wid, int radius)
{
    return kCGErrorSuccess;
}

int32_t
CPSGetCurrentProcess(CPSProcessSerNum *psn)
{
    if (!psn)
        return -50; /* paramErr */
    psn->hi = 1;
    psn->lo = (uint32_t)getpid(); /* as HIServices' Process Manager numbers processes */
    return 0;
}

/* Key focus is AppKit's and the window server's: stealing or releasing it is accepted. */
int32_t
CPSStealKeyFocus(CPSProcessSerNum *psn)
{
    return 0;
}

int32_t
CPSReleaseKeyFocus(CPSProcessSerNum *psn)
{
    return 0;
}
