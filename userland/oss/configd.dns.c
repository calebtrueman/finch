/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The DNS configuration that configd gives to dns_configuration_copy(), and
 * through it to libresolv, scutil --dns and browsers.
 *
 * libsystem_configuration asks the XPC service below and expands the answer
 * in place. The layout is the one of the pinned configd-1405.100.8's
 * dnsinfo_private.h: a header, then attributes (type, length, bytes), numbers
 * in network byte order, and the space that the lists of pointers will need.
 *
 * Finch's settings end up in /etc/resolv.conf, so that is where the default
 * resolver comes from; /etc/resolver adds one for each file, as on macOS. The
 * names that belong to multicast DNS have resolvers of their own. A network
 * service (a VPN's, say) adds supplemental resolvers for the domains it asks
 * for, and a resolver scoped to its interface, which answers what is asked on
 * that interface alone; the default one is there scoped as well. The answer is
 * made anew for each request, and a notification tells when it changed.
 */
#include <arpa/inet.h>
#include <dirent.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <mach/mach_time.h>
#include <net/if.h>
#include <netdb.h>
#include <netinet/in.h>
#include <notify.h>
#include <resolv.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>
#include <xpc/xpc.h>

#include "dnsinfo.h"
#include "dnsinfo_private.h"

#include "configd.dns.h"

#define DNS_SERVICE "com.apple.SystemConfiguration.DNSConfiguration"
#define DNS_NOTIFY_KEY "com.apple.system.SystemConfiguration.dns_configuration"
#ifndef DNS_RESOLV_CONF
#define DNS_RESOLV_CONF "/etc/resolv.conf"
#define DNS_RESOLVER_FOLDER "/etc/resolver"
#endif

enum {
	REQUEST_COPY = 0x10001,
	REQUEST_ACKNOWLEDGE,
	MAX_FILE = 64 * 1024,
	MAX_CONFIGURATION = 512 * 1024, /* the reader takes 1 MiB, lists included */
	MAX_RESOLVER_FILES = 256,
	REACHABLE = 1 << 1,
	IS_LOCAL_ADDRESS = 1 << 16,
	IS_DIRECT = 1 << 17,
};

/* --- bytes that grow --- */

typedef struct {
	uint8_t *bytes;
	size_t length, size;
	bool failed;
} Bytes;

static void
append(Bytes *b, const void *bytes, size_t length)
{
	if (b->failed || length > MAX_CONFIGURATION || b->length + length > MAX_CONFIGURATION) {
		b->failed = true;
		return;
	}
	if (b->length + length > b->size) {
		size_t size = (b->length + length) * 2;
		uint8_t *grown = realloc(b->bytes, size);
		if (grown == NULL) {
			b->failed = true;
			return;
		}
		b->bytes = grown;
		b->size = size;
	}
	if (length != 0)
		memcpy(b->bytes + b->length, bytes, length);
	b->length += length;
}

static void
appendAttribute(Bytes *b, uint32_t type, const void *bytes, size_t length)
{
	size_t rounded = (length + 3) & ~(size_t)3;
	if (rounded > MAX_CONFIGURATION) {
		b->failed = true;
		return;
	}
	dns_attribute_t header = { .type = htonl(type), .length = htonl((uint32_t)(sizeof(header) + rounded)) };
	append(b, &header, sizeof(header));
	append(b, bytes, length);
	append(b, "\0\0\0", rounded - length);
}

static void
appendText(Bytes *b, uint32_t type, const char *text)
{
	appendAttribute(b, type, text, strlen(text) + 1);
}

/* --- one resolver --- */

typedef struct {
	dns_resolver_t values; /* the numbers, in host order */
	Bytes attributes;
	uint32_t pointers; /* how many the lists will need */
	bool hasDomain, hasFlags;
	char route[IFNAMSIZ]; /* the interface that leads to the first server */
	char *addresses[MAXNS]; /* the servers as they were given, for a copy */
} Resolver;

typedef struct {
	dns_config_t values;
	Bytes attributes;
	uint32_t padding;
} Configuration;

static void
discard(Resolver *r)
{
	free(r->attributes.bytes);
	for (int i = 0; i < MAXNS; i++)
		free(r->addresses[i]);
	memset(r, 0, sizeof(*r));
}

static void
addResolver(Configuration *c, Resolver *r)
{
	_dns_resolver_buf_t head;
	memset(&head, 0, sizeof(head));
	head.resolver.n_nameserver = (int32_t)htonl((uint32_t)r->values.n_nameserver);
	head.resolver.port = htons(r->values.port);
	head.resolver.n_search = (int32_t)htonl((uint32_t)r->values.n_search);
	head.resolver.n_sortaddr = (int32_t)htonl((uint32_t)r->values.n_sortaddr);
	head.resolver.timeout = htonl(r->values.timeout);
	head.resolver.search_order = htonl(r->values.search_order);
	head.resolver.if_index = htonl(r->values.if_index);
	head.resolver.flags = htonl(r->values.flags);
	head.resolver.reach_flags = htonl(r->values.reach_flags);
	head.n_attribute = htonl((uint32_t)r->attributes.length);

	Bytes whole = {0};
	append(&whole, &head, sizeof(head));
	append(&whole, r->attributes.bytes, r->attributes.length);
	if (r->attributes.failed || whole.failed) {
		c->attributes.failed = true;
	} else {
		bool scoped = (r->values.flags & DNS_RESOLVER_FLAGS_SCOPED) != 0;
		appendAttribute(&c->attributes,
		    scoped ? CONFIG_ATTRIBUTE_SCOPED_RESOLVER : CONFIG_ATTRIBUTE_RESOLVER,
		    whole.bytes, whole.length);
		if (scoped)
			c->values.n_scoped_resolver++;
		else
			c->values.n_resolver++;
		/* one pointer to it, and those in its own lists */
		c->padding += (1 + r->pointers) * (uint32_t)sizeof(uint64_t);
	}
	free(whole.bytes);
	discard(r);
}

/* --- what the network says --- */

static bool
sameAddress(const struct sockaddr *a, const struct sockaddr *b, const struct sockaddr *mask)
{
	if (a == NULL || b == NULL || a->sa_family != b->sa_family)
		return false;
	const uint8_t *x, *y, *m = NULL;
	size_t length;
	if (a->sa_family == AF_INET) {
		x = (const uint8_t *)&((const struct sockaddr_in *)(const void *)a)->sin_addr;
		y = (const uint8_t *)&((const struct sockaddr_in *)(const void *)b)->sin_addr;
		if (mask)
			m = (const uint8_t *)&((const struct sockaddr_in *)(const void *)mask)->sin_addr;
		length = 4;
	} else if (a->sa_family == AF_INET6) {
		x = (const uint8_t *)&((const struct sockaddr_in6 *)(const void *)a)->sin6_addr;
		y = (const uint8_t *)&((const struct sockaddr_in6 *)(const void *)b)->sin6_addr;
		if (mask)
			m = (const uint8_t *)&((const struct sockaddr_in6 *)(const void *)mask)->sin6_addr;
		length = 16;
	} else {
		return false;
	}
	for (size_t i = 0; i < length; i++)
		if ((x[i] ^ y[i]) & (m ? m[i] : 0xff))
			return false;
	return true;
}

/* Whether there is a way to a server, and over which interface. Connecting a
 * datagram socket looks the route up and sends nothing. */
static uint32_t
reachability(const struct sockaddr *server, const struct ifaddrs *all, char name[IFNAMSIZ])
{
	union {
		struct sockaddr sa;
		struct sockaddr_storage storage;
	} to, from;
	name[0] = '\0';
	memset(&to, 0, sizeof(to));
	memcpy(&to, server, server->sa_len);
	if (server->sa_family == AF_INET)
		((struct sockaddr_in *)&to)->sin_port = htons(53);
	else
		((struct sockaddr_in6 *)&to)->sin6_port = htons(53);
	int fd = socket(server->sa_family, SOCK_DGRAM, 0);
	if (fd < 0)
		return 0;
	socklen_t length = sizeof(from);
	bool found = connect(fd, &to.sa, server->sa_len) == 0 && getsockname(fd, &from.sa, &length) == 0;
	close(fd);
	if (!found)
		return 0;
	uint32_t flags = REACHABLE;
	for (const struct ifaddrs *i = all; i; i = i->ifa_next) {
		if (sameAddress(i->ifa_addr, &from.sa, NULL) && name[0] == '\0')
			strlcpy(name, i->ifa_name, IFNAMSIZ);
		if (sameAddress(i->ifa_addr, server, NULL))
			flags |= IS_LOCAL_ADDRESS | IS_DIRECT;
		else if (i->ifa_netmask && !(i->ifa_flags & IFF_POINTOPOINT) &&
		    sameAddress(i->ifa_addr, server, i->ifa_netmask))
			flags |= IS_DIRECT;
	}
	return flags;
}

/* Which kinds of address are worth asking for: those this computer has. */
static uint32_t
requestFlags(const struct ifaddrs *all)
{
	uint32_t flags = 0;
	for (const struct ifaddrs *i = all; i; i = i->ifa_next) {
		if (i->ifa_addr == NULL || (i->ifa_flags & IFF_LOOPBACK) || !(i->ifa_flags & IFF_UP))
			continue;
		if (i->ifa_addr->sa_family == AF_INET)
			flags |= DNS_RESOLVER_FLAGS_REQUEST_A_RECORDS;
		else if (i->ifa_addr->sa_family == AF_INET6 && !IN6_IS_ADDR_LINKLOCAL(
		    &((const struct sockaddr_in6 *)(const void *)i->ifa_addr)->sin6_addr))
			flags |= DNS_RESOLVER_FLAGS_REQUEST_AAAA_RECORDS;
	}
	return flags;
}

/* --- the files (resolver(5)) --- */

static bool
number(const char *word, uint32_t most, uint32_t *value)
{
	char *end;
	errno = 0;
	long long n = strtoll(word, &end, 0);
	if (end == word || *end != '\0' || errno != 0 || n < 0 || n > most)
		return false;
	*value = (uint32_t)n;
	return true;
}

static struct addrinfo *
numericAddress(const char *text)
{
	struct addrinfo hints = { .ai_flags = AI_NUMERICHOST, .ai_socktype = SOCK_DGRAM }, *found = NULL;
	if (getaddrinfo(text, NULL, &hints, &found) != 0)
		return NULL;
	if (found->ai_family != AF_INET && found->ai_family != AF_INET6) {
		freeaddrinfo(found);
		return NULL;
	}
	return found;
}

static void
addServer(Resolver *r, char *word, const struct ifaddrs *all)
{
	uint32_t port = 0;
	char *given = strdup(word);
	struct addrinfo *found = numericAddress(word);
	if (found == NULL) {
		/* address.port */
		char *dot = strrchr(word, '.');
		if (dot == NULL || !number(dot + 1, UINT16_MAX, &port)) {
			free(given);
			return;
		}
		*dot = '\0';
		if ((found = numericAddress(word)) == NULL) {
			free(given);
			return;
		}
	}
	struct sockaddr *sa = found->ai_addr;
	bool loopback;
	if (sa->sa_family == AF_INET) {
		struct sockaddr_in *in = (struct sockaddr_in *)(void *)sa;
		in->sin_port = htons((uint16_t)port);
		loopback = ntohl(in->sin_addr.s_addr) == INADDR_LOOPBACK;
	} else {
		struct sockaddr_in6 *in6 = (struct sockaddr_in6 *)(void *)sa;
		in6->sin6_port = htons((uint16_t)port);
		loopback = IN6_IS_ADDR_LOOPBACK(&in6->sin6_addr);
	}
	char name[IFNAMSIZ];
	uint32_t flags = reachability(sa, all, name);
	/* the first server's, or a better one's */
	if (r->values.n_nameserver == 0 || (flags != 0 && r->values.reach_flags == 0))
		r->values.reach_flags = flags;
	if (r->route[0] == '\0' && !loopback)
		strlcpy(r->route, name, sizeof(r->route));
	if (loopback && !r->hasFlags)
		r->values.flags |= DNS_RESOLVER_FLAGS_REQUEST_ALL_RECORDS;
	appendAttribute(&r->attributes, RESOLVER_ATTRIBUTE_ADDRESS, sa, sa->sa_len);
	r->addresses[r->values.n_nameserver++] = given;
	r->pointers++;
	freeaddrinfo(found);
}

static void
setInterface(Resolver *r, const char *name)
{
	unsigned int index = if_nametoindex(name);
	if (index == 0 || r->values.if_index != 0)
		return;
	r->values.if_index = index;
	appendText(&r->attributes, RESOLVER_ATTRIBUTE_INTERFACE_NAME, name);
}

static void
addSortAddress(Resolver *r, char *word)
{
	dns_sortaddr_t sort;
	char *mask = strpbrk(word, "/&");
	if (mask)
		*mask++ = '\0';
	if (inet_aton(word, &sort.address) == 0)
		return;
	if (mask == NULL || inet_aton(mask, &sort.mask) == 0) {
		uint32_t a = ntohl(sort.address.s_addr);
		sort.mask.s_addr = htonl(IN_CLASSA(a) ? IN_CLASSA_NET : IN_CLASSB(a) ? IN_CLASSB_NET : IN_CLASSC_NET);
	}
	appendAttribute(&r->attributes, RESOLVER_ATTRIBUTE_SORTADDR, &sort, sizeof(sort));
	r->values.n_sortaddr++;
	r->pointers++;
}

static char *
trimDots(char *word)
{
	size_t length = strlen(word);
	while (length > 0 && word[length - 1] == '.')
		word[--length] = '\0';
	return length > 0 ? word : NULL;
}

/* Read a file into a resolver; false if it says nothing. */
static bool
readResolver(const char *path, Resolver *r, const struct ifaddrs *all)
{
	int fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
	if (fd < 0)
		return false;
	struct stat st;
	FILE *f = fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_size <= MAX_FILE ? fdopen(fd, "r") : NULL;
	if (f == NULL) {
		close(fd);
		return false;
	}
	static const char separators[] = " \t\r\n";
	enum { ZONE, FLAGS, INTERFACE, OPTIONS, PORT, SEARCH, ORDER, SORTLIST, TIMEOUT, KINDS };
	static const char *const names[KINDS] = {
		"domain", "flags", "interface", "options", "port", "search", "search_order", "sortlist", "timeout"
	};
	bool seen[KINDS] = {false}, any = false;
	char *line = NULL;
	size_t size = 0;
	while (getline(&line, &size, f) > 0) {
		if (line[0] == '#' || line[0] == ';')
			continue;
		char *save = NULL, *word = strtok_r(line, separators, &save);
		char *value = word ? strtok_r(NULL, separators, &save) : NULL;
		if (value == NULL)
			continue;
		if (strcasecmp(word, "nameserver") == 0) {
			any = true;
			if (r->values.n_nameserver < MAXNS)
				addServer(r, value, all);
			continue;
		}
		int kind = 0;
		while (kind < KINDS && strcasecmp(word, names[kind]) != 0)
			kind++;
		if (kind == KINDS || seen[kind])
			continue;
		seen[kind] = any = true;
		uint32_t n;
		switch (kind) {
		case ZONE:
			if ((value = trimDots(value)) != NULL)
				appendText(&r->attributes, RESOLVER_ATTRIBUTE_DOMAIN, value);
			r->hasDomain = true;
			break;
		case FLAGS:
			r->values.flags = 0;
			for (; value; value = strtok_r(NULL, separators, &save))
				r->values.flags |= strcasecmp(value, "scoped") == 0 ? DNS_RESOLVER_FLAGS_SCOPED :
				    strcasecmp(value, "a") == 0 ? DNS_RESOLVER_FLAGS_REQUEST_A_RECORDS :
				    strcasecmp(value, "aaaa") == 0 ? DNS_RESOLVER_FLAGS_REQUEST_AAAA_RECORDS : 0;
			r->hasFlags = r->values.flags != 0;
			break;
		case INTERFACE:
			setInterface(r, value);
			break;
		case OPTIONS: {
			Bytes options = {0};
			for (; value; value = strtok_r(NULL, separators, &save)) {
				if (options.length)
					append(&options, " ", 1);
				append(&options, value, strlen(value));
			}
			append(&options, "", 1);
			if (!options.failed)
				appendText(&r->attributes, RESOLVER_ATTRIBUTE_OPTIONS, (char *)options.bytes);
			free(options.bytes);
			break;
		}
		case PORT:
			if (number(value, UINT16_MAX, &n))
				r->values.port = (uint16_t)n;
			break;
		case SEARCH:
			for (int i = 0; value && i < MAXDNSRCH; i++, value = strtok_r(NULL, separators, &save)) {
				char *domain = trimDots(value);
				if (domain == NULL)
					continue;
				appendText(&r->attributes, RESOLVER_ATTRIBUTE_SEARCH, domain);
				r->values.n_search++;
				r->pointers++;
			}
			break;
		case ORDER:
			if (number(value, UINT32_MAX, &n))
				r->values.search_order = n;
			break;
		case SORTLIST:
			for (int i = 0; value && i < MAXRESOLVSORT; i++, value = strtok_r(NULL, separators, &save))
				addSortAddress(r, value);
			break;
		case TIMEOUT:
			if (number(value, UINT32_MAX, &n))
				r->values.timeout = n;
			break;
		}
	}
	free(line);
	fclose(f);
	return any;
}

/* --- all of it --- */

static int
byName(const void *a, const void *b)
{
	return strcmp(*(char *const *)a, *(char *const *)b);
}

static void
addFolder(Configuration *c, const struct ifaddrs *all, uint32_t flags)
{
	DIR *folder = opendir(DNS_RESOLVER_FOLDER);
	if (folder == NULL)
		return;
	char *names[MAX_RESOLVER_FILES];
	size_t count = 0;
	for (struct dirent *entry; count < MAX_RESOLVER_FILES && (entry = readdir(folder)) != NULL;)
		if (strcmp(entry->d_name, ".") != 0 && strcmp(entry->d_name, "..") != 0 &&
		    (names[count] = strdup(entry->d_name)) != NULL)
			count++;
	closedir(folder);
	qsort(names, count, sizeof(names[0]), byName);
	for (size_t i = 0; i < count; i++) {
		char path[PATH_MAX];
		Resolver r = {0};
		if ((size_t)snprintf(path, sizeof(path), "%s/%s", DNS_RESOLVER_FOLDER, names[i]) < sizeof(path) &&
		    readResolver(path, &r, all)) {
			if (!r.hasDomain)
				appendText(&r.attributes, RESOLVER_ATTRIBUTE_DOMAIN, names[i]);
			if (r.values.flags == 0)
				r.values.flags = flags;
			addResolver(c, &r);
		} else {
			discard(&r);
		}
		free(names[i]);
	}
}

/* --- network services --- */

ConfigdDNSServices configd_dns_services;

static CFTypeRef
member(CFDictionaryRef dns, CFStringRef key, CFTypeID type)
{
	CFTypeRef value = CFDictionaryGetValue(dns, key);
	return value && CFGetTypeID(value) == type ? value : NULL;
}

/* A string of a list, without the dots at its end; false if it isn't text or is too long. */
static bool
textAt(CFArrayRef list, CFIndex i, char text[NI_MAXHOST])
{
	CFTypeRef value = CFArrayGetValueAtIndex(list, i);
	if (CFGetTypeID(value) != CFStringGetTypeID() || !CFStringGetCString(value, text, NI_MAXHOST, kCFStringEncodingUTF8))
		return false;
	for (size_t n = strlen(text); n > 0 && text[n - 1] == '.';)
		text[--n] = '\0';
	return strpbrk(text, " \t\r\n") == NULL;
}

/* A service's servers, and what goes with them. */
static void
addServiceServers(Resolver *r, CFDictionaryRef dns, const struct ifaddrs *all, uint32_t flags)
{
	char text[NI_MAXHOST];
	CFArrayRef servers = member(dns, CFSTR("ServerAddresses"), CFArrayGetTypeID());
	for (CFIndex i = 0; servers && i < CFArrayGetCount(servers) && r->values.n_nameserver < MAXNS; i++)
		if (textAt(servers, i, text))
			addServer(r, text, all);
	int32_t n;
	CFNumberRef port = member(dns, CFSTR("ServerPort"), CFNumberGetTypeID()), timeout = member(dns, CFSTR("ServerTimeout"), CFNumberGetTypeID());
	if (port && CFNumberGetValue(port, kCFNumberSInt32Type, &n) && n > 0 && n <= UINT16_MAX)
		r->values.port = (uint16_t)n;
	if (timeout && CFNumberGetValue(timeout, kCFNumberSInt32Type, &n) && n > 0)
		r->values.timeout = (uint32_t)n;
	if (r->values.flags == 0)
		r->values.flags = flags;
}

static void
addSearch(Resolver *r, CFDictionaryRef dns)
{
	char text[NI_MAXHOST];
	CFArrayRef domains = member(dns, CFSTR("SearchDomains"), CFArrayGetTypeID());
	for (CFIndex i = 0; domains && i < CFArrayGetCount(domains) && r->values.n_search < MAXDNSRCH; i++)
		if (textAt(domains, i, text) && text[0]) {
			appendText(&r->attributes, RESOLVER_ATTRIBUTE_SEARCH, text);
			r->values.n_search++;
			r->pointers++;
		}
	CFStringRef domain = member(dns, CFSTR("DomainName"), CFStringGetTypeID());
	if (domain && CFStringGetCString(domain, text, sizeof(text), kCFStringEncodingUTF8) && trimDots(text))
		appendText(&r->attributes, RESOLVER_ATTRIBUTE_DOMAIN, text);
}

static CFComparisonResult
byText(const void *a, const void *b, void *context)
{
	(void)context;
	return CFStringCompare(a, b, 0);
}

/* The resolvers for the domains that services ask for, or those scoped to their interfaces.
 * Says which interfaces have one. */
static void
addServices(Configuration *c, CFDictionaryRef services, bool scoped, const struct ifaddrs *all, uint32_t flags,
    CFMutableSetRef interfaces)
{
	CFIndex count = services ? CFDictionaryGetCount(services) : 0;
	if (count == 0)
		return;
	const void **keys = calloc((size_t)count, sizeof(*keys));
	if (keys == NULL)
		return;
	CFDictionaryGetKeysAndValues(services, keys, NULL);
	CFMutableArrayRef names = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
	for (CFIndex i = 0; i < count; i++)
		CFArrayAppendValue(names, keys[i]);
	free(keys);
	CFArraySortValues(names, CFRangeMake(0, count), byText, NULL);
	for (CFIndex i = 0; i < count; i++) {
		CFStringRef service = CFArrayGetValueAtIndex(names, i);
		CFDictionaryRef dns = CFDictionaryGetValue(services, service);
		if (CFGetTypeID(dns) != CFDictionaryGetTypeID() || member(dns, CFSTR("ServerAddresses"), CFArrayGetTypeID()) == NULL)
			continue;
		char name[128] = "", interface[IFNAMSIZ] = "", identifier[sizeof(name) + 32];
		CFStringGetCString(service, name, sizeof(name), kCFStringEncodingUTF8);
		CFStringRef on = member(dns, CFSTR("InterfaceName"), CFStringGetTypeID());
		if (on)
			CFStringGetCString(on, interface, sizeof(interface), kCFStringEncodingUTF8);
		if (scoped) {
			if (interface[0] == '\0' || CFSetContainsValue(interfaces, on))
				continue;
			Resolver r = {0};
			addServiceServers(&r, dns, all, flags);
			setInterface(&r, interface);
			if (r.values.n_nameserver == 0 || r.values.if_index == 0) {
				discard(&r);
				continue;
			}
			addSearch(&r, dns);
			r.values.flags |= DNS_RESOLVER_FLAGS_SCOPED;
			snprintf(identifier, sizeof(identifier), "Scoped: %s 0", interface);
			appendText(&r.attributes, RESOLVER_ATTRIBUTE_CONFIGURATION_ID, identifier);
			CFSetAddValue(interfaces, on);
			addResolver(c, &r);
			continue;
		}
		CFArrayRef domains = member(dns, CFSTR("SupplementalMatchDomains"), CFArrayGetTypeID());
		CFArrayRef orders = member(dns, CFSTR("SupplementalMatchOrders"), CFArrayGetTypeID());
		for (CFIndex d = 0; domains && d < CFArrayGetCount(domains) && d < MAX_RESOLVER_FILES; d++) {
			char domain[NI_MAXHOST];
			Resolver r = {0};
			if (!textAt(domains, d, domain))
				continue;
			addServiceServers(&r, dns, all, flags);
			if (r.values.n_nameserver == 0) {
				discard(&r);
				break;
			}
			/* (no name is every name: the resolver goes before the default one) */
			if (domain[0])
				appendText(&r.attributes, RESOLVER_ATTRIBUTE_DOMAIN, domain);
			if (interface[0])
				setInterface(&r, interface);
			int32_t order = 0;
			CFTypeRef given = orders && d < CFArrayGetCount(orders) ? CFArrayGetValueAtIndex(orders, d) : NULL;
			if (given && CFGetTypeID(given) == CFNumberGetTypeID())
				CFNumberGetValue(given, kCFNumberSInt32Type, &order);
			r.values.search_order = order > 0 ? (uint32_t)order : DEFAULT_SEARCH_ORDER / 2 + (uint32_t)d;
			r.values.flags |= DNS_RESOLVER_FLAGS_SUPPLEMENTAL;
			snprintf(identifier, sizeof(identifier), "Supplemental: %s %ld", name, (long)d);
			appendText(&r.attributes, RESOLVER_ATTRIBUTE_CONFIGURATION_ID, identifier);
			addResolver(c, &r);
		}
	}
	CFRelease(names);
}

uint8_t *
configd_dns_configuration(uint64_t generation, size_t *length)
{
	static const char *const multicast[] = {
		"local", "254.169.in-addr.arpa", "8.e.f.ip6.arpa", "9.e.f.ip6.arpa", "a.e.f.ip6.arpa", "b.e.f.ip6.arpa"
	};
	struct ifaddrs *all = NULL;
	if (getifaddrs(&all) != 0)
		all = NULL;
	uint32_t flags = requestFlags(all);
	Configuration c = {0};

	Resolver first = {0};
	readResolver(DNS_RESOLV_CONF, &first, all);
	first.values.flags &= ~(uint32_t)DNS_RESOLVER_FLAGS_SCOPED; /* this one is everybody's */
	if (first.values.flags == 0)
		first.values.flags = flags;
	if (first.values.search_order == 0)
		first.values.search_order = DEFAULT_SEARCH_ORDER;
	if (first.route[0] != '\0')
		setInterface(&first, first.route);
	appendText(&first.attributes, RESOLVER_ATTRIBUTE_CONFIGURATION_ID, "Default: 0");
	/* (what is asked on an interface goes to scoped resolvers only) */
	Resolver scoped = {0};
	char route[IFNAMSIZ];
	strlcpy(route, first.route, sizeof(route));
	if (route[0] != '\0') {
		for (int i = 0; i < first.values.n_nameserver; i++)
			if (first.addresses[i])
				addServer(&scoped, first.addresses[i], all);
		setInterface(&scoped, route);
		scoped.values.port = first.values.port;
		scoped.values.timeout = first.values.timeout;
		scoped.values.flags = (first.values.flags & DNS_RESOLVER_FLAGS_REQUEST_ALL_RECORDS) | DNS_RESOLVER_FLAGS_SCOPED;
		char identifier[IFNAMSIZ + 16];
		snprintf(identifier, sizeof(identifier), "Scoped: %s 0", route);
		appendText(&scoped.attributes, RESOLVER_ATTRIBUTE_CONFIGURATION_ID, identifier);
	}
	addResolver(&c, &first);

	CFDictionaryRef services = configd_dns_services ? configd_dns_services() : NULL;
	CFMutableSetRef interfaces = CFSetCreateMutable(NULL, 0, &kCFTypeSetCallBacks);
	addServices(&c, services, false, all, flags, interfaces);

	for (uint32_t i = 0; i < sizeof(multicast) / sizeof(multicast[0]); i++) {
		Resolver r = {0};
		char identifier[32];
		appendText(&r.attributes, RESOLVER_ATTRIBUTE_DOMAIN, multicast[i]);
		appendText(&r.attributes, RESOLVER_ATTRIBUTE_OPTIONS, "mdns");
		snprintf(identifier, sizeof(identifier), "Multicast DNS: %u", i);
		appendText(&r.attributes, RESOLVER_ATTRIBUTE_CONFIGURATION_ID, identifier);
		r.values.timeout = 5;
		r.values.search_order = DEFAULT_SEARCH_ORDER + DEFAULT_SEARCH_ORDER / 2 + i * (DEFAULT_SEARCH_ORDER / 1000);
		r.values.flags = flags;
		addResolver(&c, &r);
	}
	addFolder(&c, all, flags);
	addServices(&c, services, true, all, flags, interfaces);
	CFStringRef routeName = CFStringCreateWithCString(NULL, route, kCFStringEncodingUTF8);
	if (scoped.values.if_index != 0 && routeName && !CFSetContainsValue(interfaces, routeName))
		addResolver(&c, &scoped);
	else
		discard(&scoped);
	if (routeName)
		CFRelease(routeName);
	CFRelease(interfaces);
	if (services)
		CFRelease(services);
	if (all)
		freeifaddrs(all);

	_dns_config_buf_t head;
	memset(&head, 0, sizeof(head));
	head.config.n_resolver = (int32_t)htonl((uint32_t)c.values.n_resolver);
	head.config.n_scoped_resolver = (int32_t)htonl((uint32_t)c.values.n_scoped_resolver);
	head.config.generation = generation; /* (these two are the reader's as they are) */
	head.config.version = DNSINFO_VERSION;
	head.n_attribute = htonl((uint32_t)c.attributes.length);
	head.n_padding = htonl(c.padding);
	Bytes whole = {0};
	append(&whole, &head, sizeof(head));
	append(&whole, c.attributes.bytes, c.attributes.length);
	bool failed = whole.failed || c.attributes.failed;
	free(c.attributes.bytes);
	if (failed) {
		free(whole.bytes);
		return NULL;
	}
	*length = whole.length;
	return whole.bytes;
}

/* --- the service (everything below runs on one queue) --- */

static uint8_t *current;
static size_t currentLength;
static dispatch_queue_t queue;

/* Read everything again; say so if it isn't what it was. */
static void
refresh(void)
{
	size_t length = 0;
	uint8_t *now = configd_dns_configuration(0, &length);
	if (now == NULL)
		return;
	bool same = current != NULL && length == currentLength;
	if (same) {
		uint64_t generation = ((_dns_config_buf_t *)(void *)current)->config.generation;
		((_dns_config_buf_t *)(void *)now)->config.generation = generation;
		same = memcmp(now, current, length) == 0;
	}
	if (same) {
		free(now);
		return;
	}
	bool first = current == NULL;
	free(current);
	((_dns_config_buf_t *)(void *)now)->config.generation = mach_absolute_time();
	current = now;
	currentLength = length;
	if (!first)
		notify_post(DNS_NOTIFY_KEY);
}

typedef struct {
	const char *path;
	dispatch_source_t source;
} Watched;

/* What to look at: the file, what holds it (a new one is moved into its
 * place), and the folder of files. */
static Watched watched[] = {
	{ "/etc/resolv.conf", NULL }, { "/private/var/run", NULL }, { "/etc", NULL }, { "/etc/resolver", NULL },
};

static void watch(void);

/* Files are written in several goes and addresses come in groups: look once
 * they're over. */
static void
refreshSoon(void)
{
	static bool waiting;
	if (waiting)
		return;
	waiting = true;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), queue, ^{
		waiting = false;
		watch();
		refresh();
	});
}

