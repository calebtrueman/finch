/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSURLConnection, the URL loading system's older interface, over NSURLSession (as
 * Apple's is now). A connection loads its request and tells its delegate, on the run
 * loop it was scheduled on (the creating thread's, in the default mode, unless
 * scheduled elsewhere) or on its delegate queue: redirections, authentication, the
 * response, the data as it comes, then the end or the failure. The synchronous and
 * block forms wait on, or call back with, the same load.
 *
 * Every connection's task is in one session (Loader), whose delegate passes each call
 * on to the connection it's for.
 */
#import <Foundation/Foundation.h>
#import <objc/message.h>

@interface NSURLProtocol (FinchPrivate)
+ (NSArray<Class> *)_finchRegisteredClasses;
@end

@interface NSURLConnection (FinchLoading)
- (void)_finchDeliver:(void (^)(void))block;
- (void)_finchTell:(void (^)(id delegate))block;
- (void)_finchChallenge:(NSURLAuthenticationChallenge *)challenge
             completion:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completion;
- (void)_finchRedirect:(NSHTTPURLResponse *)response to:(NSURLRequest *)request completion:(void (^)(NSURLRequest *))completion;
- (void)_finchEnd:(NSError *)error;
@end

/* A challenge's answers, to the session's completion handler (once). */
@interface _FinchChallengeSender : NSObject <NSURLAuthenticationChallengeSender> {
@public
    void (^_completion)(NSURLSessionAuthChallengeDisposition, NSURLCredential *);
}
@end

@implementation _FinchChallengeSender
- (void)dealloc
{
    [self _answer:NSURLSessionAuthChallengeCancelAuthenticationChallenge credential:nil];
    [super dealloc];
}
- (void)_answer:(NSURLSessionAuthChallengeDisposition)disposition credential:(NSURLCredential *)credential
{
    void (^completion)(NSURLSessionAuthChallengeDisposition, NSURLCredential *) = nil;
    @synchronized(self) {
        completion = _completion;
        _completion = nil;
    }
    if (completion)
        completion(disposition, credential);
    [completion release];
}
- (void)useCredential:(NSURLCredential *)c forAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
{
    [self _answer:NSURLSessionAuthChallengeUseCredential credential:c];
}
- (void)continueWithoutCredentialForAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
{
    [self _answer:NSURLSessionAuthChallengeUseCredential credential:nil];
}
- (void)cancelAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
{
    [self _answer:NSURLSessionAuthChallengeCancelAuthenticationChallenge credential:nil];
}
- (void)performDefaultHandlingForAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
{
    [self _answer:NSURLSessionAuthChallengePerformDefaultHandling credential:nil];
}
- (void)rejectProtectionSpaceAndContinueWithChallenge:(NSURLAuthenticationChallenge *)challenge
{
    [self _answer:NSURLSessionAuthChallengeRejectProtectionSpace credential:nil];
}
@end

@interface _FinchConnectionLoader : NSObject <NSURLSessionDataDelegate> {
    NSURLSession *_session;
    NSMapTable<NSURLSessionTask *, NSURLConnection *> *_connections;
}
@end

@implementation _FinchConnectionLoader

+ (_FinchConnectionLoader *)shared
{
    static _FinchConnectionLoader *loader;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ loader = [self new]; });
    return loader;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _connections = [[NSMapTable strongToStrongObjectsMapTable] retain];
        _session = [[NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration defaultSessionConfiguration]
                                                  delegate:self delegateQueue:nil] retain];
    }
    return self;
}

- (NSURLSessionTask *)taskForConnection:(NSURLConnection *)connection request:(NSURLRequest *)request
{
    NSURLSessionTask *task = [_session dataTaskWithRequest:request];
    @synchronized(self) {
        [_connections setObject:connection forKey:task];
    }
    return task;
}

