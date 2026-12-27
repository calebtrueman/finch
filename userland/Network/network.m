// SPDX-License-Identifier: MIT OR Apache-2.0
// The C globals Network's header macros name (the C API itself is CAPI*.swift), opaque
// TLS values for the protocol-options API, and DNS-SD glue for the Swift browsers.
#define __APPLE_USE_RFC_3542 1
#import <Foundation/Foundation.h>
#import <Network/Network.h>
#import <Security/Security.h>
#import <dns_sd.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <netinet/in.h>
#import <netinet/in_systm.h>
#import <netinet/ip.h>
#import <stdbool.h>
#import <stdlib.h>

@interface FinchSecurityProtocolOptions : NSObject
@end
@implementation FinchSecurityProtocolOptions
@end

extern sec_protocol_metadata_t _FinchSecProtocolMetadataCreate(void);

/* (+1: Swift declares these with @_silgen_name, so takes their results as owned) */
sec_protocol_options_t finch_network_sec_protocol_options_create(void) {
    return (sec_protocol_options_t)[[FinchSecurityProtocolOptions alloc] init];
}

sec_protocol_metadata_t finch_network_sec_protocol_metadata_create(void) {
	return _FinchSecProtocolMetadataCreate();
}

/* --- QUIC's sockets --- */

/* Has the socket say which of this machine's addresses each packet came to (QUIC answers from the
 * same one), and has packets too long for the path dropped, not cut up (RFC 9000, 14). */
void finch_network_udp_prepare(int fd, int family) {
    int on = 1, size = 1 << 20;
    setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, sizeof(size));
    setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, sizeof(size));
    if (family == AF_INET6) {
        setsockopt(fd, IPPROTO_IPV6, IPV6_RECVPKTINFO, &on, sizeof(on));
        setsockopt(fd, IPPROTO_IPV6, IPV6_DONTFRAG, &on, sizeof(on));
    } else {
        setsockopt(fd, IPPROTO_IP, IP_RECVPKTINFO, &on, sizeof(on));
        setsockopt(fd, IPPROTO_IP, IP_DONTFRAG, &on, sizeof(on));
    }
}

/* A packet, where it's from and which address it came to; `local` keeps its port. */
ssize_t finch_network_udp_receive(int fd, void *data, size_t capacity, struct sockaddr_storage *remote,
                                  struct sockaddr_storage *local) {
    union { struct cmsghdr header; char space[256]; } control;
    struct iovec part = {data, capacity};
    struct msghdr message = {.msg_name = remote, .msg_namelen = sizeof(*remote), .msg_iov = &part, .msg_iovlen = 1,
                             .msg_control = &control, .msg_controllen = sizeof(control)};
    ssize_t count = recvmsg(fd, &message, 0);
    if (count < 0)
        return count;
    for (struct cmsghdr *c = CMSG_FIRSTHDR(&message); c; c = CMSG_NXTHDR(&message, c)) {
        if (c->cmsg_level == IPPROTO_IPV6 && c->cmsg_type == IPV6_PKTINFO && local->ss_family == AF_INET6) {
            struct in6_pktinfo info;
            memcpy(&info, CMSG_DATA(c), sizeof(info));
            ((struct sockaddr_in6 *)local)->sin6_addr = info.ipi6_addr;
            if (IN6_IS_ADDR_LINKLOCAL(&info.ipi6_addr))
                ((struct sockaddr_in6 *)local)->sin6_scope_id = info.ipi6_ifindex;
        } else if (c->cmsg_level == IPPROTO_IP && c->cmsg_type == IP_PKTINFO) {
            struct in_pktinfo info;
            memcpy(&info, CMSG_DATA(c), sizeof(info));
            if (local->ss_family == AF_INET) {
                ((struct sockaddr_in *)local)->sin_addr = info.ipi_addr;
            } else {
                struct in6_addr mapped = IN6ADDR_V4MAPPED_INIT;
                memcpy(&mapped.s6_addr[12], &info.ipi_addr, 4);
                ((struct sockaddr_in6 *)local)->sin6_addr = mapped;
            }
        }
    }
    return count;
}

