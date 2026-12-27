/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* <os/state_private.h> isn't published: what the HID library uses of it, with the
 * layouts Finch's libsystem_trace has (userland/libsystem/trace/state.h). */
#ifndef FINCH_OS_STATE_PRIVATE_H
#define FINCH_OS_STATE_PRIVATE_H

#include <dispatch/dispatch.h>
#include <stdint.h>

enum { OS_STATE_API_ERROR = 1, OS_STATE_API_FAULT, OS_STATE_API_REQUEST };
enum { OS_STATE_DATA_SERIALIZED_NSCF_OBJECT = 1 };

typedef uint64_t os_state_handle_t;
typedef const struct {
	uint32_t osh_version;
	const char *osh_requestor;
	uint32_t osh_api, osh_reason;
} *os_state_hints_t;
typedef struct {
	uint32_t osd_type, osd_data_size;
	struct { char osdd_type[64], osdd_name[64]; } osd_decoder;
	char osd_title[64];
	uint8_t osd_data[];
} *os_state_data_t;
#define OS_STATE_DATA_SIZE_NEEDED(size) (sizeof(*(os_state_data_t)0) + (size))

os_state_handle_t os_state_add_handler(dispatch_queue_t queue, os_state_data_t (^handler)(os_state_hints_t hints));
void os_state_remove_handler(os_state_handle_t handle);

#endif
