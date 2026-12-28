/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The DNS configuration configd serves, from files of this test's own, read
 * back as dns_configuration_copy() reads it (the pinned configd's code).
 * Nothing here depends on the network this computer is on: its addresses but
 * loopback's are the test's too.
 */
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <stdio.h>
#include <string.h>

/* This computer's loopback addresses, and an interface with those the test says. */
static enum { NoNetwork = 0, IPv4 = 1, IPv6 = 2 } network = IPv4 | IPv6;
static struct ifaddrs *real, entries[32];
static int test_getifaddrs(struct ifaddrs **all)
{
	static struct sockaddr_in v4 = { .sin_len = sizeof(v4), .sin_family = AF_INET, .sin_addr.s_addr = 0x010200c0 };
	static struct sockaddr_in6 v6 = { .sin6_len = sizeof(v6), .sin6_family = AF_INET6, .sin6_addr.s6_addr = { 0x20, 1, 0xd, 0xb8, [15] = 1 } };
	static struct sockaddr_in6 local = { .sin6_len = sizeof(local), .sin6_family = AF_INET6, .sin6_addr.s6_addr = { 0xfe, 0x80, [15] = 1 } };
	int count = 0;
	if (getifaddrs(&real) != 0)
		return -1;
	for (struct ifaddrs *i = real; i && count < 28; i = i->ifa_next)
		if (i->ifa_flags & IFF_LOOPBACK)
			entries[count++] = *i;
	/* (one that is always there, and is no way to anywhere) */
	entries[count++] = (struct ifaddrs){ .ifa_name = "test0", .ifa_flags = IFF_UP, .ifa_addr = (struct sockaddr *)&local };
	if (network & IPv4)
		entries[count++] = (struct ifaddrs){ .ifa_name = "test0", .ifa_flags = IFF_UP, .ifa_addr = (struct sockaddr *)&v4 };
	if (network & IPv6)
		entries[count++] = (struct ifaddrs){ .ifa_name = "test0", .ifa_flags = IFF_UP, .ifa_addr = (struct sockaddr *)&v6 };
	for (int i = 0; i < count; i++)
		entries[i].ifa_next = i + 1 < count ? &entries[i + 1] : NULL;
	*all = entries;
	return 0;
}
static void test_freeifaddrs(struct ifaddrs *all)
{
	(void)all;
	freeifaddrs(real);
}
#define getifaddrs test_getifaddrs
#define freeifaddrs test_freeifaddrs

static char fixtureFile[1024], fixtureFolder[1024];
#define DNS_RESOLV_CONF fixtureFile
#define DNS_RESOLVER_FOLDER fixtureFolder
#include "../oss/configd.dns.c"
#define my_log(level, format, ...) printf("reader: " format "\n", ##__VA_ARGS__)
#include "dnsinfo_internal.h"

static void write_file(const char *name, const char *text)
{
	char path[1100];
	if (name)
		snprintf(path, sizeof(path), "%s/%s", fixtureFolder, name);
	else
		strlcpy(path, fixtureFile, sizeof(path));
	FILE *f = fopen(path, "w");
	fputs(text, f);
	fclose(f);
}

static void show(const char *kind, dns_resolver_t *r)
{
	printf("%s: domain %s, order %u, timeout %u, port %u, options %s, id %s\n", kind, r->domain ? r->domain : "none",
	    r->search_order, r->timeout, r->port, r->options ? r->options : "none", r->cid ? r->cid : "none");
	if (r->options && strcmp(r->options, "mdns") == 0)
		printf("  flags %x\n", r->flags);
	for (int i = 0; i < r->n_nameserver; i++) {
		char text[INET6_ADDRSTRLEN];
		struct sockaddr *sa = r->nameserver[i];
		const void *address = sa->sa_family == AF_INET ? (void *)&((struct sockaddr_in *)(void *)sa)->sin_addr
		                                               : (void *)&((struct sockaddr_in6 *)(void *)sa)->sin6_addr;
		inet_ntop(sa->sa_family, address, text, sizeof(text));
		printf("  server %s port %u length %u\n", text, ntohs(((struct sockaddr_in *)(void *)sa)->sin_port), sa->sa_len);
	}
	for (int i = 0; i < r->n_search; i++)
		printf("  search %s\n", r->search[i]);
	for (int i = 0; i < r->n_sortaddr; i++) {
		char a[INET_ADDRSTRLEN], m[INET_ADDRSTRLEN];
		inet_ntop(AF_INET, &r->sortaddr[i]->address, a, sizeof(a));
		inet_ntop(AF_INET, &r->sortaddr[i]->mask, m, sizeof(m));
		printf("  sort %s %s\n", a, m);
	}
	if (r->n_nameserver)
		printf("  flags %x, reach %x, interface %s\n", r->flags, r->reach_flags, r->if_name ? r->if_name : "none");
}

static void dump(const char *title)
{
	printf("== %s\n", title);
	size_t length = 0;
	uint8_t *bytes = configd_dns_configuration(7, &length);
	if (bytes == NULL) {
		printf("nothing\n");
		return;
	}
	_dns_config_buf_t *copy = _dns_configuration_buffer_create(bytes, length);
	dns_config_t *c = copy ? _dns_configuration_buffer_expand(copy) : NULL;
	if (c == NULL) {
		printf("the reader refuses it\n");
	} else {
		printf("version %u, generation %llu\n", c->version, (unsigned long long)c->generation);
		for (int i = 0; i < c->n_resolver; i++)
			show("resolver", c->resolver[i]);
		for (int i = 0; i < c->n_scoped_resolver; i++)
			show("scoped", c->scoped_resolver[i]);
	}
	free(copy);
	free(bytes);
}

/* Services as the store has them. */
static CFMutableDictionaryRef services;
static CFDictionaryRef copyServices(void)
{
	return CFRetain(services);
}

static CFArrayRef list(const char *words)
{
	CFStringRef all = CFStringCreateWithCString(NULL, words, kCFStringEncodingUTF8);
	CFArrayRef made = CFStringCreateArrayBySeparatingStrings(NULL, all, CFSTR(" "));
	CFRelease(all);
	return made;
}

static void service(CFStringRef name, const char *servers, const char *interface, const char *domains, const char *search, int order)
{
	CFMutableDictionaryRef dns = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	if (servers)
		CFDictionarySetValue(dns, CFSTR("ServerAddresses"), list(servers));
	if (interface)
		CFDictionarySetValue(dns, CFSTR("InterfaceName"), CFStringCreateWithCString(NULL, interface, kCFStringEncodingUTF8));
	if (domains)
		CFDictionarySetValue(dns, CFSTR("SupplementalMatchDomains"), list(domains));
	if (search)
		CFDictionarySetValue(dns, CFSTR("SearchDomains"), list(search));
	if (order) {
		CFNumberRef number = CFNumberCreate(NULL, kCFNumberIntType, &order);
		CFDictionarySetValue(dns, CFSTR("SupplementalMatchOrders"), CFArrayCreate(NULL, (const void **)&number, 1, &kCFTypeArrayCallBacks));
	}
	CFDictionarySetValue(services, name, dns);
}

static void test_services(void)
{
	services = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	configd_dns_services = copyServices;
	dump("no services");
	service(CFSTR("A-VPN"), "127.0.0.2 ::1", "lo0", "corp.test. lab.test", "corp.test", 7);
	service(CFSTR("B-everything"), "127.0.0.3", NULL, " ", NULL, 0);
	service(CFSTR("C-same-interface"), "127.0.0.4", "lo0", NULL, NULL, 0);
	service(CFSTR("D-no-such-interface"), "127.0.0.5", "none9", NULL, NULL, 0);
	service(CFSTR("E-no-servers"), NULL, "lo0", "x.test", NULL, 0);
	service(CFSTR("F-bad-servers"), "not-an-address", "lo0", "x.test", NULL, 0);
	CFDictionarySetValue(services, CFSTR("G-not-a-dictionary"), CFSTR("text"));
	dump("services");
	/* what this computer has no address for isn't asked, but of a server on it */
	network = IPv4;
	dump("services, with IPv4 alone");
	network = NoNetwork;
	dump("services, without a network");
	network = IPv4 | IPv6;
	configd_dns_services = NULL;
}

int main(void)
{
	char root[] = "/tmp/finch-configd-dns.XXXXXX";
	if (mkdtemp(root) == NULL)
		return 1;
	snprintf(fixtureFile, sizeof(fixtureFile), "%s/resolv.conf", root);
	snprintf(fixtureFolder, sizeof(fixtureFolder), "%s/resolver", root);
	dump("no files");
	write_file(NULL, "# comment\n; comment\nnameserver 127.0.0.1\nnameserver ::1\nnameserver 127.0.0.1.5353\nnameserver 127.0.0.9\n"
	                 "nameserver\ndomain example.test.\nsearch a.test. b.test .\nsearch ignored.test\noptions ndots:2 timeout:3\n"
	                 "sortlist 10.0.0.0/255.0.0.0 192.168.1.0\nunknown word\n");
	dump("resolv.conf");
	test_services();
	mkdir(fixtureFolder, 0755);
	write_file("one.test", "nameserver 127.0.0.1\nport 54\ntimeout 9\nsearch_order 3\n");
	write_file("two", "domain two.test\nnameserver not-an-address\nnameserver 127.0.0.1.99999\n");
	write_file("three.test", "flags scoped a\ninterface lo0\nnameserver ::1\n");
	write_file("empty", "");
	write_file("numbers", "port 70000\ntimeout -1\nsearch_order 12x\nnameserver 127.0.0.1\n");
	dump("and /etc/resolver");
	/* more than anybody has: refused files, and a configuration that stays readable */
	char *big = malloc(70000);
	memset(big, 'a', 69999);
	big[69999] = '\0';
	write_file("big", big);
	big[60000] = '\0';
	memcpy(big, "options ", 8);
	for (int i = 0; i < 5; i++) {
		char name[32];
		snprintf(name, sizeof(name), "long%d", i);
		write_file(name, big);
	}
	size_t length = 0;
	uint8_t *bytes = configd_dns_configuration(1, &length);
	printf("== long files: %s\n", bytes && length > 300000 && length < 400000 ? "served" : "wrong");
	free(bytes);
	for (int i = 5; i < 12; i++) {
		char name[32];
		snprintf(name, sizeof(name), "long%d", i);
		write_file(name, big);
	}
	dump("too much");
	free(big);
	const char *names[] = {"one.test", "two", "three.test", "empty", "numbers", "big"};
	char path[1100];
	for (size_t i = 0; i < 6 + 12; i++) {
		if (i < 6)
			snprintf(path, sizeof(path), "%s/%s", fixtureFolder, names[i]);
		else
			snprintf(path, sizeof(path), "%s/long%zu", fixtureFolder, i - 6);
		unlink(path);
	}
	unlink(fixtureFile);
	rmdir(fixtureFolder);
	rmdir(root);
	return 0;
}
