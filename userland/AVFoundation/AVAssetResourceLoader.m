/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * AVAssetResourceLoader, its loading requests, and the loading of assets over the network.
 * As Apple's (macOS 26.4, avresource-test.m) an asset asks for two bytes first, to learn how
 * long the media is and of what type, and then for all of it. Who is asked:
 *   - the session a client gave (-setURLSession:, as WebKit does), for every URL: it is
 *     to send what comes to the loader's URLSessionDataDelegate;
 *   - for http and https, else, a session of the loader's own;
 *   - for other schemes the loader's delegate, with an AVAssetResourceLoadingRequest; without
 *     one, or when it says no, the URL is unsupported.
 * A server must answer with the range that was asked for (AVErrorServerIncorrectlyConfigured
 * otherwise). Unlike Apple's, which plays while it loads, all of the media is loaded, into
 * memory, before the asset has anything to say; there are no playlists (HLS).
 */
#import "AVFInternal.h"
#import "AVFResourceLoading.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString *const media_domain = @"CoreMediaErrorDomain";

@implementation AVFLoaded
@end

@interface AVAssetResourceLoader ()
- (void)_finchRequestEnded:(AVAssetResourceLoadingRequest *)request;
@end

static NSError *
url_error(NSInteger code, NSURL *url, NSString *underlying, NSInteger under)
{
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    info[NSURLErrorFailingURLErrorKey] = url;
    info[NSURLErrorFailingURLStringErrorKey] = url.absoluteString;
    info[NSURLErrorKey] = url;
    if (underlying)
        info[NSUnderlyingErrorKey] = [NSError errorWithDomain:underlying code:under userInfo:nil];
    if (code == NSURLErrorUnsupportedURL)
        info[NSLocalizedDescriptionKey] = @"unsupported URL";
    return [NSError errorWithDomain:NSURLErrorDomain code:code userInfo:info];
}

#pragma mark - Requests to a delegate

@interface AVAssetResourceLoadingRequestor ()
- (instancetype)initForFinch;
@end

@implementation AVAssetResourceLoadingRequestor
- (instancetype)initForFinch { return [super init]; }
- (BOOL)providesExpiredSessionReports { return NO; }
@end

@interface AVAssetResourceLoadingContentInformationRequest ()
- (instancetype)initWithFinchTypes:(NSArray *)types;
@end

@implementation AVAssetResourceLoadingContentInformationRequest {
    NSArray *_types;
    NSString *_type;
    long long _length;
    BOOL _ranges, _entire;
    NSDate *_renewal;
}
- (instancetype)initWithFinchTypes:(NSArray *)types
{
    if ((self = [super init]))
        _types = [types copy];
    return self;
}
- (NSArray<NSString *> *)allowedContentTypes { return _types; }
- (NSString *)contentType { return _type; }
- (void)setContentType:(NSString *)type { _type = [type copy]; }
- (long long)contentLength { return _length; }
- (void)setContentLength:(long long)length { _length = length; }
- (BOOL)isByteRangeAccessSupported { return _ranges; }
- (void)setByteRangeAccessSupported:(BOOL)ranges { _ranges = ranges; }
- (BOOL)isEntireLengthAvailableOnDemand { return _entire; }
- (void)setEntireLengthAvailableOnDemand:(BOOL)entire { _entire = entire; }
- (NSDate *)renewalDate { return _renewal; }
- (void)setRenewalDate:(NSDate *)date { _renewal = [date copy]; }
@end

@interface AVAssetResourceLoadingDataRequest ()
- (instancetype)initWithFinchOffset:(long long)offset length:(NSInteger)length toEnd:(BOOL)toEnd;
- (NSData *)_finchData;
@end

