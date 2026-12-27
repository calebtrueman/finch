/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What Chromium and others need to know about DNS: libresolv's servers, and
 * dns_configuration_copy(). Says whether each is as it should be, never an
 * address or a name, so that its output can be compared between computers.
 * Needs a network with a DNS server, and the system's own configd.
 */
#include <arpa/inet.h>
#include <dlfcn.h>
#include <netinet/in.h>
#include <notify.h>
#include <resolv.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include "dnsinfo.h"

static int failed;
static void check(const char *what, bool ok)
{
	printf("%s: %s\n", what, ok ? "yes" : "NO");
	failed += !ok;
}

int main(void)
{
	struct __res_state state;
	memset(&state, 0, sizeof(state));
	check("res_ninit", res_ninit(&state) == 0 && (state.options & RES_INIT));
	union res_sockaddr_union servers[MAXNS];
	int count = res_getservers(&state, servers, MAXNS);
	check("libresolv has a server", count > 0 && (servers[0].sin.sin_family == AF_INET || servers[0].sin.sin_family == AF_INET6));
	check("its port is 53", count > 0 && ntohs(servers[0].sin.sin_port) == 53);
	res_ndestroy(&state);

	dns_config_t *(*copy)(void) = (dns_config_t * (*)(void)) dlsym(RTLD_DEFAULT, "dns_configuration_copy");
	void (*release)(dns_config_t *) = (void (*)(dns_config_t *))dlsym(RTLD_DEFAULT, "dns_configuration_free");
	const char *(*key)(void) = (const char *(*)(void))dlsym(RTLD_DEFAULT, "dns_configuration_notify_key");
	check("the functions are there", copy && release && key);
	if (failed && !(copy && release && key))
		return 1;
	int token;
	check("changes can be watched", notify_register_check(key(), &token) == NOTIFY_STATUS_OK);
	dns_config_t *c = copy();
	check("there is a configuration", c != NULL);
	if (c == NULL)
		return 1;
	check("its version is the one we know", c->version == DNSINFO_VERSION);
	check("it has a generation", c->generation != 0);
	int unscoped = 0, multicast = 0, ordered = 0;
	for (int i = 0; i < c->n_resolver; i++) {
		dns_resolver_t *r = c->resolver[i];
		if (r->n_nameserver > 0 && r->reach_flags != 0)
			unscoped++;
		if (r->options && strcmp(r->options, "mdns") == 0 && r->n_nameserver == 0 && r->timeout == 5)
			multicast++;
		if (r->search_order != 0)
			ordered++;
	}
	check("a server is reachable", unscoped > 0);
	check("six domains are multicast's", multicast == 6);
	check("resolvers are in order", ordered >= multicast + 1);
	uint64_t generation = c->generation;
	release(c);
	c = copy();
	check("and again, the same", c != NULL && c->generation == generation);
	if (c)
		release(c);
	printf("%s\n", failed ? "FAILED" : "ok");
	return failed != 0;
}