ssize_t finch_network_udp_send(int fd, const void *data, size_t length, const struct sockaddr_storage *remote,
                               const struct sockaddr_storage *local) {
    union { struct cmsghdr header; char space[256]; } control = {0};
    struct iovec part = {(void *)data, length};
    struct msghdr message = {.msg_name = (void *)remote, .msg_namelen = remote->ss_len, .msg_iov = &part, .msg_iovlen = 1};
    if (local && local->ss_family == AF_INET6 && remote->ss_family == AF_INET6) {
        const struct sockaddr_in6 *from = (const struct sockaddr_in6 *)local;
        message.msg_control = &control;
        if (IN6_IS_ADDR_V4MAPPED(&from->sin6_addr)) {
            struct in_pktinfo info = {0};
            memcpy(&info.ipi_spec_dst, &from->sin6_addr.s6_addr[12], 4);
            control.header = (struct cmsghdr){CMSG_LEN(sizeof(info)), IPPROTO_IP, IP_PKTINFO};
            memcpy(CMSG_DATA(&control.header), &info, sizeof(info));
            message.msg_controllen = CMSG_SPACE(sizeof(info));
        } else {
            struct in6_pktinfo info = {from->sin6_addr, from->sin6_scope_id};
            control.header = (struct cmsghdr){CMSG_LEN(sizeof(info)), IPPROTO_IPV6, IPV6_PKTINFO};
            memcpy(CMSG_DATA(&control.header), &info, sizeof(info));
            message.msg_controllen = CMSG_SPACE(sizeof(info));
        }
    } else if (local && local->ss_family == AF_INET && remote->ss_family == AF_INET) {
        struct in_pktinfo info = {0};
        info.ipi_spec_dst = ((const struct sockaddr_in *)local)->sin_addr;
        message.msg_control = &control;
        control.header = (struct cmsghdr){CMSG_LEN(sizeof(info)), IPPROTO_IP, IP_PKTINFO};
        memcpy(CMSG_DATA(&control.header), &info, sizeof(info));
        message.msg_controllen = CMSG_SPACE(sizeof(info));
    }
    ssize_t count = sendmsg(fd, &message, 0);
    if (count < 0 && errno == EINVAL && message.msg_control) {
        /* (the system chooses the address, then) */
        message.msg_control = NULL;
        message.msg_controllen = 0;
        count = sendmsg(fd, &message, 0);
    }
    return count;
}

typedef void (*FinchDNSBrowseCallback)(void *, uint32_t, uint32_t, int32_t,
                                       const char *, const char *, const char *);
typedef void (*FinchDNSRegisterCallback)(void *, uint32_t, int32_t, const char *, const char *, const char *);
typedef void (*FinchDNSResolveCallback)(void *, uint32_t, uint32_t, int32_t, const char *, const char *, uint16_t,
                                        uint16_t, const unsigned char *);

typedef struct {
    void *client;
    union {
        FinchDNSBrowseCallback browse;
        FinchDNSRegisterCallback registration;
        FinchDNSResolveCallback resolve;
    } callback;
} FinchDNSContext;

typedef struct {
    DNSServiceRef service;
    FinchDNSContext *context;
} FinchDNSHandle;

static FinchDNSHandle *FinchDNSMakeHandle(DNSServiceRef service, FinchDNSContext *context) {
    FinchDNSHandle *handle = malloc(sizeof(*handle));
    if (!handle) {
        DNSServiceRefDeallocate(service);
        free(context);
        return NULL;
    }
    handle->service = service;
    handle->context = context;
    return handle;
}

static void FinchDNSBrowseReply(DNSServiceRef ref, DNSServiceFlags flags, uint32_t interfaceIndex,
                                DNSServiceErrorType error, const char *name, const char *type,
                                const char *domain, void *context) {
    (void)ref;
    FinchDNSContext *state = context;
    state->callback.browse(state->client, flags, interfaceIndex, error, name, type, domain);
}