void
configd_dns_changed(void)
{
	if (queue)
		dispatch_async(queue, ^{
			refreshSoon();
		});
}

/* Addresses and routes, which say what is reachable and what to ask for. */
static void
watchNetwork(void)
{
	int fd = socket(PF_ROUTE, SOCK_RAW, 0);
	if (fd < 0)
		return;
	(void)fcntl(fd, F_SETFD, FD_CLOEXEC);
	(void)fcntl(fd, F_SETFL, O_NONBLOCK);
	static dispatch_source_t source;
	source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, queue);
	if (source == NULL) {
		close(fd);
		return;
	}
	dispatch_source_set_event_handler(source, ^{
		char message[2048];
		while (recv(fd, message, sizeof(message), 0) > 0)
			;
		refreshSoon();
	});
	dispatch_resume(source);
}

static void
watch(void)
{
	for (size_t i = 0; i < sizeof(watched) / sizeof(watched[0]); i++) {
		if (watched[i].source) {
			dispatch_source_cancel(watched[i].source);
			dispatch_release(watched[i].source);
			watched[i].source = NULL;
		}
		int fd = open(watched[i].path, O_EVTONLY | O_CLOEXEC);
		if (fd < 0)
			continue;
		dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, (uintptr_t)fd,
		    DISPATCH_VNODE_WRITE | DISPATCH_VNODE_EXTEND | DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME, queue);
		if (source == NULL) {
			close(fd);
			continue;
		}
		dispatch_source_set_cancel_handler(source, ^{
			close(fd);
		});
		dispatch_source_set_event_handler(source, ^{
			refreshSoon();
		});
		watched[i].source = source;
		dispatch_resume(source);
	}
}