@implementation AVAssetResourceLoadingDataRequest {
    long long _offset;
    NSInteger _length;
    BOOL _toEnd;
    NSMutableData *_data;
}
- (instancetype)initWithFinchOffset:(long long)offset length:(NSInteger)length toEnd:(BOOL)toEnd
{
    if ((self = [super init])) {
        _offset = offset;
        _length = length;
        _toEnd = toEnd;
        _data = [NSMutableData data];
    }
    return self;
}
- (long long)requestedOffset { return _offset; }
- (NSInteger)requestedLength { return _length; }
- (BOOL)requestsAllDataToEndOfResource { return _toEnd; }
- (long long)currentOffset
{
    @synchronized(self) {
        return _offset + (long long)_data.length;
    }
}
- (void)respondWithData:(NSData *)data
{
    if (!data)
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVAssetResourceLoadingDataRequest respondWithData:] invalid parameter not satisfying: data != nil"];
    @synchronized(self) {
        [_data appendData:data];
    }
}
- (NSData *)_finchData
{
    @synchronized(self) {
        return [_data copy];
    }
}
@end

@interface AVAssetResourceLoadingRequest ()
- (instancetype)initWithFinchLoader:(AVAssetResourceLoader *)loader request:(NSURLRequest *)request
                        information:(AVAssetResourceLoadingContentInformationRequest *)information data:(AVAssetResourceLoadingDataRequest *)data;
- (NSError *)_finchError;
- (BOOL)_finchFailed;
- (void)_finchCancel;
@end

@implementation AVAssetResourceLoadingRequest {
    AVAssetResourceLoader *_loader; /* until it has ended */
    NSURLRequest *_request, *_redirect;
    NSURLResponse *_response;
    AVAssetResourceLoadingContentInformationRequest *_information;
    AVAssetResourceLoadingDataRequest *_data;
    NSError *_error;
    BOOL _finished, _failed, _cancelled;
}
- (instancetype)initWithFinchLoader:(AVAssetResourceLoader *)loader request:(NSURLRequest *)request
                        information:(AVAssetResourceLoadingContentInformationRequest *)information data:(AVAssetResourceLoadingDataRequest *)data
{
    if ((self = [super init])) {
        _loader = loader;
        _request = [request copy];
        _information = information;
        _data = data;
    }
    return self;
}
- (NSURLRequest *)request { return _request; }
- (AVAssetResourceLoadingContentInformationRequest *)contentInformationRequest { return _information; }
- (AVAssetResourceLoadingDataRequest *)dataRequest { return _data; }
- (AVAssetResourceLoadingRequestor *)requestor { return [[AVAssetResourceLoadingRequestor alloc] initForFinch]; }
- (NSURLResponse *)response { return _response; }
- (void)setResponse:(NSURLResponse *)response { _response = [response copy]; }
- (NSURLRequest *)redirect { return _redirect; }
- (void)setRedirect:(NSURLRequest *)redirect { _redirect = [redirect copy]; }
- (BOOL)isFinished
{
    @synchronized(self) {
        return _finished;
    }
}
- (BOOL)isCancelled
{
    @synchronized(self) {
        return _cancelled;
    }
}
- (NSError *)_finchError { return _error; }
- (BOOL)_finchFailed { return _failed; }

- (void)_finchEnd:(BOOL)failed error:(NSError *)error
{
    AVAssetResourceLoader *loader;
    @synchronized(self) {
        if (_finished || _cancelled)
            return;
        _finished = YES;
        _failed = failed;
        _error = error;
        loader = _loader;
        _loader = nil;
    }
    [loader _finchRequestEnded:self];
}
- (void)_finchCancel
{
    @synchronized(self) {
        _cancelled = YES;
        _loader = nil;
    }
}
- (void)finishLoading { [self _finchEnd:NO error:nil]; }
- (void)finishLoadingWithError:(NSError *)error { [self _finchEnd:YES error:error]; }
- (void)finishLoadingWithResponse:(NSURLResponse *)response data:(NSData *)data redirect:(NSURLRequest *)redirect
{
    if (response)
        self.response = response;
    if (redirect)
        self.redirect = redirect;
    if (data)
        [_data respondWithData:data];
    [self finishLoading];
}
@end

#pragma mark - What a session's tasks bring

/* One request's answer. */
@interface AVFAnswer : NSObject {
@public
    NSURLResponse *response;
    NSMutableData *data;
    void (^done)(AVFAnswer *, NSError *);
    CFAbsoluteTime asked;
    NSString *address; /* the server's */
}
@end
@implementation AVFAnswer
@end