void *finch_network_dns_browse(const char *type, const char *domain, FinchDNSBrowseCallback callback,
                               void *client, int32_t *error) {
    FinchDNSContext *context = calloc(1, sizeof(*context));
    if (!context) { if (error) *error = kDNSServiceErr_NoMemory; return NULL; }
    context->callback.browse = callback;
    context->client = client;
    DNSServiceRef service = NULL;
    DNSServiceErrorType result = DNSServiceBrowse(&service, 0, kDNSServiceInterfaceIndexAny,
        type, domain, FinchDNSBrowseReply, context);
    if (result != kDNSServiceErr_NoError) {
        free(context);
        if (error) *error = result;
        return NULL;
    }
    FinchDNSHandle *handle = FinchDNSMakeHandle(service, context);
    if (error) *error = handle ? kDNSServiceErr_NoError : kDNSServiceErr_NoMemory;
    return handle;
}

int finch_network_dns_fd(void *service) {
    FinchDNSHandle *handle = service;
    return handle ? DNSServiceRefSockFD(handle->service) : -1;
}

int32_t finch_network_dns_process(void *service) {
    FinchDNSHandle *handle = service;
    return handle ? DNSServiceProcessResult(handle->service) : kDNSServiceErr_BadParam;
}

void finch_network_dns_cancel(void *service) {
    if (!service) return;
    FinchDNSHandle *handle = service;
    DNSServiceRefDeallocate(handle->service);
    free(handle->context);
    free(handle);
}

static void FinchDNSRegisterReply(DNSServiceRef ref, DNSServiceFlags flags, DNSServiceErrorType error,
                                  const char *name, const char *type, const char *domain, void *context) {
    (void)ref;
    FinchDNSContext *state = context;
    state->callback.registration(state->client, flags, error, name, type, domain);
}

void *finch_network_dns_register(const char *name, const char *type, const char *domain,
                                 bool noAutoRename, uint16_t port, const void *txt, uint16_t txtLength,
                                 FinchDNSRegisterCallback callback, void *client, int32_t *error) {
    FinchDNSContext *context = calloc(1, sizeof(*context));
    if (!context) { if (error) *error = kDNSServiceErr_NoMemory; return NULL; }
    context->callback.registration = callback;
    context->client = client;
    DNSServiceRef service = NULL;
    DNSServiceFlags flags = noAutoRename ? kDNSServiceFlagsNoAutoRename : 0;
    DNSServiceErrorType result = DNSServiceRegister(&service, flags, kDNSServiceInterfaceIndexAny,
        name, type, domain, NULL, htons(port), txtLength, txt, FinchDNSRegisterReply, context);
    if (result != kDNSServiceErr_NoError) {
        free(context);
        if (error) *error = result;
        return NULL;
    }
    FinchDNSHandle *handle = FinchDNSMakeHandle(service, context);
    if (error) *error = handle ? kDNSServiceErr_NoError : kDNSServiceErr_NoMemory;
    return handle;
}

static void FinchDNSResolveReply(DNSServiceRef ref, DNSServiceFlags flags, uint32_t interfaceIndex,
                                 DNSServiceErrorType error, const char *fullName, const char *host,
                                 uint16_t port, uint16_t txtLength, const unsigned char *txt, void *context) {
    (void)ref;
    FinchDNSContext *state = context;
    state->callback.resolve(state->client, flags, interfaceIndex, error, fullName, host, port, txtLength, txt);
}

void *finch_network_dns_resolve(const char *name, const char *type, const char *domain, uint32_t interfaceIndex,
                                FinchDNSResolveCallback callback, void *client, int32_t *error) {
    FinchDNSContext *context = calloc(1, sizeof(*context));
    if (!context) { if (error) *error = kDNSServiceErr_NoMemory; return NULL; }
    context->callback.resolve = callback;
    context->client = client;
    DNSServiceRef service = NULL;
    DNSServiceErrorType result = DNSServiceResolve(&service, 0, interfaceIndex, name, type, domain,
        FinchDNSResolveReply, context);
    if (result != kDNSServiceErr_NoError) {
        free(context);
        if (error) *error = result;
        return NULL;
    }
    FinchDNSHandle *handle = FinchDNSMakeHandle(service, context);
    if (error) *error = handle ? kDNSServiceErr_NoError : kDNSServiceErr_NoMemory;
    return handle;
}
