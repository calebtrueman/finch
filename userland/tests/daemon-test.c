/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Processes that keep away from the window server: SetApplicationIsDaemon and what it
 * stands on. (Once connected, it fails.)
 */
#include <ApplicationServices/ApplicationServices.h>
#include <dlfcn.h>
#include <stdio.h>

OSStatus SetApplicationIsDaemon(Boolean isDaemon);
int CGSMainConnectionID(void);
OSStatus _LSSetApplicationLaunchServicesServerConnectionStatus(uint64_t flags, void *allow);

int main(void)
{
	Dl_info info;

	dladdr((void *)SetApplicationIsDaemon, &info);
	printf("%s\n", info.dli_fname);
	printf("Launch Services: %d %d\n", (int)_LSSetApplicationLaunchServicesServerConnectionStatus(0, NULL),
	    (int)_LSSetApplicationLaunchServicesServerConnectionStatus(2, NULL));
	printf("daemon: %d\n", (int)SetApplicationIsDaemon(true));
	printf("again: %d\n", (int)SetApplicationIsDaemon(true));
	printf("connected: %d\n", CGSMainConnectionID() != 0);
	printf("not a daemon: %d\n", (int)SetApplicationIsDaemon(false));
	printf("connected: %d\n", CGSMainConnectionID() != 0);
	return 0;
}
