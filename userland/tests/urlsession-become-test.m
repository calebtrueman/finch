/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* A data task that becomes a download task when its response comes (NSURLSessionResponseBecomeDownload): what the
   delegate is told, in which order, and where the file goes. The server is in the test. */
#import <Foundation/Foundation.h>
#import <arpa/inet.h>
#import <netinet/in.h>
#import <stdio.h>
#import <sys/socket.h>
#import <unistd.h>

@interface NSURLSessionTask (Private)
@property (copy) NSString *_pathToDownloadTaskFile;
@end

static int port;

static void
serve(int s)
{
    for (;;) {
        int fd = accept(s, NULL, NULL), on = 1;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
        [NSThread detachNewThreadWithBlock:^{
            char in[8192];
            size_t n = 0;
            ssize_t r;
            while (n < sizeof in - 1 && (r = read(fd, in + n, sizeof in - 1 - n)) > 0) {
                n += (size_t)r;
                in[n] = 0;
                if (strstr(in, "\r\n\r\n"))
                    break;
            }
            in[n] = 0;
            size_t size = strstr(in, "/big") ? 3000000 : strstr(in, "/half") || strstr(in, "/broken") ? 200000 : strstr(in, "/empty") ? 0 : 12;
            char *body = malloc(size + 1);
            memset(body, 'x', size);
            if (size == 12)
                memcpy(body, "hello, file\n", 12);
            char *range = strcasestr(in, "\r\nRange: bytes=");
            size_t from = range ? (size_t)atol(range + 15) : 0;
            BOOL missing = strstr(in, "/missing") != NULL;
            dprintf(fd, "HTTP/1.1 %s\r\nContent-Type: application/x-finch\r\nETag: \"one\"\r\nContent-Length: %zu\r\nConnection: close\r\n", range ? "206 Partial Content" : missing ? "404 Not Found" : "200 OK", size - from);
            if (range)
                dprintf(fd, "Content-Range: bytes %zu-%zu/%zu\r\n", from, size - 1, size);
            dprintf(fd, "\r\n");
            BOOL half = !range && (strstr(in, "/half") || strstr(in, "/broken"));
            write(fd, body + from, half ? size / 2 : size - from);
            for (size_t at = size / 2; half && strstr(in, "/half") && at < size - 1000 && write(fd, body + at, 100) == 100; at += 100)
                usleep(20000); /* slowly, until the client goes */
            if (half && strstr(in, "/broken"))
                usleep(300000);
            free(body);
            close(fd);
        }];
    }
}

@interface Delegate : NSObject <NSURLSessionDataDelegate, NSURLSessionDownloadDelegate>
@property NSURLSessionResponseDisposition answer;
@property NSString *folder, *path;
@property NSURLSessionDownloadTask *download;
@property NSData *resume;
@property int64_t written;
@property int ended;
@property dispatch_semaphore_t done, half;
@end

