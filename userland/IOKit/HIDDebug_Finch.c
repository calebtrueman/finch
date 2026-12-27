/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The HID library's debugging switches (kIOHIDDebugTraceWithOsLog, ...). Apple defines
 * and sets them in the event system, which isn't published: they're off. */
#include <stdint.h>

uint32_t gIOHIDDebugConfig;
