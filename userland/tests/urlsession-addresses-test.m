/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * A host with an IPv4 and an IPv6 address, where one of them doesn't answer: NSURLSession connects by the other
 * without waiting for the first to give up. The host is localhost. An address that doesn't answer is a listening
 * socket whose queue is full: the kernel drops what comes, as a router on the way to nowhere does.
 */
#import <Foundation/Foundation.h>
#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

enum { REFUSES, ANSWERS, SILENT };

static int
bound(int family, int port)
{
    int fd = socket(family, SOCK_STREAM, 0);
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &(int){1}, sizeof(int));
    struct sockaddr_in v4 = {.sin_len = sizeof v4, .sin_family = AF_INET, .sin_port = htons(port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    struct sockaddr_in6 v6 = {.sin6_len = sizeof v6, .sin6_family = AF_INET6, .sin6_port = htons(port), .sin6_addr = IN6ADDR_LOOPBACK_INIT};
    if (family == AF_INET6)
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &(int){1}, sizeof(int));
    if (bind(fd, family == AF_INET ? (struct sockaddr *)&v4 : (struct sockaddr *)&v6, family == AF_INET ? sizeof v4 : sizeof v6) == 0)
        return fd;
    close(fd);
    return -1;
}

static int
port_of(int fd)
{
    struct sockaddr_storage a;
    socklen_t n = sizeof a;
    getsockname(fd, (struct sockaddr *)&a, &n);
    return ntohs(((struct sockaddr_in *)&a)->sin_port); /* (at the same place in both) */
}

static void
serve(int fd, const char *name)
{
    listen(fd, 16);
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        for (int c; (c = accept(fd, NULL, NULL)) >= 0;) {
            char in[4096], out[256];
            if (read(c, in, sizeof in) > 0) {
                int n = snprintf(out, sizeof out, "HTTP/1.1 200 OK\r\nContent-Length: %zu\r\nConnection: close\r\n\r\n%s", strlen(name), name);
                write(c, out, (size_t)n);
            }
            close(c);
        }
    });
}

/* Fill the socket's queue: connections nobody accepts. YES once another one gets no answer. */
static BOOL
silence(int fd, int family)
{
    listen(fd, 1);
    struct sockaddr_storage a;
    socklen_t n = sizeof a;
    getsockname(fd, (struct sockaddr *)&a, &n);
    for (int i = 0; i < 64; i++) {
        int c = socket(family, SOCK_STREAM, 0); /* (kept open) */
        fcntl(c, F_SETFL, O_NONBLOCK);
        connect(c, (struct sockaddr *)&a, n);
        fd_set w;
        FD_ZERO(&w);
        FD_SET(c, &w);
        if (select(c + 1, NULL, &w, NULL, &(struct timeval){0, 300000}) == 0)
            return YES;
    }
    return NO;
}

static void
try(const char *what, int v4, int v6, NSTimeInterval timeout)
{
    int four = -1, six = -1, port = 0;
    for (int i = 0; i < 50 && six < 0; i++) {
        if (four >= 0)
            close(four);
        four = bound(AF_INET, 0), port = port_of(four), six = bound(AF_INET6, port);
    }
    int fds[] = {four, six}, kinds[] = {v4, v6}, families[] = {AF_INET, AF_INET6};
    for (int i = 0; i < 2; i++) {
        if (kinds[i] == ANSWERS)
            serve(fds[i], i ? "IPv6" : "IPv4");
        else if (kinds[i] == SILENT && !silence(fds[i], families[i]))
            printf("(a socket that should be silent answers)\n");
        else if (kinds[i] == REFUSES)
            close(fds[i]);
    }
    NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    configuration.connectionProxyDictionary = @{};
    configuration.timeoutIntervalForRequest = timeout;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    NSDate *start = [NSDate date];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"http://localhost:%d/", port]];
    [[session dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSTimeInterval took = -[start timeIntervalSinceNow];
        NSString *body = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        printf("%s: %ld, by %s, error %ld, %s\n", what, (long)[(NSHTTPURLResponse *)response statusCode],
               v4 == ANSWERS && v6 == ANSWERS && body.length ? "either" : body.length ? body.UTF8String : "none", (long)error.code,
               took < timeout / 2 ? "soon" : took < timeout * 2 ? "at the time limit" : "late");
        if (getenv("VERBOSE"))
            fprintf(stderr, "  %.3f s\n", took);
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    [session invalidateAndCancel];
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        try("both answer", ANSWERS, ANSWERS, 10);
        try("no IPv6", ANSWERS, REFUSES, 10);
        try("no IPv4", REFUSES, ANSWERS, 10);
        try("IPv6 silent", ANSWERS, SILENT, 10);
        try("IPv4 silent", SILENT, ANSWERS, 10);
        try("neither", REFUSES, REFUSES, 10);
        try("both silent", SILENT, SILENT, 3);
        try("IPv6 silent, IPv4 refuses", REFUSES, SILENT, 3);
    }
    return 0;
}