@implementation Delegate
- (const char *)which:(NSURLSessionTask *)t { return t == self.download ? "the download" : [t isKindOfClass:[NSURLSessionDownloadTask class]] ? "a download" : "the data task"; }
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveResponse:(NSURLResponse *)r completionHandler:(void (^)(NSURLSessionResponseDisposition))answer
{
    printf("  response %ld, %lld bytes\n", (long)((NSHTTPURLResponse *)r).statusCode, r.expectedContentLength);
    if (self.path)
        t._pathToDownloadTaskFile = self.path;
    answer(self.answer);
}
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveData:(NSData *)d { printf("  data for the data task\n"); }
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didBecomeDownloadTask:(NSURLSessionDownloadTask *)d
{
    self.download = d;
    printf("  became a download: number %ld and %ld, state %ld and %ld, %s, %s, description %s, priority %.2f\n", (long)t.taskIdentifier, (long)d.taskIdentifier,
           (long)t.state, (long)d.state, d.originalRequest.URL.path.UTF8String, d.response == t.response ? "the same response" : d.response ? "another response" : "no response",
           d.taskDescription.UTF8String, d.priority);
    if (self.path)
        printf("  the file is there: %d, its path %d\n", [[NSFileManager defaultManager] fileExistsAtPath:self.path], [d._pathToDownloadTaskFile isEqual:self.path]);
}
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didWriteData:(int64_t)n totalBytesWritten:(int64_t)total totalBytesExpectedToWrite:(int64_t)expected
{
    self.written += n;
    if (self.written != total)
        printf("  %lld written, not %lld\n", self.written, total);
    if (total == expected)
        printf("  %s wrote all %lld\n", [self which:t], total);
    if (total >= 100000 && expected == 200000)
        dispatch_semaphore_signal(self.half);
}
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didResumeAtOffset:(int64_t)at expectedTotalBytes:(int64_t)expected
{
    printf("  went on at %s of %lld\n", at >= 100000 && at < 200000 ? "half or more" : "less than half", expected);
    self.written = at;
}
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didFinishDownloadingToURL:(NSURL *)url
{
    NSData *d = [NSData dataWithContentsOfURL:url];
    printf("  %s has a file of %lu, %s, %s\n", [self which:t], (unsigned long)d.length, d.length < 50 ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding].UTF8String : "many",
           self.path ? ([url.path isEqual:self.path] ? "where it was to go" : "elsewhere") : [url.lastPathComponent hasPrefix:@"CFNetworkDownload_"] ? "a temporary one" : "named otherwise");
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didFinishCollectingMetrics:(NSURLSessionTaskMetrics *)m
{
    printf("  metrics of %s\n", [self which:t]);
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)e
{
    NSData *resume = e.userInfo[NSURLSessionDownloadTaskResumeData];
    printf("  %s ended: %s %ld%s, received %s of %lld, state %ld\n", [self which:t], e ? e.domain.UTF8String : "no error", (long)e.code, resume ? ", can go on" : "",
           t.countOfBytesReceived == t.countOfBytesExpectedToReceive ? "all" : t.countOfBytesReceived >= 100000 ? "some" : t.countOfBytesReceived ? "a little" : "nothing", t.countOfBytesExpectedToReceive, (long)t.state);
    self.resume = resume ?: self.resume;
    self.ended++;
    if (t == self.download || self.answer != NSURLSessionResponseBecomeDownload || [t isKindOfClass:[NSURLSessionDownloadTask class]])
        dispatch_semaphore_signal(self.done);
}
- (void)wait
{
    if (dispatch_semaphore_wait(self.done, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC)))
        printf("  no end\n");
    usleep(200000);
}
@end

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        int s = socket(AF_INET, SOCK_STREAM, 0);
        struct sockaddr_in a = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
        socklen_t n = sizeof a;
        if (bind(s, (struct sockaddr *)&a, sizeof a) || listen(s, 20) || getsockname(s, (struct sockaddr *)&a, &n))
            return 1;
        port = ntohs(a.sin_port);
        [NSThread detachNewThreadWithBlock:^{ serve(s); }];
        NSString *folder = [NSTemporaryDirectory() stringByAppendingFormat:@"finch-become-%d", getpid()];
        [[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];

        Delegate *d = [Delegate new];
        d.done = dispatch_semaphore_create(0);
        d.half = dispatch_semaphore_create(0);
        d.folder = folder;
        NSURLSession *session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration] delegate:d delegateQueue:nil];
        NSURLSessionDataTask *(^start)(NSString *) = ^(NSString *path) {
            NSURLSessionDataTask *t = [session dataTaskWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d%@", port, path]]];
            t.taskDescription = @"mine";
            t.priority = .75;
            d.written = 0;
            d.download = nil;
            d.resume = nil;
            d.half = dispatch_semaphore_create(0);
            printf("%s\n", path.UTF8String);
            [t resume];
            return t;
        };
        d.answer = NSURLSessionResponseBecomeDownload;
        for (NSString *path in @[ @"/small", @"/big", @"/empty", @"/missing" ]) {
            NSURLSessionDataTask *t = start(path);
            [d wait];
            printf("  the data task: state %ld, %s, received %lld\n", (long)t.state, t.error ? t.error.description.UTF8String : "no error", t.countOfBytesReceived);
        }
        printf("a download from the start, of what isn't there\n");
        d.written = 0;
        [[session downloadTaskWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/missing", port]]] resume];
        [d wait];
        d.path = [folder stringByAppendingPathComponent:@"named"];
        start(@"/small");
        [d wait];
        printf("  afterwards the file is there: %d\n", [[NSFileManager defaultManager] fileExistsAtPath:d.path]);
        d.path = nil;

        printf("the connection breaks\n");
        start(@"/broken");
        [d wait];
        printf("cancelled, keeping what came\n");
        start(@"/half");
        dispatch_semaphore_wait(d.half, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
        __block NSData *kept;
        [d.download cancelByProducingResumeData:^(NSData *data) { kept = data; }];
        [d wait];
        printf("  the handler's data %d, the error's %d\n", kept != nil, d.resume != nil);
        d.download = nil;
        if (kept) {
            [[session downloadTaskWithResumeData:kept] resume];
            [d wait];
        }
        printf("cancelled by the data task\n");
        NSURLSessionDataTask *t = start(@"/half");
        dispatch_semaphore_wait(d.half, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
        [t cancel];
        usleep(300000);
        printf("  the download goes on: %d\n", d.download.state == NSURLSessionTaskStateRunning);
        [d.download cancel];
        [d wait];
        printf("refused\n");
        d.answer = NSURLSessionResponseCancel;
        start(@"/small");
        [d wait];
        [[NSFileManager defaultManager] removeItemAtPath:folder error:NULL];
        printf("done\n");
    }
    return 0;
}
