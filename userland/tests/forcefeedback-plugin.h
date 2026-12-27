/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#include <ForceFeedback/IOForceFeedbackLib.h>
#define FF_TEST_SERVICE 0x1234
enum { ff_nothing, ff_properties, ff_create, ff_query, ff_initialize, ff_capabilities, ff_terminate, ff_destroy, ff_download,
	ff_escape, ff_status, ff_state, ff_command, ff_property, ff_start, ff_stop };
extern struct ff_plugin {
	FFCAPABILITIES caps;
	CFStringRef bundle; /* what the service's IOCFPlugInTypes names, or NULL */
	int fail; /* the call to fail, with `error` */
	HRESULT error;
	int references;
	UInt32 next_id;
} ff_plugin;