static void
answer(xpc_connection_t connection, xpc_object_t message)
{
	if (xpc_get_type(message) != XPC_TYPE_DICTIONARY ||
	    xpc_dictionary_get_int64(message, "request_op") != REQUEST_COPY)
		return; /* (an acknowledgement needs nothing done) */
	xpc_object_t reply = xpc_dictionary_create_reply(message);
	if (reply == NULL)
		return;
	refresh();
	if (current)
		xpc_dictionary_set_data(reply, "configuration", current, currentLength);
	xpc_connection_send_message(connection, reply);
	xpc_release(reply);
}

bool
configd_dns_start(void)
{
	queue = dispatch_queue_create(DNS_SERVICE ".server", NULL);
	xpc_connection_t listener = xpc_connection_create_mach_service(DNS_SERVICE, queue,
	    XPC_CONNECTION_MACH_SERVICE_LISTENER);
	if (listener == NULL)
		return false;
	xpc_connection_set_event_handler(listener, ^(xpc_object_t event) {
		if (xpc_get_type(event) != XPC_TYPE_CONNECTION)
			return;
		xpc_connection_t connection = (xpc_connection_t)event;
		xpc_connection_set_target_queue(connection, queue);
		xpc_connection_set_event_handler(connection, ^(xpc_object_t message) {
			answer(connection, message);
		});
		xpc_connection_resume(connection);
	});
	dispatch_async(queue, ^{
		watch();
		watchNetwork();
		refresh();
	});
	xpc_connection_resume(listener);
	return true;
}
