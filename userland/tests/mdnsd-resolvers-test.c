/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Which DNS servers mdnsd asks, from a DNS configuration of this test's own:
 * mDNSResponder's core with Finch's reading of configd's configuration
 * (userland/patches/mDNSResponder/0004), and no sockets, so nothing is asked
 * of any network and port 5353 isn't touched.
 */
#include <dnsinfo.h>
static dns_config_t *test_configuration_copy(void);
static void test_configuration_free(dns_config_t *config);
#define dns_configuration_copy test_configuration_copy
#define dns_configuration_free test_configuration_free
#define mDNSPlatformInit unusedPlatformInit
#include "mDNSPosix.c"
#undef mDNSPlatformInit
#include "uDNS.h"

mDNS mDNSStorage;
const char ProgramName[] = "mdnsd-resolvers-test";
static mDNS_PlatformSupport platform;
static CacheEntity cache[64];
static PosixNetworkInterface interfaces[2];

static struct sockaddr_storage addresses[32];
static int addressCount;
static dns_resolver_t resolvers[8];
static dns_resolver_t *list[8], *scopedList[8];
static dns_config_t configuration;
static int copies, frees;

static dns_config_t *test_configuration_copy(void)
{
	copies++;
	return &configuration;
}

static void test_configuration_free(dns_config_t *config)
{
	frees += config == &configuration;
}

static struct sockaddr *address(const char *text, int port)
{
	struct sockaddr_storage *a = &addresses[addressCount++];
	struct sockaddr_in *v4 = (void *)a;
	struct sockaddr_in6 *v6 = (void *)a;
	memset(a, 0, sizeof(*a));
	if (inet_pton(AF_INET, text, &v4->sin_addr) == 1) {
		v4->sin_family = AF_INET;
		v4->sin_len = sizeof(*v4);
		v4->sin_port = htons(port);
	} else if (inet_pton(AF_INET6, text, &v6->sin6_addr) == 1) {
		v6->sin6_family = AF_INET6;
		v6->sin6_len = sizeof(*v6);
		v6->sin6_port = htons(port);
	}
	return (struct sockaddr *)a;
}

static dns_resolver_t *resolver(int i, char *domain, uint32_t order, struct sockaddr *first, struct sockaddr *second)
{
	static struct sockaddr *servers[8][2];
	dns_resolver_t *r = &resolvers[i];
	memset(r, 0, sizeof(*r));
	servers[i][0] = first;
	servers[i][1] = second;
	r->domain = domain;
	r->search_order = order;
	r->nameserver = servers[i];
	r->n_nameserver = second ? 2 : first ? 1 : 0;
	return r;
}

static void ask(const char *name, mDNSInterfaceID on)
{
	DNSQuestion q;
	memset(&q, 0, sizeof(q));
	MakeDomainNameFromDNSNameString(&q.qname, name);
	q.InterfaceID = on;
	q.ServiceID = -1;
	q.qtype = kDNSType_A;
	mDNSu32 timeout = SetValidDNSServers(&mDNSStorage, &q);
	const mDNSOpaque128 valid = q.validDNSServers; /* (the one that is picked leaves them) */
	DNSServer *s = GetServerForQuestion(&mDNSStorage, &q);
	printf("  %s%s:", name, on == NULL ? "" : on == (mDNSInterfaceID)&interfaces[0] ? " on five" : " on six");
	int index = 0;
	for (DNSServer *d = mDNSStorage.DNSServers; d; d = d->next, index++)
		if (bit_get_opaque128(valid, index)) {
			char text[INET6_ADDRSTRLEN];
			inet_ntop(d->addr.type == mDNSAddrType_IPv4 ? AF_INET : AF_INET6, &d->addr.ip, text, sizeof(text));
			printf(" %s%s port %d%s%s", d == s ? "*" : "", text, mDNSVal16(d->port), d->usableA ? "" : " no A",
			    d->usableAAAA ? "" : " no AAAA");
		}
	if (s == NULL)
		printf(" nobody");
	printf(" (timeout %u)\n", timeout);
}