/* The delegate a client's session is to have, and the loader's own session has. */
@interface AVFSessionBridge : NSObject <NSURLSessionDataDelegate>
@end
@implementation AVFSessionBridge {
    NSMapTable<NSURLSessionTask *, AVFAnswer *> *_answers;
}
- (instancetype)init
{
    if ((self = [super init]))
        _answers = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality
                                         valueOptions:NSPointerFunctionsStrongMemory];
    return self;
}
- (void)expect:(NSURLSessionTask *)task done:(void (^)(AVFAnswer *, NSError *))done
{
    AVFAnswer *a = [AVFAnswer new];
    a->data = [NSMutableData data];
    a->asked = CFAbsoluteTimeGetCurrent();
    a->done = [done copy];
    @synchronized(self) {
        [_answers setObject:a forKey:task];
    }
}
- (AVFAnswer *)answerFor:(NSURLSessionTask *)task ended:(BOOL)ended
{
    @synchronized(self) {
        AVFAnswer *a = [_answers objectForKey:task];
        if (ended)
            [_answers removeObjectForKey:task];
        return a;
    }
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)response
    completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler
{
    AVFAnswer *a = [self answerFor:task ended:NO];
    if (a)
        a->response = response;
    /* (an answer to another question, which may be long, isn't waited for) */
    NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 206;
    if (a && status != 206) {
        [self answerFor:task ended:YES];
        completionHandler(NSURLSessionResponseCancel);
        a->done(a, nil);
        return;
    }
    completionHandler(a ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data
{
    AVFAnswer *a = [self answerFor:task ended:NO];
    if (a)
        [a->data appendData:data];
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didFinishCollectingMetrics:(NSURLSessionTaskMetrics *)metrics
{
    AVFAnswer *a = [self answerFor:task ended:NO];
    /* (a client's session can have metrics of its own, as WebKit's does, that don't know the address) */
    NSURLSessionTaskTransactionMetrics *last = metrics.transactionMetrics.lastObject;
    if (a && [last respondsToSelector:@selector(remoteAddress)])
        a->address = last.remoteAddress;
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error
{
    AVFAnswer *a = [self answerFor:task ended:YES];
    if (a)
        a->done(a, error);
}
@end

#pragma mark - The loader

@implementation AVAssetResourceLoader {
    __weak AVURLAsset *_asset;
    NSURL *_url;
    NSDictionary *_options;
    __weak id<AVAssetResourceLoaderDelegate> _delegate;
    dispatch_queue_t _delegateQueue, _queue;
    BOOL _preloadsKeys;
    NSURLSession *_session, *_own;
    AVFSessionBridge *_bridge;
    NSOperationQueue *_bridgeQueue;
    AVFTransfer *_transfer;
    NSString *_playback;            /* the X-Playback-Session-Id */

    /* (all of these on _queue) */
    NSMutableArray<void (^)(AVFLoaded *)> *_waiting;
    AVFLoaded *_loaded;
    BOOL _started;
    NSUInteger _attempt;            /* what comes from an earlier one is let go */
    NSURLSessionTask *_task;
    AVAssetResourceLoadingRequest *_asked;
    NSString *_type;
    NSURL *_resolved;
}

- (instancetype)initWithFinchAsset:(AVURLAsset *)asset options:(NSDictionary *)options
{
    if ((self = [super init])) {
        _asset = asset;
        _url = asset.URL;
        _options = [options copy];
        _queue = dispatch_queue_create("com.apple.avfoundation.assetresourceloader", DISPATCH_QUEUE_SERIAL);
        _bridge = [AVFSessionBridge new];
        _bridgeQueue = [NSOperationQueue new];
        _bridgeQueue.maxConcurrentOperationCount = 1;
        _playback = NSUUID.UUID.UUIDString;
        _waiting = [NSMutableArray array];
    }
    return self;
}

- (AVURLAsset *)asset { return _asset; }
- (id<AVAssetResourceLoaderDelegate>)delegate { return _delegate; }
- (dispatch_queue_t)delegateQueue { return _delegateQueue; }
- (void)setDelegate:(id<AVAssetResourceLoaderDelegate>)delegate queue:(dispatch_queue_t)queue
{
    if (delegate && !queue)
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVAssetResourceLoader setDelegate:queue:] invalid parameter not satisfying: delegateQueue != NULL"];
    @synchronized(self) {
        _delegate = delegate;
        _delegateQueue = queue;
    }
}
- (BOOL)preloadsEligibleContentKeys { return _preloadsKeys; }
- (void)setPreloadsEligibleContentKeys:(BOOL)preloads { _preloadsKeys = preloads; }

/* (for WebKit, whose session fetches the media for a page) */
- (NSURLSession *)URLSession
{
    @synchronized(self) {
        return _session;
    }
}
- (void)setURLSession:(NSURLSession *)session
{
    @synchronized(self) {
        _session = session;
    }
}
- (id<NSURLSessionDataDelegate>)URLSessionDataDelegate { return _bridge; }
- (NSOperationQueue *)URLSessionDataDelegateQueue { return _bridgeQueue; }

- (void)_finchLoad:(void (^)(AVFLoaded *))handler
{
    void (^wanted)(AVFLoaded *) = [handler copy];
    dispatch_async(_queue, ^{
        if (self->_loaded) {
            wanted(self->_loaded);
            return;
        }
        [self->_waiting addObject:wanted];
        if (!self->_started) {
            self->_started = YES;
            [self ask:NSMakeRange(0, 2) of:self->_url toEnd:NO];
        }
    });
}

- (BOOL)_finchCancel
{
    __block BOOL was = NO;
    dispatch_sync(_queue, ^{
        was = self->_started && !self->_loaded;
        if (was)
            [self tell:nil];
    });
    return was;
}

- (void)_finchRequestEnded:(AVAssetResourceLoadingRequest *)request
{
    dispatch_async(_queue, ^{
        if (request == self->_asked)
            [self delegateAnswered:request];
    });
}

#pragma mark On the queue

- (void)tell:(AVFLoaded *)loaded
{
    _loaded = loaded;
    _started = loaded != nil; /* (a load that was cancelled may be asked for again) */
    _attempt++;
    NSURLSessionTask *task = _task;
    AVAssetResourceLoadingRequest *asked = _asked;
    _task = nil;
    _asked = nil;
    if (!loaded) {
        [task cancel];
        if (asked && !asked.finished)
            [asked _finchCancel]; /* (the delegate isn't told, as on macOS) */
    }
    [_own finishTasksAndInvalidate];
    _own = nil;
    NSArray *waiting = [_waiting copy];
    [_waiting removeAllObjects];
    for (void (^handler)(AVFLoaded *) in waiting)
        handler(loaded);
}

- (void)fail:(NSError *)error
{
    AVFLoaded *loaded = [AVFLoaded new];
    loaded->error = error;
    [self tell:loaded];
}

- (void)have:(NSData *)data
{
    AVFLoaded *loaded = [AVFLoaded new];
    loaded->data = data;
    loaded->transfer = _transfer;
    loaded->type = _options[AVURLAssetOverrideMIMETypeKey] ?: _type;
    loaded->resolved = _resolved ?: _url;
    [self tell:loaded];
}

- (NSURLRequest *)requestFor:(NSURL *)url range:(NSRange)range
{
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:url];
    NSDictionary *headers = _options[@"AVURLAssetHTTPHeaderFieldsKey"];
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    NSString *agent = _options[AVURLAssetHTTPUserAgentKey];
    if (!agent) {
        NSString *build = [NSDictionary dictionaryWithContentsOfFile:@"/System/Library/CoreServices/SystemVersion.plist"][@"ProductBuildVersion"];
        agent = [NSString stringWithFormat:@"AppleCoreMedia/1.0.0.%@ (Macintosh; U; Intel Mac OS X %ld_%ld%@; %@)", build ?: @"0", (long)v.majorVersion, (long)v.minorVersion,
                          v.patchVersion ? [NSString stringWithFormat:@"_%ld", (long)v.patchVersion] : @"", NSLocale.currentLocale.localeIdentifier.lowercaseString];
    }
    [r setValue:agent forHTTPHeaderField:@"User-Agent"];
    [r setValue:_playback forHTTPHeaderField:@"X-Playback-Session-Id"];
    if ([headers isKindOfClass:[NSDictionary class]])
        for (NSString *name in headers)
            [r setValue:headers[name] forHTTPHeaderField:name];
    [r setValue:range.length == NSIntegerMax ? [NSString stringWithFormat:@"bytes=%lu-", (unsigned long)range.location]
                                             : [NSString stringWithFormat:@"bytes=%lu-%lu", (unsigned long)range.location, (unsigned long)NSMaxRange(range) - 1]
        forHTTPHeaderField:@"Range"];
    return r;
}

- (void)ask:(NSRange)range of:(NSURL *)url toEnd:(BOOL)toEnd
{
    NSURLSession *session;
    id<AVAssetResourceLoaderDelegate> delegate;
    dispatch_queue_t queue;
    @synchronized(self) {
        session = _session;
        delegate = _delegate;
        queue = _delegateQueue;
    }
    NSURLRequest *request = [self requestFor:url range:range];
    NSUInteger attempt = ++_attempt;
    NSString *scheme = url.scheme.lowercaseString;
    if (session || [@[ @"http", @"https" ] containsObject:scheme ?: @""]) {
        if (!session)
            session = _own ?: (_own = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.defaultSessionConfiguration
                                                                    delegate:_bridge delegateQueue:_bridgeQueue]);
        NSMutableURLRequest *r = [request mutableCopy];
        [r setValue:@"*/*" forHTTPHeaderField:@"Accept"];
        [r setValue:@"identity" forHTTPHeaderField:@"Accept-Encoding"]; /* (its bytes are to be the file's) */
        NSURLSessionDataTask *task = [session dataTaskWithRequest:r];
        _task = task;
        [_bridge expect:task done:^(AVFAnswer *a, NSError *error) {
            dispatch_async(self->_queue, ^{
                if (attempt == self->_attempt)
                    [self answered:a error:error range:range of:url toEnd:toEnd];
            });
        }];
        [task resume];
        return;
    }
    if (!queue || ![delegate respondsToSelector:@selector(resourceLoader:shouldWaitForLoadingOfRequestedResource:)]) {
        [self fail:url_error(NSURLErrorUnsupportedURL, url, NSOSStatusErrorDomain, NSURLErrorUnsupportedURL)];
        return;
    }
    AVAssetResourceLoadingRequest *asked = [[AVAssetResourceLoadingRequest alloc]
        initWithFinchLoader:self request:request
                information:toEnd ? nil : [[AVAssetResourceLoadingContentInformationRequest alloc] initWithFinchTypes:nil]
                       data:[[AVAssetResourceLoadingDataRequest alloc] initWithFinchOffset:(long long)range.location length:(NSInteger)range.length toEnd:toEnd]];
    _asked = asked;
    dispatch_async(queue, ^{
        if (asked.cancelled || [delegate resourceLoader:self shouldWaitForLoadingOfRequestedResource:asked])
            return;
        dispatch_async(self->_queue, ^{
            if (attempt == self->_attempt && !asked.finished)
                [self fail:url_error(NSURLErrorUnsupportedURL, url, NSOSStatusErrorDomain, NSURLErrorUnsupportedURL)];
        });
    });
}

/* What a delegate made of a request. */
- (void)delegateAnswered:(AVAssetResourceLoadingRequest *)asked
{
    _asked = nil;
    if ([asked _finchFailed]) {
        NSError *e = [asked _finchError];
        if ([e.domain isEqualToString:NSURLErrorDomain])
            [self fail:e];
        else /* (its number is kept, but not whose it was) */
            [self fail:AVFError(AVErrorUnknown, e ? [NSError errorWithDomain:e.code > 0 && e.code <= ELAST ? NSPOSIXErrorDomain : NSOSStatusErrorDomain
                                                                       code:e.code userInfo:nil] : nil)];
        return;
    }
    NSURL *elsewhere = asked.redirect.URL;
    if (elsewhere) {
        _resolved = elsewhere;
        [self ask:NSMakeRange(0, 2) of:elsewhere toEnd:NO];
        return;
    }
    NSData *data = [asked.dataRequest _finchData];
    AVAssetResourceLoadingContentInformationRequest *information = asked.contentInformationRequest;
    if (!information) {
        [self have:data];
        return;
    }
    _type = information.contentType;
    if (information.contentLength > 0 && (unsigned long long)information.contentLength > data.length)
        [self ask:NSMakeRange(0, (NSUInteger)information.contentLength) of:asked.request.URL toEnd:YES];
    else
        [self have:data];
}

/* What a server answered. */
- (void)answered:(AVFAnswer *)a error:(NSError *)error range:(NSRange)range of:(NSURL *)url toEnd:(BOOL)toEnd
{
    _task = nil;
    if (error) {
        [self fail:error];
        return;
    }
    NSHTTPURLResponse *http = [a->response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)a->response : nil;
    _type = a->response.MIMEType ?: _type;
    _resolved = a->response.URL ?: url;
    if (!http) { /* (a URL that holds its data has no ranges) */
        [self have:a->data];
        return;
    }
    NSInteger status = http.statusCode;
    if (status >= 400) {
        [self fail:status == 404 ? url_error(NSURLErrorFileDoesNotExist, _resolved, media_domain, -12938)
                 : status == 403 ? url_error(NSURLErrorNoPermissionsToReadFile, _resolved, media_domain, -12660)
                                 : url_error(NSURLErrorBadServerResponse, _resolved, nil, 0)];
        return;
    }
    unsigned long long from = 0, to = 0, total = 0;
    int fields = sscanf([http valueForHTTPHeaderField:@"Content-Range"].UTF8String ?: "", "bytes %llu-%llu/%llu", &from, &to, &total);
    if (status != 206 || fields < 2 || from != range.location) {
        [self fail:AVFError(AVErrorServerIncorrectlyConfigured, [NSError errorWithDomain:media_domain code:-12939 userInfo:nil])];
        return;
    }
    if (toEnd || (fields == 3 && a->data.length >= total)) {
        if (range.length != NSIntegerMax && a->data.length < range.length && !(fields == 3 && a->data.length >= total)) {
            [self fail:url_error(NSURLErrorNetworkConnectionLost, _resolved, nil, 0)];
            return;
        }
        AVFTransfer *t = _transfer = [AVFTransfer new];
        t->url = _url;
        t->address = a->address;
        t->session = _playback;
        t->bytes = (int64_t)a->data.length;
        t->seconds = CFAbsoluteTimeGetCurrent() - a->asked;
        [self have:a->data];
        return;
    }
    [self ask:NSMakeRange(0, fields == 3 && total <= NSIntegerMax ? (NSUInteger)total : NSIntegerMax) of:url toEnd:YES];
}

@end

NSString *
AVFExtensionForMediaType(NSString *type)
{
    type = [[type componentsSeparatedByString:@";"].firstObject stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].lowercaseString;
    if (!type.length)
        return nil;
    if (![type containsString:@"/"]) {
        UTType *t = [UTType typeWithIdentifier:type];
        if ([t conformsToType:UTTypeMPEG4Movie] || [t conformsToType:UTTypeQuickTimeMovie] || [t conformsToType:UTTypeMPEG4Audio] || [t conformsToType:UTTypeMovie])
            return @"";
        return AVFIsSoundFileExtension(t.preferredFilenameExtension) ? t.preferredFilenameExtension : nil;
    }
    static NSDictionary *kinds;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        NSDictionary *names = @{
            @"wav" : @"audio/wav audio/x-wav audio/wave audio/vnd.wave", @"mp3" : @"audio/mpeg audio/mp3 audio/x-mp3 audio/x-mpeg audio/mpeg3 audio/x-mpeg3 audio/mpg audio/x-mpg audio/mpa",
            @"aac" : @"audio/aac audio/x-aac audio/aacp", @"aiff" : @"audio/aiff audio/x-aiff", @"caf" : @"audio/x-caf", @"flac" : @"audio/flac audio/x-flac",
            @"au" : @"audio/basic", @"ogg" : @"audio/ogg application/ogg", @"amr" : @"audio/amr audio/amr-wb",
            @"" : @"video/mp4 audio/mp4 application/mp4 video/quicktime video/x-m4v video/m4v audio/x-m4a audio/m4a audio/x-m4b audio/x-m4r audio/x-m4p video/3gpp video/3gpp2 audio/3gpp audio/3gpp2",
        };
        for (NSString *extension in names)
            for (NSString *name in [names[extension] componentsSeparatedByString:@" "])
                d[name] = extension;
        kinds = d;
    });
    return kinds[type];
}
