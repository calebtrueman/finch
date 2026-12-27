/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What finch-appleeventsd and its client (CoreServices/AE/AETransport.c) say to each other:
 * libxpc pipe requests, dictionaries with an operation, answered by one with an error (an
 * OSStatus) and perhaps a port.
 *
 *   check-in  { bundle? }          -> port: the receive right of the caller's port, with the
 *                                     events sent to it since it was launched; whether
 *                                     Launch Services launched it
 *   launch    { pid }              -> a port is kept for a process that hasn't run yet
 *   look-up   { pid } or { bundle }-> port: a send right to the process's port
 *   ping                           -> nothing
 */
#ifndef FINCH_APPLEEVENTSD_H
#define FINCH_APPLEEVENTSD_H

#define APPLEEVENTSD_SERVICE "org.finch.appleeventsd"
#define APPLEEVENTSD_ENV "FINCH_APPLEEVENTSD" /* another name for it, in the host tests */

#define AED_OP "op"
#define AED_CHECK_IN "check-in"
#define AED_LAUNCH "launch"
#define AED_LOOK_UP "look-up"
#define AED_PING "ping"
#define AED_PID "pid"
#define AED_BUNDLE "bundle"
#define AED_PORT "port"
#define AED_LAUNCHED "launched" /* check-in: Launch Services asked for the port */
#define AED_ERROR "error"

#endif