static void askAll(const char *title)
{
	printf("== %s\n", title);
	ask("www.example.com.", NULL);
	ask("host.corp.test.", NULL);
	ask("a.host.CORP.test.", NULL);
	ask("notcorp.test.", NULL);
	ask("deep.lab.corp.test.", NULL);
	ask("www.example.com.", (mDNSInterfaceID)&interfaces[0]);
	ask("host.corp.test.", (mDNSInterfaceID)&interfaces[0]);
	ask("www.example.com.", (mDNSInterfaceID)&interfaces[1]);
	int count = 0;
	for (DNSServer *d = mDNSStorage.DNSServers; d; d = d->next)
		count++;
	printf("  %d servers in all\n", count);
}

mStatus mDNSPlatformInit(mDNS *const m)
{
	for (int i = 0; i < 2; i++) {
		interfaces[i].index = 5 + i;
		interfaces[i].coreIntf.InterfaceID = (mDNSInterfaceID)&interfaces[i];
	}
	interfaces[0].coreIntf.next = &interfaces[1].coreIntf;
	m->HostInterfaces = &interfaces[0].coreIntf;
	mDNSCoreInitComplete(m, mStatus_NoError);
	return mStatus_NoError;
}

int main(void)
{
	configuration.resolver = list;
	configuration.scoped_resolver = scopedList;
	configuration.version = DNSINFO_VERSION;

	if (mDNS_Init(&mDNSStorage, &platform, cache, 64, mDNSfalse, NULL, NULL) != mStatus_NoError)
		return 1;
	askAll("nothing");

	list[0] = resolver(0, "example.test", 200000, address("192.0.2.1", 0), address("2001:db8::1", 0));
	configuration.n_resolver = 1;
	uDNS_SetupDNSConfig(&mDNSStorage);
	askAll("a default resolver");

	list[1] = resolver(1, "corp.test", 7, address("192.0.2.2", 5300), NULL);
	resolvers[1].timeout = 9;
	list[2] = resolver(2, "lab.corp.test", 8, address("2001:db8::2", 0), NULL);
	resolvers[2].port = 54;
	resolvers[2].flags = DNS_RESOLVER_FLAGS_REQUEST_A_RECORDS;
	list[3] = resolver(3, "local", 300000, address("192.0.2.99", 0), NULL);
	resolvers[3].options = "mdns";
	list[4] = resolver(4, "bad..name", 9, address("192.0.2.98", 0), NULL);
	list[5] = resolver(5, "corp.test", 6, address("192.0.2.3", 0), NULL);
	configuration.n_resolver = 6;
	scopedList[0] = resolver(6, NULL, 0, address("192.0.2.4", 0), NULL);
	resolvers[6].if_index = 5;
	scopedList[1] = resolver(7, NULL, 0, address("192.0.2.5", 0), NULL);
	resolvers[7].if_index = 77; /* no such interface */
	configuration.n_scoped_resolver = 2;
	uDNS_SetupDNSConfig(&mDNSStorage);
	askAll("domains and an interface's");

	uDNS_SetupDNSConfig(&mDNSStorage);
	askAll("the same again");

	/* (no domain and an earlier order: before the default one) */
	list[1] = resolver(1, NULL, 100, address("192.0.2.6", 0), NULL);
	configuration.n_resolver = 2;
	configuration.n_scoped_resolver = 0;
	uDNS_SetupDNSConfig(&mDNSStorage);
	askAll("one for everything, first");

	configuration.n_resolver = 0;
	uDNS_SetupDNSConfig(&mDNSStorage);
	askAll("all gone");
	printf("every configuration is freed: %s\n", copies > 0 && copies == frees ? "yes" : "no");
	return 0;
}