- (NSURLConnection *)_connectionFor:(NSURLSessionTask *)task
{
    @synchronized(self) {
        return [[[_connections objectForKey:task] retain] autorelease];
    }
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))completion
{
    NSURLConnection *c = [self _connectionFor:task];
    if (c)
        [c _finchRedirect:response to:request completion:completion];
    else
        completion(request);
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
    completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completion
{
    NSURLConnection *c = [self _connectionFor:task];
    if (c)
        [c _finchChallenge:challenge completion:completion];
    else
        completion(NSURLSessionAuthChallengePerformDefaultHandling, nil);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)response
    completionHandler:(void (^)(NSURLSessionResponseDisposition))completion
{
    NSURLConnection *c = [self _connectionFor:task];
    [c _finchTell:^(id d) {
        if ([d respondsToSelector:@selector(connection:didReceiveResponse:)])
            [d connection:c didReceiveResponse:response];
    }];
    completion(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data
{
    NSURLConnection *c = [self _connectionFor:task];
    [c _finchTell:^(id d) {
        SEL whole = @selector(connection:didReceiveData:lengthReceived:); /* (WebKit's: with the bytes that came for it) */
        if ([d respondsToSelector:whole])
            ((void (*)(id, SEL, id, id, long long))objc_msgSend)(d, whole, c, data, (long long)data.length);
        else if ([d respondsToSelector:@selector(connection:didReceiveData:)])
            [d connection:c didReceiveData:data];
    }];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didSendBodyData:(int64_t)sent
    totalBytesSent:(int64_t)total totalBytesExpectedToSend:(int64_t)expected
{
    NSURLConnection *c = [self _connectionFor:task];
    [c _finchTell:^(id d) {
        if ([d respondsToSelector:@selector(connection:didSendBodyData:totalBytesWritten:totalBytesExpectedToWrite:)])
            [d connection:c didSendBodyData:(NSInteger)sent totalBytesWritten:(NSInteger)total totalBytesExpectedToWrite:(NSInteger)expected];
    }];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error
{
    NSURLConnection *c = [self _connectionFor:task];
    @synchronized(self) {
        [_connections removeObjectForKey:task];
    }
    [c _finchEnd:error];
}

@end

@implementation NSURLConnection {
    NSURLRequest *_original, *_current;
    id _delegate;
    NSURLSessionTask *_task;
    NSMutableArray *_schedules; /* (run loop, mode) pairs */
    NSOperationQueue *_queue;
    BOOL _started, _cancelled, _defers;
    NSMutableArray *_waiting; /* what the delegate's queue has still to run, the one running first */
    NSMutableArray *_held; /* what the delegate is to hear when it no longer defers */
}

+ (BOOL)canHandleRequest:(NSURLRequest *)request
{
    NSString *scheme = request.URL.scheme.lowercaseString;
    if ([@[ @"http", @"https", @"file", @"data", @"about" ] containsObject:scheme ?: @""])
        return YES;
    for (Class c in [NSURLProtocol _finchRegisteredClasses])
        if ([c canInitWithRequest:request])
            return YES;
    return NO;
}

+ (NSURLConnection *)connectionWithRequest:(NSURLRequest *)request delegate:(id)delegate
{
    return [[[self alloc] initWithRequest:request delegate:delegate] autorelease];
}

- (instancetype)initWithRequest:(NSURLRequest *)request delegate:(id)delegate startImmediately:(BOOL)startImmediately
{
    if (!(self = [super init]))
        return nil;
    _original = [request copy];
    _current = [request copy];
    _delegate = [delegate retain]; /* held until the load ends, as Apple's */
    _schedules = [NSMutableArray new];
    if (startImmediately) {
        [self scheduleInRunLoop:[NSRunLoop currentRunLoop] forMode:NSDefaultRunLoopMode];
        [self start];
    }
    return self;
}

- (instancetype)initWithRequest:(NSURLRequest *)request delegate:(id)delegate
{
    return [self initWithRequest:request delegate:delegate startImmediately:YES];
}

- (void)dealloc
{
    [_original release];
    [_current release];
    [_delegate release];
    [_task release];
    [_schedules release];
    [_queue release];
    [_held release];
    [_waiting release];
    [super dealloc];
}

- (NSURLRequest *)originalRequest { return _original; }
- (NSURLRequest *)currentRequest { return _current; }

/* Where cookie storages and the like do their waiting: Finch's do none, so any run loop that runs will do. */
+ (NSRunLoop *)resourceLoaderRunLoop { return [NSRunLoop mainRunLoop]; }

- (void)scheduleInRunLoop:(NSRunLoop *)aRunLoop forMode:(NSRunLoopMode)mode
{
    if (aRunLoop && mode)
        [_schedules addObject:@[ aRunLoop, mode ]];
}

- (void)unscheduleFromRunLoop:(NSRunLoop *)aRunLoop forMode:(NSRunLoopMode)mode
{
    [_schedules removeObject:@[ aRunLoop, mode ]];
}

- (void)setDelegateQueue:(NSOperationQueue *)queue
{
    [_queue autorelease];
    _queue = [queue retain];
}

/* Runs block where the delegate hears from this connection. */
- (void)_finchDeliverNext
{
    void (^block)(void) = _waiting.firstObject;
    [_queue addOperationWithBlock:^{
        block();
        @synchronized(self) {
            [_waiting removeObjectAtIndex:0];
            if (_waiting.count)
                [self _finchDeliverNext];
        }
    }];
}

- (void)_finchDeliver:(void (^)(void))block
{
    if (_queue) {
        /* (one at a time and in order, though the queue may run many at once) */
        @synchronized(self) {
            if (!_waiting)
                _waiting = [NSMutableArray new];
            [_waiting addObject:[[block copy] autorelease]];
            if (_waiting.count == 1)
                [self _finchDeliverNext];
        }
        return;
    }
    NSArray *where = _schedules.count ? _schedules : @[ @[ [NSRunLoop mainRunLoop], NSDefaultRunLoopMode ] ];
    NSArray *first = where.firstObject;
    NSMutableArray *modes = [NSMutableArray array];
    for (NSArray *s in where)
        if (s[0] == first[0])
            [modes addObject:s[1]];
    CFRunLoopRef loop = [(NSRunLoop *)first[0] getCFRunLoop];
    CFRunLoopPerformBlock(loop, (CFArrayRef)modes, block);
    CFRunLoopWakeUp(loop);
}

- (void)start
{
    if (_started)
        return;
    _started = YES;
    [self retain]; /* until the delegate has heard the end */
    id delegate = _delegate;
    if ([delegate respondsToSelector:@selector(connection:willSendRequest:redirectResponse:)]) {
        NSURLRequest *r = [delegate connection:self willSendRequest:_current redirectResponse:nil];
        if (!r) {
            [self release];
            return;
        }
        [_current autorelease];
        _current = [r copy];
    }
    _task = [[[_FinchConnectionLoader shared] taskForConnection:self request:_current] retain];
    [_task resume];
}

/* While callbacks are deferred, what would be said waits, in order. */
- (void)setDefersCallbacks:(BOOL)defers
{
    NSArray *held = nil;
    @synchronized(self) {
        _defers = defers;
        if (!defers) {
            held = [_held autorelease];
            _held = nil;
        }
    }
    for (void (^block)(void) in held)
        [self _finchDeliver:block];
}

- (BOOL)defersCallbacks { return _defers; }

- (void)_finchTell:(void (^)(id delegate))block
{
    void (^say)(void) = [[^{
        id delegate = [[_delegate retain] autorelease];
        if (!_cancelled && delegate)
            block(delegate);
    } copy] autorelease];
    @synchronized(self) {
        if (_defers) {
            if (!_held)
                _held = [NSMutableArray new];
            [_held addObject:say];
            return;
        }
    }
    [self _finchDeliver:say];
}

- (void)_finchRedirect:(NSHTTPURLResponse *)response to:(NSURLRequest *)request completion:(void (^)(NSURLRequest *))completion
{
    id delegate = _delegate;
    if (![delegate respondsToSelector:@selector(connection:willSendRequest:redirectResponse:)]) {
        [_current autorelease];
        _current = [request copy];
        completion(request);
        return;
    }
    [self _finchDeliver:^{
        NSURLRequest *next = _cancelled ? nil : [_delegate connection:self willSendRequest:request redirectResponse:response];
        if (next) {
            [_current autorelease];
            _current = [next copy];
        }
        completion(next);
    }];
}

- (void)_finchChallenge:(NSURLAuthenticationChallenge *)challenge
             completion:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completion
{
    id delegate = _delegate;
    BOOL any = [delegate respondsToSelector:@selector(connection:willSendRequestForAuthenticationChallenge:)];
    BOOL asks = [delegate respondsToSelector:@selector(connection:canAuthenticateAgainstProtectionSpace:)];
    BOOL takes = [delegate respondsToSelector:@selector(connection:didReceiveAuthenticationChallenge:)];
    if (!any && !takes) {
        completion(NSURLSessionAuthChallengePerformDefaultHandling, nil);
        return;
    }
    _FinchChallengeSender *sender = [[_FinchChallengeSender new] autorelease];
    sender->_completion = [completion copy];
    NSURLAuthenticationChallenge *own = [[[NSURLAuthenticationChallenge alloc] initWithAuthenticationChallenge:challenge
                                                                                                        sender:sender] autorelease];
    [self _finchDeliver:^{
        id d = _delegate;
        if (_cancelled || !d) {
            [sender cancelAuthenticationChallenge:own];
        } else if (any) {
            [d connection:self willSendRequestForAuthenticationChallenge:own];
        } else {
            /* (without being asked, a delegate takes passwords only: not the server's trust or client certificates) */
            NSString *method = own.protectionSpace.authenticationMethod;
            BOOL can = asks ? [d connection:self canAuthenticateAgainstProtectionSpace:own.protectionSpace]
                            : ![method isEqualToString:NSURLAuthenticationMethodServerTrust] &&
                                  ![method isEqualToString:NSURLAuthenticationMethodClientCertificate];
            if (can)
                [d connection:self didReceiveAuthenticationChallenge:own];
            else
                [sender performDefaultHandlingForAuthenticationChallenge:own];
        }
    }];
}

- (void)_finchEnd:(NSError *)error
{
    [self _finchTell:^(id d) {
        if (error) {
            if ([d respondsToSelector:@selector(connection:didFailWithError:)])
                [d connection:self didFailWithError:error];
        } else if ([d respondsToSelector:@selector(connectionDidFinishLoading:)]) {
            [d connectionDidFinishLoading:self];
        }
    }];
    void (^last)(void) = [[^{
        [_delegate release];
        _delegate = nil;
        [self release];
    } copy] autorelease];
    @synchronized(self) {
        if (_defers && !_cancelled) {
            [_held addObject:last];
            return;
        }
    }
    [self _finchDeliver:last];
}

/* As WebKit makes one: the properties (its session's name, where it's loading for) change nothing here. */
- (instancetype)_initWithRequest:(NSURLRequest *)request delegate:(id)delegate usesCache:(BOOL)usesCache
                maxContentLength:(long long)maxContentLength startImmediately:(BOOL)startImmediately
            connectionProperties:(NSDictionary *)connectionProperties
{
    if (!usesCache && request.cachePolicy == NSURLRequestUseProtocolCachePolicy) {
        NSMutableURLRequest *r = [[request mutableCopy] autorelease];
        r.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        request = r;
    }
    return [self initWithRequest:request delegate:delegate startImmediately:startImmediately];
}

/* (no times are kept of a load's parts) */
- (NSDictionary *)_timingData { return nil; }

- (void)cancel
{
    _cancelled = YES;
    [_task cancel];
}

+ (NSData *)sendSynchronousRequest:(NSURLRequest *)request returningResponse:(NSURLResponse **)response error:(NSError **)error
{
    __block NSData *result = nil;
    __block NSURLResponse *resp = nil;
    __block NSError *err = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [[NSURLSession sharedSession]
        dataTaskWithRequest:request
          completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
            result = [data retain];
            resp = [r retain];
            err = [e retain];
            dispatch_semaphore_signal(done);
          }];
    [task resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    dispatch_release(done);
    if (response)
        *response = [resp autorelease];
    else
        [resp release];
    if (error)
        *error = [err autorelease];
    else
        [err release];
    return [result autorelease];
}

+ (void)sendAsynchronousRequest:(NSURLRequest *)request queue:(NSOperationQueue *)queue
              completionHandler:(void (^)(NSURLResponse *response, NSData *data, NSError *connectionError))handler
{
    void (^h)(NSURLResponse *, NSData *, NSError *) = [[handler copy] autorelease];
    NSURLSessionDataTask *task = [[NSURLSession sharedSession]
        dataTaskWithRequest:request
          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            [queue ?: [NSOperationQueue mainQueue] addOperationWithBlock:^{ h(response, data, error); }];
          }];
    [task resume];
}

@end

/* MARK: - NSURLDownload */

/*
 * The older download interface, over a download task, telling its delegate on the run
 * loop it was made on, in Apple's order: the start, the request, the response (with a
 * first count of no bytes), the destination asked for and made, the bytes, the end.
 * Without allowOverwrite: an existing file's name gets "-1" and so on before the extension.
 */
@implementation NSURLDownload {
    NSURLRequest *_request;
    id _delegate;
    NSURLSessionDownloadTask *_task;
    NSRunLoop *_runLoop;
    NSString *_destination;
    BOOL _overwrite, _deletes, _cancelled;
}

+ (BOOL)canResumeDownloadDecodedWithEncodingMIMEType:(NSString *)MIMEType { return NO; }

- (instancetype)initWithRequest:(NSURLRequest *)request delegate:(id<NSURLDownloadDelegate>)delegate
{
    if ((self = [super init])) {
        _request = [request copy];
        _delegate = [(id)delegate retain]; /* until the download ends */
        _runLoop = [[NSRunLoop currentRunLoop] retain];
        _deletes = YES;
        [self retain];
        [self _finchDeliver:^{ [self _finchStart]; }];
    }
    return self;
}

/* As WebKit makes them. (A folder isn't used: the delegate says where to.) */
- (id)_initWithRequest:(NSURLRequest *)request delegate:(id)delegate directory:(NSString *)directory
{
    return [self initWithRequest:request delegate:delegate];
}

/* From a connection that turned out to be a download. (Its request is made again.) */
- (id)_initWithLoadingConnection:(NSURLConnection *)connection request:(NSURLRequest *)request response:(NSURLResponse *)response
                        delegate:(id)delegate proxy:(id)proxy
{
    [connection cancel];
    return [self initWithRequest:request delegate:delegate];
}

+ (id)_downloadWithRequest:(NSURLRequest *)request delegate:(id)delegate directory:(NSString *)directory
{
    return [[[self alloc] _initWithRequest:request delegate:delegate directory:directory] autorelease];
}

+ (id)_downloadWithLoadingConnection:(NSURLConnection *)connection request:(NSURLRequest *)request response:(NSURLResponse *)response
                            delegate:(id)delegate proxy:(id)proxy
{
    return [[[self alloc] _initWithLoadingConnection:connection request:request response:response delegate:delegate proxy:proxy] autorelease];
}

/* (Finch's downloads keep no resume data of NSURLDownload's kind: this starts again) */
- (instancetype)initWithResumeData:(NSData *)resumeData delegate:(id<NSURLDownloadDelegate>)delegate path:(NSString *)path
{
    id info = resumeData ? [NSPropertyListSerialization propertyListWithData:resumeData options:0 format:NULL error:NULL] : nil;
    NSString *url = [info isKindOfClass:[NSDictionary class]] ? info[@"NSURLSessionDownloadURL"] : nil;
    NSURLRequest *r = [NSURLRequest requestWithURL:[NSURL URLWithString:[url isKindOfClass:[NSString class]] ? url : @"finch-invalid-resume-data:"]];
    if ((self = [self initWithRequest:r delegate:delegate]) && path)
        [self setDestination:path allowOverwrite:YES];
    return self;
}

- (void)dealloc
{
    [_request release];
    [_delegate release];
    [_task release];
    [_runLoop release];
    [_destination release];
    [super dealloc];
}

- (NSURLRequest *)request { return _request; }
- (NSData *)resumeData { return nil; }
- (BOOL)deletesFileUponFailure { return _deletes; }
- (void)setDeletesFileUponFailure:(BOOL)deletes { _deletes = deletes; }

- (void)setDestination:(NSString *)path allowOverwrite:(BOOL)allowOverwrite
{
    [_destination autorelease];
    _destination = [path copy];
    _overwrite = allowOverwrite;
}

- (void)_finchDeliver:(void (^)(void))block
{
    CFRunLoopRef loop = [_runLoop getCFRunLoop];
    CFRunLoopPerformBlock(loop, kCFRunLoopDefaultMode, block);
    CFRunLoopWakeUp(loop);
}

- (void)_finchEnd
{
    [_delegate release];
    _delegate = nil;
    [self release];
}

- (void)_finchStart
{
    id d = _delegate;
    if (_cancelled) return [self _finchEnd];
    if ([d respondsToSelector:@selector(downloadDidBegin:)]) [d downloadDidBegin:self];
    if ([d respondsToSelector:@selector(download:willSendRequest:redirectResponse:)]) {
        NSURLRequest *r = [d download:self willSendRequest:_request redirectResponse:nil];
        if (!r) return [self _finchEnd];
        [_request autorelease];
        _request = [r copy];
    }
    _task = [[[NSURLSession sharedSession] downloadTaskWithRequest:_request
                                                 completionHandler:^(NSURL *location, NSURLResponse *response, NSError *error) {
        /* (the file is the session's until this returns: move it aside first) */
        NSString *kept = nil;
        if (location) {
            kept = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
            if (![[NSFileManager defaultManager] moveItemAtPath:[location path] toPath:kept error:NULL]) kept = nil;
        }
        [kept retain];
        [response retain];
        [error retain];
        [self _finchDeliver:^{
            [self _finchFinish:kept response:response error:error];
            [kept release];
            [response release];
            [error release];
        }];
    }] retain];
    [_task resume];
}

/* A name not taken in its folder: "name-1.ext", "name-2.ext", ... */
static NSString *
unique_path(NSString *path)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:path]) return path;
    NSString *ext = [path pathExtension], *base = [path stringByDeletingPathExtension];
    for (NSUInteger i = 1;; i++) {
        NSString *p = [NSString stringWithFormat:@"%@-%lu", base, (unsigned long)i];
        if ([ext length]) p = [p stringByAppendingPathExtension:ext];
        if (![fm fileExistsAtPath:p]) return p;
    }
}

- (void)_finchFinish:(NSString *)file response:(NSURLResponse *)response error:(NSError *)error
{
    id d = _delegate;
    NSFileManager *fm = [NSFileManager defaultManager];
    if (_cancelled) {
        if (file) [fm removeItemAtPath:file error:NULL];
        return [self _finchEnd];
    }
    if (error || !file) {
        if ([d respondsToSelector:@selector(download:didFailWithError:)])
            [d download:self didFailWithError:error ?: [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorUnknown userInfo:nil]];
        return [self _finchEnd];
    }
    if ([d respondsToSelector:@selector(download:didReceiveResponse:)]) [d download:self didReceiveResponse:response];
    if ([d respondsToSelector:@selector(download:didReceiveDataOfLength:)]) [d download:self didReceiveDataOfLength:0];
    if (!_destination && [d respondsToSelector:@selector(download:decideDestinationWithSuggestedFilename:)])
        [d download:self decideDestinationWithSuggestedFilename:[response suggestedFilename] ?: @"Unknown"];
    unsigned long long size = [[fm attributesOfItemAtPath:file error:NULL] fileSize];
    if (_destination) {
        NSString *path = _overwrite ? _destination : unique_path(_destination);
        if (_overwrite) [fm removeItemAtPath:path error:NULL];
        NSError *moveError = nil;
        if (![fm moveItemAtPath:file toPath:path error:&moveError]) {
            [fm removeItemAtPath:file error:NULL];
            if ([d respondsToSelector:@selector(download:didFailWithError:)])
                [d download:self didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCannotCreateFile userInfo:nil]];
            return [self _finchEnd];
        }
        if ([d respondsToSelector:@selector(download:didCreateDestination:)]) [d download:self didCreateDestination:path];
    } else {
        [fm removeItemAtPath:file error:NULL];
    }
    if ([d respondsToSelector:@selector(download:didReceiveDataOfLength:)]) [d download:self didReceiveDataOfLength:(NSUInteger)size];
    if ([d respondsToSelector:@selector(downloadDidFinish:)]) [d downloadDidFinish:self];
    [self _finchEnd];
}

- (void)cancel
{
    _cancelled = YES;
    [_task cancel];
}

@end
