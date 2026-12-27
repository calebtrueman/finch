/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Before every file of IOKitUser's hid.subproj: what its unpublished headers would say. */
#ifndef FINCH_HID_PREFIX_H
#define FINCH_HID_PREFIX_H
#ifndef __ASSEMBLER__
#include <CoreFoundation/CFBase.h>
#include <IOKit/IOTypes.h>
#include <os/assumes.h>
#include <stdatomic.h>
#include <stdio.h>

typedef struct CF_BRIDGED_TYPE(id) __IOHIDEvent *IOHIDEventRef;
typedef uint32_t IOHIDEventType;

/* Apple's takes a message too, for the crash report. */
#undef os_assert
#define os_assert(condition, ...) do { \
	if (__builtin_expect(!(condition), 0)) { \
		__VA_OPT__(fprintf(stderr, "IOKit: " __VA_ARGS__); fputc('\n', stderr);) \
		__builtin_trap(); \
	} \
} while (0)
#endif
#endif
