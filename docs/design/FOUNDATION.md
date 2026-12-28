# Foundation, and CoreFoundation's Objective-C half

Unmodified Mac apps link Foundation (15,510 exports, 397 classes on macOS
26.4). Apple's is closed, so Finch writes its own. It's the first piece of
Phase 2 (`docs/ROADMAP.md`), and the last closed library Finch's binaries
link (`tools/check-closed.py`: gcore's GCoreFramework).

## How Apple's is split

Measured on the host (ObjC runtime: `class_getImageName`, superclasses;
`dyld_info -exports`, `-linked_dylibs`):

- **CoreFoundation hosts 41 exported classes** and 414 `NS*` symbols. These
  include the collections (`NSArray`, `NSDictionary`, `NSSet`, `NSOrderedSet`
  and their mutable forms), `NSData`, `NSDate`, `NSURL`, `NSLocale`, `NSTimeZone`,
  `NSCalendar`, `NSRunLoop`, `NSTimer`, `NSException`, `NSNull`,
  `NSEnumerator`, `NSStream`, the clang literal classes (`NSConstantArray`,
  `NSConstantDictionary`, …), and the exception names (`NSRangeException`,
  …). The private `__NSCF*` classes give CF objects their ObjC identity:
  `__NSCFArray`, `__NSCFDictionary`, `__NSCFString`, `__NSCFNumber`, and so on.
- **Foundation hosts the rest:** `NSString`/`NSMutableString`, `NSNumber`/`NSValue`,
  `NSError`, `NSAutoreleasePool`, `NSThread`, `NSBundle`, `NSProcessInfo`,
  `NSFileManager`, `NSNotificationCenter`, `NSCharacterSet`,
  `NSAttributedString`, archiving, formatters, and more.
- **CoreFoundation links Foundation upward.** CF's `__NSCFString` subclasses
  Foundation's `NSMutableString`, and `__NSCFNumber` subclasses `NSNumber`.
  CF imports those class symbols (plus `NSError`, `NSValue`, `NSThread`, …)
  from Foundation, which in turn links CF normally.
- clang's literals use `NSConstantIntegerNumber` and friends (Foundation)
  and `NSConstantArray`/`NSConstantDictionary` (CF).

Finch keeps the same split, class for class, so that a class symbol is
exported from the image an app's binary expects it in.

## Toll-free bridging, both ways

**CF to ObjC** (done, `userland/CoreFoundation/CFObjC.m`): every CF object's
isa is the class CF's class table holds for its type.

**ObjC to CF**: a CF function given an ObjC object (an `NSArray` subclass passed
to `CFArrayGetCount`) sends it a message instead. Apple's CF does this at
about 200 `CF_OBJC_FUNCDISPATCHV` sites, which swift-corelibs compiles to
nothing. Finch compiles CF as Objective-C (MRC) and gives the macros real
definitions (`CFObjCDispatch_Finch.h`, patch 0003). The messages CF sends are
declared with Foundation's signatures in `CFObjCMessages_Finch.h`, so
arguments and results (`NSRange`, `double`, `va_list`) travel correctly. The
generic calls (`CFRetain`, `CFRelease`, `CFGetTypeID`, `CFEqual`, `CFHash`,
`CFCopyDescription`, `CFGetAllocator`) dispatch too.

An object is CF's when its class is the one the table holds for the type ID
its `CFRuntimeBase` records (or, for strings, CFSTR's constant-string class).
Anything else, tagged pointers included, is Objective-C.

## Class clusters

As in Apple's: `[NSArray alloc]` returns a placeholder whose `-init…` methods
return a concrete object. In Finch that's a CF object (`__NSCFArray`), so
everything Foundation makes is also a valid CF object, and the reverse
holds. Subclasses that apps write get ordinary allocation and implement the
primitive methods (`-count`, `-objectAtIndex:`); everything else in the
abstract class is written in terms of the primitives.

The core of each CF-hosted class lives in CF. Foundation adds its categories
on top (KVC, property-list I/O, sorting with descriptors, and so on), as
Apple's does. Where a method is implemented is invisible to apps. Only
which image exports each class is part of the ABI.

## References and licensing

Behaviour is checked against Apple's Foundation on the host: test programs
built against the SDK run on both systems, and the output has to match (the
`finch-cf-test` method). swift-corelibs-foundation (Apache 2.0) is the
reference implementation for semantics and is ported where it helps.
GNUstep is LGPL and isn't copied (`docs/LICENSING.md`).

## Order

1. CF: ObjC-to-CF dispatch; `NSException` and the exception names; the
   collection classes and `__NSCFArray`, `__NSCFDictionary`, `__NSCFSet`,
   `__NSCFData`, `__NSDate`; fast enumeration; literals.
2. Foundation core: `NSString` (with `__NSCFString` re-parented),
   `NSNumber`/`NSValue`, `NSAutoreleasePool`, `NSError`, `NSObject`'s Foundation
   categories. CF links it upward. GCoreFramework then runs on Finch alone.
3. Outward, by test programs and by what apps import: `NSThread`,
   `NSRunLoop`, `NSFileManager`, `NSBundle`, `NSProcessInfo`, notifications,
   archiving, formatters, KVC/KVO.

## Status

- 2026-10-09: the URL loading system. Apple's lives in CFNetwork, which is closed, and
  Foundation re-exports it; Finch's is in Foundation itself (`NSURLSession.m`), and the
  build fails if Foundation ever links CFNetwork. `NSURLRequest`, `NSMutableURLRequest`,
  `NSURLResponse`, `NSHTTPURLResponse`, and `NSURLSession` with its configuration and its
  data, upload and download tasks, which report through completion handlers or delegates.
  Sessions load `file:` and `data:` URLs and HTTP/1.1, following redirects and decoding
  chunked bodies. HTTPS runs over OpenSSL, linked in with its symbols hidden. Finch Security
  builds an SSL `SecTrust` from the peer chain and checks it against the pinned CA bundle,
  allowing a session or task delegate to answer a server-trust challenge.
  Swift gets `URLRequest`, from the historical overlay, and Finch's async methods
  (`data(for:)`, `download(for:)`, `bytes(for:)`). Finch also adds Foundation's async byte
  sequences, `FileHandle.bytes`, `URL.resourceBytes` and `lines`, with their frozen
  iterators laid out as Apple's are. `finch-urlsession-test` serves HTTP on the loopback
  interface and matches Apple's run. Still to come: caching, cookies, authentication
  challenges, HTTP/2, streaming delegate data, and WebSocket and stream tasks.
- 2026-10-15: downloads and delegates. Download tasks stream to a file; a body cut short
  is `NSURLErrorNetworkConnectionLost` with resume data when the response had a
  validator, and `cancelByProducingResumeData:` and `downloadTaskWithResumeData:` resume
  with a Range request. `NSURLCredential`, `NSURLProtectionSpace`,
  `NSURLAuthenticationChallenge` and `NSURLCredentialStorage` (`NSURLCredential.m`, in
  memory) are new. Basic and Digest password challenges go to the task's delegate, or by
  default use the URL's user and password, then the storage's default credential, and a
  credential that works is stored. Digest uses MD5 with `qop=auth` and exposes
  `NSURLAuthenticationMethodHTTPDigest` to the delegate. A data task's delegate gets the
  response (and may cancel it) and the body as it arrives; any task's delegate may stop a
  redirect; a download's gets
  progress and where a resume began. HTTPS server-trust challenges now go to a task delegate,
  or to the session delegate when it has no task-level handler. `credentialForTrust:` accepts
  the peer; default handling checks it with `SecTrust`, while cancellation and rejection fail
  as Apple's do. The existing `finch-urlsession-test` still matches Apple's run;
  `finch-urlsession-trust-test` matches Apple's with a generated self-signed certificate.
- 2026-12-26: NTLM (`NSURLSessionNTLM.m`, from Microsoft's published MS-NLMP). The
  sign-in's two requests go over one HTTP/1.1 connection of the task's own, which isn't used
  again; the first goes without the request's body. NTLM is chosen before Digest and Basic.
  `finch-urlsession-ntlm-test` runs a server that checks the answers itself and matches
  Apple's. Finch differs on purpose in two ways: it takes the time from the server's
  challenge, so this Mac's clock may be wrong, and it always answers with NTLMv2, where macOS
  falls back to version 1 for a server that sends no description of itself. Left: Negotiate
  (Kerberos; a server that offers both is signed in to with NTLM), and CFNetwork's
  own `CFHTTPAuthentication`.
- 2026-12-26: HTTP/2. An https request offers it in the TLS handshake, and a session keeps
  one connection per origin that its tasks share (`NSURLSessionHTTP2.m`); requests that
  start together wait for the first one's connection. Framing and header compression are
  nghttp2's (MIT, linked in with its symbols hidden). Each connection has a thread for its
  socket, and the loading threads block on their streams, whose flow control windows open as
  they read. Refused streams, and harmless requests on a connection that had closed while
  idle, are sent again. Cancelling a task now ends its transfer over either protocol; before,
  a data task's ran on unseen. Loads run on threads of their own rather than
  dispatch's: 64 of them waiting at once used to leave none for the delegate queue. A body sent without a Content-Type gets the type macOS would
  guess, and suggested file names follow the type as macOS's do.
  `finch-urlsession-http2-test` runs a server of its own (`http2-test-server.c`) and matches
  Apple's run. Differences: macOS gives downloads a connection of their own; HTTP/1.1
  connections are still closed after each request; bodies aren't requested compressed or
  decompressed.
- 2026-12-27: HTTP/3 (`NSURLSessionHTTP3.m`), with Security's QUIC engine
  ([SECURITY.md](SECURITY.md), "QUIC") and nghttp3 (MIT, linked in with its symbols hidden). It is
  tried for a request with `assumesHTTP3Capable`, or once an origin's `Alt-Svc` header has offered
  it: the first alternative listed, on the same host, for as long as `ma` says. HTTP/3 gets 0.3
  seconds to be answered before TCP is tried too; the first there is used, so a network without UDP
  costs that much, once in five minutes for a session. An origin has one connection, of either
  protocol, and later requests share it whatever they assume. When packets stop being answered for
  about 6 seconds the connection is given up, and harmless requests go again over another. The
  server's certificate is judged, by the delegate or `SecTrust`, before the client answers its
  handshake: a refused server sees no request. There is no 0-RTT.
  `finch-urlsession-http3-test` has a server of its own (`http3-test-server.c`) and matches Apple's
  run; `finch-urlsession-http3-test fuzz 600` has the server say broken things. Differences: Apple
  keeps what `Alt-Svc` said on disk for sessions that aren't ephemeral, Finch while the session
  lives; Apple moves a connection to another network interface, Finch opens a new one; a delegate
  that takes over 0.3 seconds to accept a certificate still gets HTTP/3, where Apple's may have
  gone over to HTTP/2; and a malformed response other than one shorter than its `Content-Length`
  ends its connection (nghttp3's choice), not only its stream.
- 2026-12-26: compressed bodies (`NSURLSessionCoding.m`). Requests ask for gzip and
  deflate (and Brotli over https), and what comes back is decoded as it arrives, by zlib
  and libcompression. As on macOS: only the first coding a response lists is undone; a
  cut-off body gives what there was; a body that isn't in its coding fails with -1015,
  while one that goes wrong further on ends there without an error; gzip's checksum is not
  looked at; `.gz` and `.tgz` files stay compressed, by the name in Content-Disposition,
  or by the URL when the type is application/x-gzip, x-tar or octet-stream. The response's
  expected length is the decoded one for a short body that is already here, else unknown;
  macOS decides that by timing, so the test leaves it out. A compressed download makes no
  resume data. Accept-Language comes from the user's first language, by a table of what
  macOS sends. Metrics reach the delegate before a download's file, and for tasks with
  completion handlers too. `finch-urlsession-coding-test` (384 lines) matches macOS's.
- 2026-12-26: HTTP/1.1 connections are used again (`NSURLSessionHTTP1.m`). A session keeps
  a connection after a whole response, for a minute or the server's shorter Keep-Alive time,
  and opens at most `HTTPMaximumConnectionsPerHost` to a host, loads taking turns in order.
  As on macOS, GET and HEAD go again, twice, when a connection ends without an answer
  (-1005 after that); an answered password challenge leaves its connection; HTTP/1.0 needs
  a keep-alive header; interim (1xx) responses are read past. macOS fails chunked bodies
  with chunk extensions (-1017), which are valid HTTP: Finch reads them.
  `finch-urlsession-keepalive-test` (64 lines) matches macOS's.
- 2026-12-26: the command line's defaults and the registered ones belong to the process:
  every `NSUserDefaults` and `CFPreferencesCopyAppValue` for any app answer from them, so
  `-AppleLanguages '(fr)'` sets the preferred languages, as on macOS.
  `finch-defaults-arguments-test` matches macOS's.
- 2026-10-17: closed 607 items in the Foundation API audit. Added URL component formatting
  and parsing, locale-aware `PersonNameComponents` formatting and parsing, and measurement
  styles with usage-based unit choice, attributed number and unit parts, temperature options,
  and multi-unit person-height output. Exported existing Locale value getters, AttributedString
  view methods, and integer number and percent style factories from Finch's library. The
  123-line `finch-swift-overlay-test` matches Apple's output on the host; it covers URL and
  measurement formatting and parsing, attributed-string views, person names, and integer
  number and percent styles. The API audit reports 12,048 of 13,636 items
  present (88.4%), up from 11,441 at the start of this work. The app sweep checked 101 apps;
  26 are ready across Finch's frameworks, and 11 still have 24 missing Foundation imports.
  The requested host suite passes all nine tests. The Foundation diff run reports 1,916
  verified cases, 96 differences, and no crashes.
- 2026-10-15: Markdown constructors for `NSAttributedString` and Swift's
  `AttributedString(markdown:)` use the pinned cmark-gfm parser. Full syntax
  maps inline styles, links, images, headings, paragraphs, lists, quotes, code
  blocks and tables to Foundation's attributes and presentation intents.
  Inline-only modes, base URLs, language codes, source positions, file and data
  initializers, and malformed UTF-8 failure handling are covered by
  `finch-markdown-test`, which compares the printed string and attributes with
  Apple's Foundation. The parser is linked privately into Foundation and its
  `COPYING` notice ships with the image. Apple's custom extended-attribute
  syntax (`^[text](attribute: value)`) is not implemented; setting
  `allowsExtendedAttributes` does not enable it.
- 2026-10-09: Foundation's Combine integration (`swift/Finch/Foundation+Combine.swift`):
  the KVO, notification, timer and URL session publishers, the coder conformances, and the
  run loop and operation queue schedulers. Foundation links Combine, as Apple's does.
- 2026-10-09: `NSFileCoordinator` and `NSFilePresenter`, within one process
  (`NSFileCoordinator.m`). Readers make presenters relinquish to the reader, then save, then
  reacquire right after the accessor. Writers make presenters relinquish, and the reacquire
  waits until the next coordination (immediate for deletions), as Apple's does.
  `presentedItemDidChange` fires only when the file's modification date or size changed.
  Moves send `presentedItemDidMoveToURL:`, and access intents run asynchronously on the
  given queue. A presenter's own coordinator skips it. `finch-filecoordinator-test` matches
  Apple's run. Coordination across processes needs a file-coordination daemon, which comes
  later.
- 2026-10-09: the Swift overlays now build and run with Finch's own Swift
  runtime. `userland/Foundation/swift/overlay.sh` compiles FoundationEssentials
  and FoundationInternationalization from `swift-foundation` at
  `swift-6.3.1-RELEASE`, with `swift-collections` 1.1.6 linked privately.
  Historical Swift 5.4 Darwin sources supply bridges and extensions that the
  newer Foundation source does not carry. Finch supplies the remaining glue.
  `Foundation/build.sh` links these objects into Foundation itself, matching
  the library path apps use. Source licenses and notices ship in the image.
  The string bridge now handles Swift strings through CF copying, substring
  and byte conversion. NSError uses registered value providers for Swift
  localized errors, and NSIndexSet supplies the range access used by Swift.
  At that point `finch-swift-overlay-test` matched Apple's 78 lines on the host, with the
  loaded library paths checked separately. It covers collection and string
  bridges, Data, URL, dates, calendars, indexes, measurements, errors, Codable,
  logging and the tested AppKit Swift extensions. The Foundation, bridging,
  KVC, data, collections and archive comparisons also still match.
- 2026-10-27: Distributed Objects (`NSDistributedObjects.m`). `NSConnection`,
  `NSDistantObject`, `NSPortCoder`, `NSDistantObjectRequest` and the port name servers
  are Finch's own, over `NSMachPort` and names in the bootstrap namespace
  (`NSMachBootstrapServer`). A proxy's message travels as a request (target, selector,
  types, arguments) and the caller runs its run loop in `NSConnectionReplyMode` until the
  reply brings the result, out-parameters, or the remote exception, which is raised with
  Apple's "[NOTE: this exception originated in the server.]" prefix. Values and
  collections travel by copy, other objects as proxies, and an object that comes home
  arrives as a local proxy, as with Apple's. Servers make a child connection per client,
  so callbacks reach the client. The wire format is Finch's own (both ends run Finch).
  `NSMessagePort` (`NSPorts.m`, over CFMessagePort, found by name through
  `NSMessagePortNameServer`) and `NSSocketPort` (TCP over CFSocket, remote ports kept
  one per address as Apple's are) carry the same messages; Distributed Objects runs
  over socket ports between processes. `NSSocketPortNameServer` knows no names, as
  Finch has no Bonjour-backed name service. `finch-do-test` runs server and client
  processes over Mach, message and socket ports and matches Apple's run.
- 2026-10-27: a generated-comparison pass. `NSIntegralRectWithOptions` refuses options
  that don't name exactly two of an axis's edges and length; an ISO 8601 format of a
  single option is empty; `NSDateComponentsFormatter` formats only date components that
  have a field; ordered sets indent their descriptions as Apple's and refuse whole-set
  observation; ordered-collection differences accept nil object arrays; table intents
  check their column count; regular-expression and orthography checking results check
  their arguments. New: `NSProgress` file subscribers (in process), `+[NSAutoreleasePool
  showPools]`, `encodeNXObject:`/`decodeNXObject`, `poseAsClass:` (does nothing),
  `NSPort`'s connection scheduling, `-[NSPredicate allowEvaluationWithValidator:error:]`,
  NSFormatter's selection-aware partial-string check and upload tasks'
  `cancelByProducingResumeData:`; `NSNetService` and `NSTask` methods carry Apple's `out`
  qualifiers.
- 2026-10-27: a second comparison pass. `+[NSPredicate predicateFromMetadataQueryString:]`
  translates Spotlight's query language as Apple's does (wildcards to BEGINSWITH,
  ENDSWITH and CONTAINS, the c/d/w modifiers, && over ||, negation pushed inward,
  `InRange`, `$time` values, ANY for multi-valued attributes, a syntax error raising).
  `NSFileWrapper`'s serialized representation is Apple's flat RTFD format, so RTFD on
  the pasteboard and in `RTFDFromRange:` crosses systems (`finch-filewrapper-rtfd-test`).
  An XML document holds one element, reads a declaration-less document without
  inventing an encoding and replaces all its children with a new root;
  `NSXMLDTD -initWithData:` keeps the declarations it can read; nameless elements and
  DTD nodes write nothing. Also: NSURL's resource specifier (everything after the
  scheme), backwards `commonPrefixWithString:`, the date-components formatter's unit
  check, Apple's person-name parsing rules (no name from text without letters, middle
  names, CJK family names), user activities needing a type, scripting declarations
  needing their codes, path completion leaving the match array alone, and an object
  that KVO observes describing itself under its own class.

**Cookies (2026-12-28).** A site sets cookies only for itself and the domains it is in, as on macOS; before this date
Finch's storage kept those for any domain, so one site could set another's. None is kept for a public suffix
(`com`, `github.io`) or sent for one, secure cookies come only over HTTPS, and the `__Host-` and `__Secure-`
prefixes are held to their promise. `cookie-rules-test` compares 164 cases with macOS.

**Redirects (2026-12-28).** A redirect's request starts without a password: the `Authorization` an app gave the request
stays behind, and a password is asked for again, as on macOS, unless it is one kept for the session and the server
(scheme, host and port) is the same. Before this date both went along to another port of the same host, and from HTTPS
to HTTP. A server can't lead to a `file:` URL. Finch is stricter than macOS in one thing: macOS sends the session's own
`Authorization` and a request's own `Cookie` header to whatever server a redirect names, Finch only to the same one.
This difference is deliberate. An app that sets either and is redirected to another host, port or scheme gets that
server's 401, or its page for someone not signed in, where it is let in on macOS; it can add the header to the request in
`URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:`.
`urlsession-redirects-test` compares the rest, and fails if Finch sends those.
**Connecting (2026-12-28).** `NSURLSession` tries a host's IPv4 and IPv6 addresses in turn, the next a quarter of a
second after the last or once that has failed, and takes the first that connects, as macOS does; it no longer waits
for a dead one to give up. When none answers in the request's time the error is `NSURLErrorTimedOut`, as on macOS.
`urlsession-addresses-test` compares both. Sockets of `CFStream` and HTTP/3 still try one address after another.

**Cookies between sites, and HSTS (2026-12-28).** A page loaded without TLS can't replace, remove or shadow a secure
cookie, whatever its path. A cross-site request that isn't a plain read goes without lax cookies, also as the page's own
load, and what a page embeds from another site sets no lax or strict ones. `urlsession-privacy-test` compares these with
macOS. One difference stays: macOS forgets a `Strict-Transport-Security` header when the URL's host has a capital
letter, Finch heeds it.

**The HTTP cache (2026-12-28).** `NSURLCache.m` follows RFC 9111 as a private cache, for each hop of a load, and is
compared with macOS by `urlsession-privacy-test`: what `no-store` (in the answer or the request) forbids isn't kept,
`Vary` and the request's partition (`_kCFURLCachePartitionKey`, which WebKit sets) are part of what an entry answers,
stale entries and those with `no-cache` or `must-revalidate` are asked about with their `ETag` and `Last-Modified`, a 304's
headers replace the kept ones except those about the body, and the delegate's `willCacheResponse` decides. Answers marked
`private` and those to requests with a password are kept, as on macOS: a server that gives different users different
answers has to say `Vary` or `no-store`. A kept answer doesn't set its cookies again. Parts (`Range`, 206) go to the
server and aren't kept.

- *Files.* An entry is a file named by the SHA-256 of its URL and partition: a mark, the SHA-256 of the rest, and a
  secure archive. A file that was changed, cut short, or belongs to another URL is thrown away. Only its owner can read
  it. The digest finds damage; it isn't proof against someone who can write to the folder.
- *Several processes.* Each file is written beside its place and moved there, so a reader finds an old or a new one,
  whole. A process doesn't hear that another removed an entry it has in memory: it uses that until it is stale.
- *The earlier format.* Files from before this date (`<16 digits>.cache`) may hold `no-store` answers. They are deleted
  unread the first time a cache looks into its folder; a cache that is never used again keeps them.
- *Stricter than macOS.* After a POST macOS answers the next GET with the POST's answer, and it keeps an entry whose 304
  says `no-store`, and asks the server under `returnCacheDataDontLoad` when `Vary` rules out what is kept. Finch does
  none of these, and forgets an entry after a PUT too. `urlcache-files-test` checks them.
- *Not there.* Downloads don't use the cache, `stale-while-revalidate` and `stale-if-error` are ignored, and a custom
  protocol's answers are kept without asking the delegate.

### The Swift overlays

`userland/swift/overlays.sh` builds the Darwin overlay libraries after the
runtime and Foundation. ObjectiveC and Dispatch use the pinned objc4 and
libdispatch sources. CoreFoundation, IOKit, simd and Darwin use the pinned
Swift 5.4 and 5.2.5 open sources plus Finch's additions, and SpriteKit uses 5.2.5's. Finch supplies XPC,
UniformTypeIdentifiers, OSLog, QuartzCore, CoreImage, CoreMIDI, CoreAudio, CoreMedia,
Metal and Compression overlays (the last four on the 5.2.5 sources), CoreLocation,
VideoToolbox, Intents (its strings on 5.2.5) and QuickLookUI, and the
newer logging and locking parts of `os`. The build leaves an overlay out if
its Foundation imports are still missing.

`userland/swift/framework-shims.sh` makes the overlays that moved into their
frameworks: Foundation, AppKit, CoreGraphics, CoreData, CloudKit, Contacts, Vision,
CryptoTokenKit and System_Foundation. Each only re-exports its framework, so it has
as much of the Swift half as Finch's framework does.

`tools/check-swift-parity.sh` compares exported Swift names. On 2026-10-09,
CoreFoundation, ObjectiveC, IOKit, simd and Darwin have all the checked names.
Foundation supplies 12,536 of Apple's 13,546 names, plus 799 names from its
open-source build. AppKit supplies 293 of Apple's 4,660 Swift names. Dispatch,
`os`, XPC, QuartzCore and the core runtime still have missing names. These
counts are a link check, not a claim that every method behaves like Apple's.

How Foundation's Swift half is put together (`userland/Foundation/swift`):
swift-foundation is compiled the way Apple compiles it into Foundation.framework
(module `Foundation`, `-import-underlying-module`, `FOUNDATION_FRAMEWORK`), so
its declarations and mangled names are Apple's. The private modules that mode
imports (`_ForSwiftFoundation`, `Foundation_Private`, `CoreFoundation_Private`,
`DarwinPrivate`, `QuarantinePrivate`, ...) are Finch's headers in `shims/`,
declaring only what the sources call; `NSForSwiftFoundation.m` implements the
Objective-C side (the `_NSCalendarBridge`, `_NSLocaleBridge` and
`_NSTimeZoneBridge` superclasses of swift-foundation's Swift NSCalendar,
NSLocale and NSTimeZone, the private NSFileManager, NSURL, NSLocale and
NSBundle methods, `NSPersonNameComponents`, `NSFileSecurity`, the Markdown and
inflection attribute names). Where Apple's NSURL, NSURLComponents, NSUUID and
NSProcessInfo are Swift subclasses, Finch keeps its Objective-C classes and
bridges through them (`swift-foundation.exclude`; `Finch/URL+NSURL.swift`,
`Darwin/UUID+NSUUID.swift`). Five patches change swift-foundation in
`userland/patches/swift-foundation`. `Darwin/` is the swift-5.4 Darwin overlay,
less what swift-foundation now carries: collection and NSError bridging,
NSString API, IndexSet, CharacterSet, Notification, Measurement and the NS*
extensions. `Finch/` is Finch's own Swift for what Apple keeps in Foundation's
private half: `String(localized:)`, `String.LocalizationValue`,
`LocalizedStringResource` and `AttributedString(localized:)` over bundle string
tables; `AttributedString(markdown:)` with a small Markdown parser;
`Morphology`, `InflectionRule`, `TermOfAddress` and `PresentationIntent` (carried,
not applied); and the linked-on-or-after switches (all current behaviour).

The default and the system's time zone are kept in Core Foundation, and Swift's caches are told
when either is set (`Finch/TimeZone+CoreFoundation.swift`). As on macOS, `NSTimeZone.default` is
what calendars and date formatters use; `TimeZone.current`, `autoupdatingCurrent` and
`NSTimeZone.local` stay the system's, whatever the default; and a changed `TZ` counts from
`resetSystemTimeZone` on, and doesn't change a default already there.

The current app sweep checks 101 apps. Twenty-six load with no missing Finch framework
symbols; 11 still have 24 missing Foundation imports. Most other app blocks come from
frameworks Finch does not ship. The Foundation API audit reports 13,540 of 13,636 public
items present (99.3%); those left are private classes, and `NSFileHandle`'s
notifying calls, which as in Apple's only its concrete class has. Swift predicates and expressions archive, and convert to `NSPredicate` and
`NSExpression`, through `ReflectionInternal`: Finch's own small module (`swift/ReflectionInternal`,
linked in hidden) that takes a type apart into its nominal type and generic arguments and
puts it together again with the runtime's exported metadata functions.

The current compiler also needs pointer signing that the open Swift runtime
does not yet apply in every place. `userland/swift/patches` handles metadata,
protocol tables, copied Objective-C class data and class pointers. The build
applies these patches before Swift's source-copy step. It authenticates and
re-signs pointers; it does not turn the checks off. `finch-swift-runtime-test`
covers generic classes, protocol tables, regexes, locks, actors, tasks and
backtraces. Its output matches Apple's on the host.

Finch's Runtime module uses `dladdr` for backtrace names. It does not load
CoreSymbolication or CrashReporterSupport. Source lines and inline frames are
not available through this path. Its path formatter keeps only the file name.
Foundation's attributed-string lookup uses `RTLD_NOLOAD` when checking for
optional attribute providers; it does not load a missing UI framework.

### Earlier checks

- 2026-10-08: CF compiles as Objective-C with Apple's dispatch (patch 0003,
  `CFObjCDispatch_Finch.h`, `CFObjCMessages_Finch.h`). It hosts `NSException`
  (with the standard names and Apple's uncaught-exception report), `NSArray`,
  `NSMutableArray`, `__NSPlaceholderArray`, `__NSCFArray`, `NSEnumerator` and
  `__NSFastEnumerationEnumerator`, the `isNS…__` type tests, and `__NSCFString`'s
  NSString primitives. `finch-bridge-test`, which covers CF calls on an ObjC
  `NSArray` subclass, NSArray messages on CFArrays, the class cluster, fast
  enumeration and exceptions, prints the same 45 lines against Apple's
  CoreFoundation and Finch's, on the host and in the VM. `finch-cf-test` is
  unchanged (identical to Apple's).
  Two fixes to swift-corelibs came with it: the ObjC path in
  `CFArrayGetValueAtIndex`, and isa updates when an instance is retyped
  (CFDictionary and CFSet are made as CFBasicHash), which an ObjC-aware
  `CFHash` relies on.
- 2026-10-08: CF also hosts `NSDictionary`/`NSMutableDictionary` (keys copied,
  as NSDictionary promises), `NSSet`/`NSMutableSet`, `NSData`/`NSMutableData` and
  `NSDate`, with `__NSCFDictionary`, `__NSCFSet`, `__NSCFData` and `__NSDate` as
  the classes of CF's own objects, plus `NSNull`'s `<null>`. Each concrete
  class's `+alloc` goes through its placeholder, so `[[obj class] alloc]`
  makes a CF object. `finch-bridge-test` now covers all of them (90 lines):
  CF calls on ObjC subclasses, NS messages on CF objects, mutation, copying,
  fast enumeration, descriptions, exceptions. Its output is identical to
  Apple's CoreFoundation on the host and in the VM.
- 2026-10-08: message forwarding, as Apple's CF provides it. That means libobjc's forward
  handler (`NSForwarding_arm64.s`: the message's registers saved in a frame
  in Apple's measured layout, with unwind info so exceptions pass through),
  `-forwardingTargetForSelector:`, `-forwardInvocation:` with an
  `NSInvocation`, and `-doesNotRecognizeSelector:` raising Apple's
  "unrecognized selector sent to instance" exception. `NSMethodSignature`
  places arguments by Darwin's arm64 ABI, with the same frame offsets as
  Apple's (checked against its debug description): sub-word integers
  extended, HFAs a member per v register, composites over 16 bytes by
  reference, stack arguments at natural alignment. `NSInvocation` builds,
  invokes, retains arguments and swaps return values. Also `NSGetSizeAndAlignment` and NSObject's
  `-methodSignatureForSelector:`, `-description` and `+description`.
  `finch-forward-test` (unrecognized selectors, forwarding targets, a
  proxy, hand-built invocations across every ABI case) is identical to
  Apple's on the host and in the VM.
  Next in CF: `NSOrderedSet`, `NSURL`, `NSLocale`/`NSTimeZone`/`NSCalendar`,
  `NSRunLoop`/`NSTimer`, streams, literal classes, tagged-pointer strings.
- 2026-10-08: **Finch's Foundation.framework** (`userland/Foundation`), compiled
  against the SDK's Foundation headers so every method has Apple's
  signature, linked as Apple's (Versions/C, 4424.1.255, re-exporting libobjc
  and CoreFoundation). CF links it upward through a stub naming the classes CF
  subclasses (`cf-imports.txt`). `__NSCFString` is now an `NSMutableString`,
  `__NSCFNumber` and `__NSCFBoolean` are `NSNumber`s, and `__NSCFCharacterSet` is an
  `NSMutableCharacterSet`. First classes: NSString and NSMutableString (class
  cluster over CFString, paths, encodings), NSNumber and NSValue (with clang's
  constant number literals), NSCharacterSet, NSError, NSAutoreleasePool, plus
  NSLog, the NSStringFrom…/…FromString functions, NSHomeDirectory and
  friends, and Foundation's categories on CF's collections (joining, sorting,
  file I/O). CF gains the constant literal classes (`NSConstantArray`,
  `NSConstantDictionary`), the empty singletons `@[]`/`@{}` refer to, and the
  `@catch (NSException *)` type. `finch-foundation-test` (ARC and literals,
  as apps are built; 92 lines) is identical to Apple's Foundation on the host
  and in the VM, and gcore dumps a process in the VM through GCoreFramework
  on Finch's Foundation. **`tools/check-closed.py`: nothing Finch builds links
  a closed library.**
- 2026-10-08: collection descriptions in Apple's property-list text
  (`NSDescription_Finch.m` in CF): quoting (only ASCII letters and digits
  go bare), escapes, nesting indentation, sorted string keys, sets as
  `{( )}`. `CFCopyDescription` and `%@` give that text for arrays,
  dictionaries and sets, as Apple's do (patch 0003), and `%@` of any
  Objective-C object is its `-description`. Checked line for line against
  Apple's in `finch-foundation-test`. `tools/cf-patch.sh` folds edits in
  the swift-corelibs tree into the last CF patch.
- 2026-10-08: the run-loop and threading layer. In CF: `NSRunLoop` (one per
  CFRunLoop), `NSTimer` with `__NSCFTimer` as CFRunLoopTimer's class
  (target/selector, block and invocation timers; `-fire`; user info), the
  run-loop mode names, and `NSBlock`, which CF makes the superclass of
  libclosure's block classes at startup, as Apple's does. In Foundation: `NSThread`, the
  `NSLock` family, `NSNotification`/`NSNotificationCenter` (weak observers,
  block observers on operation queues), `NSOperation`/`NSBlockOperation`/
  `NSInvocationOperation`/`NSOperationQueue` on libdispatch (asynchronous
  operations wait for KVO), `NSProcessInfo`, and NSObject's `-performSelector:`
  variants (onto a thread's run loop, after a delay, cancellable).
  `-[NSInvocation invoke]` now leaves the arguments intact: it used to
  write the result over argument 0. `finch-runtime-test` (45 lines) is
  identical to Apple's on the host and in the VM, as are the other four.
- 2026-10-08: files, URLs and bundles. In CF: `NSURL` with `__NSCFURL` as
  CFURL's class (components, file URLs, path editing, standardizing, and
  descriptions that show the base), plus `__apply:context:` and
  `__applyValues:context:` for CF's apply functions. In Foundation:
  `NSURLComponents` and `NSURLQueryItem` over CF's URL components, NSString's
  percent encoding and NSCharacterSet's URL sets, `NSFileManager` (create,
  copy, move, link, remove, attributes, directory enumeration with
  `-skipDescendants`, standard directories), `NSSearchPathForDirectoriesInDomains`
  through Libc's sysdir (in Apple's order, cryptexes included), `NSBundle`
  over CFBundle (one object per bundle, resources, localized strings,
  `+bundleForClass:`), `NSPropertyListSerialization`, and property-list and
  string file I/O. Finch's frameworks now carry Info.plists with Apple's
  identifiers (`tools/mkframeworkplist.sh`). `finch-files-test` is identical
  to Apple's (the CFURL class name aside, which it doesn't print).
- 2026-10-08: international. In CF: `NSLocale`, `NSTimeZone`, `NSCalendar` and
  `NSDateComponents`, with `__NSCFLocale`, `__NSCFTimeZone` and `__NSCFCalendar` as
  the classes of CF's objects (Apple's are Swift now; the behaviour is ICU's
  either way); `NSUserDefaults` over CFPreferences (argument, app, global and
  registration domains, Apple's typed conversions); the 274 `NS*` string
  constants Apple's CF exports (`NSConstants_Finch.c`, 52 of them linker
  aliases of CF's own kCF constants, as on macOS); `_CFAutoreleasePoolPush`,
  with an autorelease pool around each run-loop callout as Apple's run loop
  has. CF now asks ObjC numbers for their type (`DEPLOYMENT_RUNTIME_OBJC`
  paths in CFNumber), which literal numbers need. In Foundation: `NSFormatter`,
  `NSDateFormatter` and `NSNumberFormatter` over CF's formatters. The image gets
  the time-zone database, built from IANA's tzdata 2026c (`userland/tzdata`).
  `finch-intl-test` is identical to Apple's on the host and in the VM.
- 2026-10-08: key-value coding and observing. In Foundation: KVC (Apple's
  accessor and instance-variable search, boxing of scalars and structs, key
  paths, the collection operators, `-mutableArrayValueForKey:`, dictionaries'
  KVC), KVO by isa-swizzling into `NSKVONotifying_<Class>` (setters for every
  argument type, the new/old/initial/prior options, dependent keys,
  key-path observers that follow intermediate objects, and to-many changes
  through the mutable proxy), `NSIndexSet`/`NSMutableIndexSet` with
  NSArray's index-set methods, and the geometry functions and NSValue boxes
  (`NSStringFromRect` and so on). NSValue strips field names from type
  encodings and describes NSRange and the geometry types as Apple's does.
  `%@` in Foundation's (and NSException's) formats now uses `-description`,
  as Apple's does (a CFBoolean is `1`, not CF's `true`), and
  `NSProcessInfo.arguments[0]` is the full executable path. `finch-kvc-test`
  is identical to Apple's on the host and in the VM; `@sum` and `@avg`
  return NSNumbers until NSDecimalNumber exists.
- 2026-10-08: data formats. `NSDecimalNumber`, `NSDecimalNumberHandler` and
  the `NSDecimal` functions (128-bit mantissas, worked on 1024-bit integers
  so any two exponents line up; division to 39 digits, truncated, as
  Apple's; every rounding mode); `NSScanner` (Apple's skipping, overflow and
  hex rules, `-scanDecimal:`); `NSJSONSerialization` (Apple's number types,
  error messages and positions, JSON5, pretty printing and sorted keys in
  Finder's order); `NSUUID` (`__NSConcreteUUID`); `NSSortDescriptor` and the
  descriptor, function and binary-search sorting methods; NSObject.h's
  `NSAllocateObject` family. `@sum` and `@avg` now answer NSDecimalNumbers.
  Numbers Foundation makes keep their type ([NSNumber numberWithLongLong:5]
  is a `q`; CF's small-integer cache made it an `i`), and unsigned values
  above `LLONG_MAX` are `Q`. `finch-data-test` is identical to Apple's on
  the host and in the VM.
- 2026-10-10: typedstream. `NSArchiver` and `NSUnarchiver` (`NSArchiver.m`) write
  and read NeXT's non-keyed archive format byte for byte as Apple's do: the
  header (version 4, "streamtyped", system version 1000), a type string per
  call (or per `encodeValuesOfObjCTypes:` group), integers in one byte for
  -110..127 and tagged 2-, 4- and 8-byte forms past it, floats as integers
  when integral, shared strings (types, class names, selectors) and one
  object table (objects, classes with their versions and superclass chains,
  C strings by pointer), with references counted from 0x92. Root objects take
  two passes so conditional objects appear only if encoded unconditionally;
  big-endian NeXT archives ("typedstream") read too. The classes' non-keyed
  coding follows Apple's: NSArray and NSDictionary counts are `i`, NSData is
  `encodeDataObject:` (and decoding NSData gives the coder's mutable data, as
  Apple's), NSURL is a has-base `c`, the base and the relative string,
  attributed strings are runs of `iI` (attributes' number from 1, length)
  with each new dictionary after its first run, NSNumber decodes as a number,
  geometry is floats (`ff`, `ffff`), and NSString and NSMutableString are at
  class version 1. `finch-typedstream-test` matches Apple's 77 lines,
  including decoding and re-archiving an archive Apple's NSArchiver made.
  Stickies' migration service needed it.
- 2026-10-08: archiving. `NSCoder` (the unkeyed API from its primitives,
  secure decoding, geometry keys), `NSKeyedArchiver` and `NSKeyedUnarchiver`
  writing and reading Apple's archive format: objects numbered as Apple's
  archiver numbers them (contents before their class entry, strings shared
  by value, conditional objects numbered when first referred to), plist
  values in place, the unkeyed API under `$0`, `$1`..., C arrays as
  `_NSKeyedCoderOldStyleArray`, structs refused. Every Foundation and CF
  class Finch has codes itself under Apple's keys (`NSCodingClasses.m`), and
  CF's concrete classes name their mutable or immutable class for coding.
  NSObject gets the coding hooks, `NSAllocateObject`'s family is in, and
  NSData gets base64. `finch-archive-test` is identical to Apple's on the
  host and in the VM, including decoding an archive Apple's Foundation made.
  Modern compiled nibs are `NIBArchive` files, not keyed archives; AppKit
  will bring that decoder.
- 2026-10-08: text and collections. `NSAttributedString` and
  `NSMutableAttributedString` (abstract classes on two primitives each, the
  mutable-string proxy, enumeration, Apple's archive format with LEB128 run
  info), with CF's `__NSCFAttributedString` as CFAttributedString's class;
  `NSRegularExpression`, `NSTextCheckingResult` (Apple's result class names)
  and NSString's regular-expression search, over CF's ICU regexes;
  `NSDataDetector` for links and phone numbers with Finch's own patterns
  (Apple's is the closed DataDetectorsCore; dates, addresses and
  flights since 2026-12-27, `NSDataDetectorFinder.m`); `NSHashTable`, `NSMapTable`, `NSPointerArray`,
  `NSPointerFunctions` and the C map/hash table API, with zeroing weak
  entries; `NSCountedSet`; Apple's Cocoa error descriptions. `NSOrderedSet`
  and `NSCache` live in CoreFoundation, as Apple's do: binaries linked
  against the SDK bind them there. Sets and ordered sets nested in a
  collection's description are quoted, as Apple's are.
  `finch-collections-test` is identical to Apple's on the host and in the VM.
- 2026-10-08: coverage and odds and ends. `tools/check-framework-api.py`
  compares Finch's exports with the SDK's (classes and C symbols, in the
  image Apple puts them in; Foundation re-exports CF, so Foundation's API
  may come from CF but not the reverse). New: `NSProxy` (a root class on
  libobjc's reference counting), `NSAssertionHandler` (what NSAssert calls;
  failures go to os_log as Apple's do), `NSIndexPath`, `NSDateInterval`,
  `NSAffineTransform`, `NSValueTransformer` and its named transformers,
  `NSUndoManager` (groups, event grouping on the run loop, redo, invocation
  proxies, block handlers, levels, notifications), `NSNotificationQueue`,
  `NSSetUncaughtExceptionHandler`, zones and pages, NSDebug.h's switches,
  HFS type codes, and the error domains, keys, exception names and old
  defaults keys Apple exports. `finch-misc-test` is identical to Apple's on
  the host and in the VM.
- 2026-10-08: streams, ports and processes. In CF, as Apple's are:
  `NSStream`, `NSInputStream` and `NSOutputStream` with `__NSCFInputStream`
  and `__NSCFOutputStream` as CFReadStream's and CFWriteStream's classes
  (delegate events through CF's client callback), `CFStreamCreateBoundPair`
  (swift-corelibs lacks it), `NSPort` and `NSMachPort` over CFMachPort
  (components as out-of-line memory and port descriptors), and
  `__NSCFError`, which bridges CFError to NSError. In Foundation:
  `NSFileHandle` (background reads that notify on the asking thread's run
  loop, readability handlers), `NSPipe`, `NSTask` (posix_spawn, a dispatch
  process source for termination), `NSPortMessage` and `NSHost`. CF's
  lookups of Apple's closed CarbonCore, CoreServicesInternal and CFNetwork
  (dlopen at run time, which `tools/check-closed.py` can't see) are patched
  out. `finch-streams-test` is identical to Apple's on the host and in the
  VM; resolving host names in the VM waits for mDNSResponder.
- 2026-10-08: predicates. `NSPredicate` (true, false, block, comparison and
  compound predicates) and `NSExpression` (constants, key paths, variables,
  functions, aggregates, subqueries, set operations, conditionals, blocks),
  with Apple's class names. Format strings parse by recursive descent with
  Apple's precedence, options ([cdn]), modifiers (ANY, ALL, NONE, SOME),
  subscripts (FIRST, LAST, SIZE), CAST, TERNARY, SUBQUERY and the
  arithmetic and statistics functions; descriptions and evaluation follow
  Apple's (integer division, constant casts folded when parsed, 0o and 0b
  literals as 0). Arrays, sets and ordered sets filter with predicates. A
  bare collection operator (@sum without a key) now fails as Apple's KVC
  does. UTI comparisons ask UniformTypeIdentifiers (since 2026-12-27; before
  that they evaluated false). `finch-predicate-test` is identical to Apple's on the host and
  in the VM.
- 2026-10-08: documents. `NSProgress` (parent and child trees, implicit
  children while current, cancel/pause/resume with handlers, KVO-observable
  fraction), `NSByteCountFormatter`, `NSISO8601DateFormatter`,
  `NSDateComponentsFormatter` (English for now: Apple's localizes through
  ICU's measure formats, which have no C API),
  `NSOrderedCollectionDifference` and the array and ordered-set diffing
  methods, `NSDistributedNotificationCenter` (since 2026-10-27 over CF's
  distributed center and finch-distnoted, between processes; `finch-distnotify-test`
  matches Apple's within a process), and `NSFileWrapper` (files, directories and links, Apple's
  numbered keys for clashing names, Apple's serialized RTFD form). NSData reads URLs.
  `finch-documents-test` is identical to Apple's on the host and in the VM.
- 2026-10-08: units, measurements and XML. `NSUnit`, `NSDimension` and all 22
  of Apple's dimensions with every unit Apple's has (symbols and conversion
  factors read from Apple's, Fahrenheit's odd constant included), each class
  property one immortal instance of a runtime `_NSStatic_` subclass as Apple's
  (miles per gallon, on the private `NSUnitConverterReciprocal`, an ordinary
  one); `NSUnitConverterLinear`; `NSMeasurement` (conversion, arithmetic in the
  base unit, Apple's equality, hashes and exception messages, secure coding
  under Apple's keys). `NSMeasurementFormatter` works as Apple's, through the
  private `NSUnitFormatter` and ICU's measure formats (Apple's `uameasfmt` C API
  in libicucore, which Foundation now links): each unit carries its ICU unit,
  the locale's preferred units come from ICU's usage data ("road", "person",
  "food", "weather"...), and natural scale picks units with Apple's
  thresholds, per measurement system. **libxml2** is new in Finch's image:
  Apple's libxml2-39.10 (the 26.4 release), built from the project's own
  sources and settings (`userland/oss/libxml2.build.sh`; Xcode's build of the
  project stalls) with Apple's version and exactly Apple's 1,683 exports.
  `NSXMLParser` runs on it as Apple's does: data and streams go through the push
  parser in Apple's chunk sizes, entities are substituted, the delegate may
  resolve undeclared ones, namespaces are reported or processed, and errors
  carry libxml2's codes, messages, lines and columns, with Apple's stopping
  rules (the first fatal error reaches the delegate, the parse ends with
  libxml2's code 111; aborting gives `NSXMLParserDelegateAbortedParseError`).
  Its quirks are kept: attribute types and element models are empty strings,
  and text right after a reference to a declared entity is dropped.
  `finch-measurement-test` (522 lines: every unit, five locales, every style
  and option) and `finch-xmlparser-test` (811 lines) are identical to Apple's
  on the host. `NSXMLDocument` and the rest of the tree API aren't done.
- 2026-10-09: NSURL's resource values (names, kinds, sizes, dates, permissions, type
  identifiers) from lstat(2), with what each key answers for files, directories,
  packages, symbolic links and missing files as macOS 26.4's. Type identifiers come from
  Finch's UniformTypeIdentifiers (`userland/UniformTypeIdentifiers`): UTType over a table
  of the system's declared types plus the app's own, and dynamic types whose `dyn.`
  identifiers encode their tags as Apple's do. `finch-uti-test` matches Apple's on the
  host.
- 2026-10-09: NSXPC. `NSXPCConnection` (service, Mach-service and endpoint
  connections, peers), `NSXPCListener` (`+serviceListener`, which runs an XPC
  service's main loop through `xpc_main` as Apple's does, `+anonymousListener`,
  Mach services), `NSXPCInterface`, `NSXPCListenerEndpoint` and `NSXPCCoder`
  (`NSXPCEncoder`, `NSXPCDecoder`), over Finch's libxpc
  (`NSXPCConnection.m`; wire format in `docs/design/XPC.md`, "NSXPC"). Remote
  object proxies are `__NSXPCInterfaceProxy_<protocol>` subclasses of
  `_NSXPCDistantObject`, as Apple's; arguments travel by the protocol's
  extended type encodings (scalars, structs, secure-coded objects checked
  against the interface's classes, proxies, xpc objects), and the receiver's
  reply block is a heap block whose invoke function is `_objc_msgForward`, so
  CF's forwarding turns its call into the reply. Queues, ordering,
  `+currentConnection`, synchronous proxies, interruption and invalidation,
  errors 4097/4099/4101 with Apple's descriptions, and the `NSXPCInterface`
  defaults and exceptions follow Apple's. `finch-nsxpc-test` (in
  `FinchXPCTest.app`, with its XPC service `org.finch.test.nsxpc.xpc`) prints
  the same 135 lines against Apple's Foundation and launchd on the host and
  against Finch's Foundation, libxpc and finch-init in the VM, but one: a
  connection to a listener that refuses it is invalidated on Finch (Apple's
  libxpc reports an interruption and reconnects). Three libxpc fixes came with
  it: `xpc_connection_set_target_queue` crashed (the connection queue was made
  with a fixed target), clients learn the server's audit token from replies and
  peers the client's from the handshake (so `processIdentifier` works), and a
  dead-name notification for a name already given up no longer trips a Mach
  port guard. An app's own XPC services (2026-10-10): `xpc_connection_create(name)`
  looks for a bundle with that identifier in the main app's
  `Contents/XPCServices` and asks finch-init (op `xpc-service`) to load it as
  an on-demand job serving that Mach service, as the caller's user, in the
  caller's domain (finch-init checks the bundle is inside the caller's app).
  Stickies' StickiesMigration service runs this way. Since 2026-12-27 services
  in frameworks and several instances of one work too (`XPC.md`, "XPC
  services"). Not yet: `NSProgress`
  returns, timeouts and code-signing requirements.
- 2026-10-15: Foundation API gaps. Added localized bundle lookup and resource
  paths; byte-count formatting from measurements; length, mass and energy
  formatters; calendar date operations backed by swift-foundation; the newer
  `NSDateComponents` day-of-year and repeated-day fields; file URL links,
  relationships, mounted-volume listing and display paths; file-wrapper path
  and symbolic-link methods; URL data constructors and invalid-character
  encoding; and Markdown parsing options, source positions and presentation
  intents. Markdown constructors now use cmark-gfm; Apple's custom
  extended-attribute syntax remains unsupported. Cloud-backed bundle, ubiquity,
  app-group and file-provider services
  remain out because Finch has no matching cloud service. Grammatical
  formatting and inflection remain out until Finch has the required language
  rules. Distributed Objects, scripting, garbage collection and private-looking
  audit entries remain skipped. The Foundation audit fell from 44 missing
  classes and 132 methods to 38 classes and 89 methods.
  `finch-foundation-gaps-test`, `finch-foundation-test`,
  `finch-foundation-more-test`, `finch-foundation-audit-test`, `finch-misc-test`
  and `finch-intl-test` all match Apple's host run.
- 2026-10-15: another Foundation API-gap pass. `NSDistributedLock` uses an
  atomically-created marker so processes cannot take the same lock at once;
  `lockDate` keeps the lock file's last acquisition time, and `breakLock`
  removes the marker so another process can take over. `NSURLSessionTaskMetrics`
  and its transaction records report request/response objects, redirect counts,
  timing through DNS, connection, TLS and transfer, socket addresses, byte
  counts, and the delegate callback before task completion. The comparison test
  also checks regular-expression capture ranges, the stored state in
  `NSUserActivity`, and `appendLocalizedFormat:` preserving the format's
  attributes. Those classes and the length, mass and energy formatters were
  already implemented. The seven requested Foundation host comparisons match
  Apple's output. The API audit moved from 38 missing classes and 86 missing
  methods to 35 classes and 85 methods. `NSPurgeableData` is hidden in
  the current macOS SDK behind a disabled declaration. Finch's Swift morphology
  values can store grammatical data, but Finch has no language rules to apply
  it, so the Objective-C morphology wrappers and actual inflection remain out.
- 2026-10-15: the Swift overlay now gives `FileHandle` its read, write and seek
  calls, `URLCache` its directory initializer, `NSAttributedString` its Markdown
  initializer, and `NSCoder` its secure array-decoding call. The older cache
  initializer also applies Apple's minimum disk-cache size. `foundation-overlay-test`
  matches Apple's for these calls. The app sweep moved from 19 apps missing 105
  imports across 61 names to 17 apps missing 77 imports across 53 names. The
  remaining top gaps are newer person-name, URL and measurement formatting APIs,
  along with extension and security classes.
- 2026-10-26: CoreFoundation now exports every Objective-C class Apple's does
  (41; it had 35). New in CF: `NSConstantData` and `NSConstantDate` with
  Apple's instance layouts (`{isa, length, bytes}`, `{isa, double}`), immortal,
  allocating NSData's or NSDate's placeholder; `NSTaggedPointerString` and
  `NSIndirectTaggedPointerString`, registered with the runtime for NSString's
  tag and the first Foundation extended tag, made by
  `_CFStringCreateTaggedPointerString` (up to seven ASCII characters) and by
  Swift, which now bridges its immortal ASCII strings to indirect ones as on
  macOS (CF's own string functions still make ordinary strings);
  `NSBlockInvocation`, invoking a block through the block's own invoke pointer
  and refusing selector messages as Apple's does; and `NSSharedKeySet`, moved
  from Foundation to CF where Apple has it, with indexes, chained key sets and
  Apple's archive keys. The Swift overlay copies tagged strings when bridging
  them back, as Apple's does. `finch-cf-classes-test` (55 lines) and the new
  literal checks in `swift-overlay-test` match Apple's on the host.
- 2026-10-27: eight of the classes Foundation still lacked, as Apple's: the
  grammar model (`NSMorphology` with every grammatical field and Apple's names
  for them, `NSMorphologyPronoun`, the deprecated `NSMorphologyCustomPronoun`
  and its English validation, `NSTermOfAddress` with its three shared terms and
  localized ones, the automatic and explicit `NSInflectionRule`s, all with
  Apple's equality, hashes and archive keys); `NSExtensionItem`, keeping its
  title and content as RTF in its user info as Apple's does (UIFoundation loaded
  on demand) and `NSExtensionContext` (no hosted extensions yet, so no input
  items); `NSProtocolChecker` (`NSConcreteProtocolChecker` instances passing on
  only the protocol's messages); `NSPurgeableData` with Apple's access counting
  and messages; and `NSGarbageCollector`, whose default collector is nil.
  `NSError` descriptions now quote the debug description as Apple's do (after a
  POSIX or Mach error's own text), with Mach and OSStatus wording; a nested
  secure-decoding failure fails the whole unarchive, with Apple's newer message
  naming each class's address and bundle. `finch-new-classes-test` (94 lines)
  matches Apple's. The generated API comparison went from 3660 to 3689 verified
  items (481 differ, no crashes).
- 2026-10-27: NSURLSession's WebSocket and stream tasks (`NSURLSessionSockets.m`,
  over the same connections and TLS as its HTTP loads, with server trust going to
  the delegate). A WebSocket task sends Apple's upgrade (the request rewritten to
  http or https, subprotocols in `Sec-WebSocket-Protocol`, the session's cookies)
  and checks the server's accept key; a server that won't upgrade fails it with
  `NSURLErrorBadServerResponse` and its response kept. Messages are reassembled
  from fragments and queued for receives in order; pings get their pong handlers;
  a server's close is echoed, its code and reason kept, waiting receives fail
  with `ENOTCONN` and the delegate hears the close and then the completion, as
  with Apple's; closing with a code waits for the server's answer; a message over
  `maximumMessageSize` (1 MB) closes with 1009 and fails the task with
  `EMSGSIZE`. A stream task reads with a minimum and maximum (`EINVAL` when they
  conflict, `ETIMEDOUT` on its timeout), writes, closes either side with the
  delegate told, upgrades to TLS, and hands its socket over as a stream pair.
  `finch-websocket-test` runs echo servers of its own and matches Apple's run on
  the host and in QEMU.
- 2026-10-27: a pass over the generated comparison's differences. Text-checking
  results are Apple's classes (`NSReplacementCheckingResult` and the other
  substitutions under `NSSubstitutionCheckingResult`, regular-expression results
  under `NSRegularExpressionCheckingResult`) with Apple's descriptions;
  orthographies are `NSSimpleOrthography` for the languages in Apple's table and
  `NSComplexOrthography` otherwise, described as "{Latn->en and fr, plus Cyrl}";
  presentation intents indent as Apple's (list items and block quotes one deeper,
  headers, lists and code blocks as deep as what encloses them); progress without
  a total describes itself as nothing; collection differences count their changes.
  Scripting key-value coding calls only the class's own accessors
  (`valueIn<Key>WithName:`, `insertIn<Key>:`) and raises Apple's messages without
  them, and the old unbound-key handlers raise the old messages. Index-set
  insertion and replacement check bounds before counts, as Apple's do; XML child
  removal ignores indexes past the end; attributes, namespaces and processing
  instructions are `NSXMLNamedNode`; pointer functions are
  `NSConcretePointerFunctions`; `NSValue` rejects the type encodings Apple's does
  and keeps the encoding as given; NOT predicates with several subpredicates read as
  Apple's; date-components formatting truncates seconds; calendar differences fill
  the week-based units; `timeZoneWithName:data:` goes by the name. Scripting gets
  the whose clauses (`NSSpecifierTest`, `NSLogicalTest`, `NSWhoseSpecifier`, with the
  execution context a test evaluates against), `NSPositionalSpecifier`, and
  Apple's descriptions for every object specifier. NSURLSession lists and cancels
  its tasks (`getAllTasksWithCompletionHandler:` gives those ever resumed, as
  Apple's does), suspends them, and makes upload tasks from files, body streams and
  resume data. `finch-foundation-edges-test` (401 lines) matches Apple's; the
  generated comparison went from 3689 to 3758 verified items (90.1%).
- 2026-10-27: more of the classes Apple's Foundation exports, as Apple's behave
  (`NSLegacyClasses.m`, `NSURLConnection.m`): `NSKeyValueSharedObservers` and its
  snapshots (observers gathered for a class and set on each instance, exactly that
  class, replacing the last set, without the initial notification);
  `NSSimpleCString` and `NSConstantString` (bytes read as Mac OS Roman, the bytes
  given back as they are); `NSURLDownload` over a download task, telling its delegate
  in Apple's order on the run loop it was made on and naming a taken destination
  "notes-1.txt"; `NSURLHandle`, abstract, with `NSFileURLHandle` registered for
  file: URLs; `NSFileProviderService`; and `NSSpellServer`. The delegate protocols
  Apple's Foundation carries at run time are in Finch's image too.
  `NSRequestConcreteImplementation` raises Apple's other message when sent to the
  abstract class itself. `finch-foundation-edges-test` (477 lines) matches Apple's; the generated comparison went from 3758 to 3811 verified items (91.2%).
- 2026-10-27: `fractionCompleted` is Apple's exact ratio over the progress tree (whole
  numbers, divided once, which decides the last bit), and a progress's parent must be
  the current progress; a string compared with itself is the same whatever the range;
  ordered-set index checks come in Apple's order; a plain-initialized presentation intent
  is a paragraph; the linguistic tagger and shared-observer snapshots behave and describe
  themselves as Apple's; http URLs get `NSHTTPURLHandle`. The generated comparison went
  from 3811 to 3829 verified items (91.6%); `finch-foundation-edges-test` is 494 lines.
- 2026-12-26: Swift predicates' archiving and conversion (above). `NSPredicate` compares
  strings as Apple's under every mix of options: `[c]` and `[d]` fold the width too,
  `[n]` folds nothing, `[l]` orders by the locale, equality without options is by code
  unit, and `MATCHES` and `LIKE` read both sides in compatibility form. Reserved words in key
  paths are written `#word`. Apple's parser refuses some reserved words as plain keys
  (`a.union == 1`) and reads `a.first` as a subscript word; Finch's takes them as keys.
  `[c]` finding "①" in "1" is not matched. `finch-predicate-options-test`, `finch-swift-predicate-test`.
- 2026-12-26: the rest of the Swift overlay: the typed notification messages of every class
  (`MainActorMessage` and `AsyncMessage`, both ways between a message and its notification),
  `String.LocalizationValue`'s arguments and options, `Morphology`'s coding, byte-count styles,
  units for a locale and usage (from ICU's unit preferences), `URLResource`, the collections'
  and coders' refined members, and `FileHandle`'s throwing calls with Apple's errors. Known
  differences: nothing is inflected (Finch has no inflection engine), and
  `AttributedString(localized:)` leaves out the attributes of an attributed argument.
  `finch-swift-messages-test`, `finch-swift-values-test`, `finch-swift-text-test`,
  `finch-foundation-values-test`.
- 2026-12-26: the old Objective-C methods the headers still declare (`NSOldMethods.m`): the
  C-string family in the default C encoding (MacRoman), files read by their byte-order mark or
  that encoding, `NSFileManager`'s and `NSURL`'s calls without errors, the run loop's ordered
  performs (an observer before the timers, which does not wake a waiting loop), scripting's
  property calls. A formatter made with a `%` format is the 10.0 one, and reads dates in words
  ("next Tuesday at 3:15 pm", `NSStringMore.m`) if asked. Attributed formats are filled in
  conversion by conversion, so each value has its own attributes. Differences: a number
  formatter with 10.0 behaviour works as a 10.4 one; Apple's logs for deprecated calls are not
  written; Apple raises for resource data of a URL whose scheme it doesn't know, Finch has none.
  `finch-foundation-old-test`.
- 2026-12-27: private parts apps import (`NSSecurityScope.m`). `NSSecurityScopedURLWrapper`
  carries a file URL with a sandbox extension's token; the decoded URL has the token attached,
  and `startAccessingSecurityScopedResource` consumes it. (Apple's also finds a token attached
  to another URL of the same file; Finch's belongs to the URL.) `NSURLFileTypeMappings` knows
  the web's common types only. `NSExtension` finds no extensions, as Finch neither registers
  nor starts them; activation rules written as predicates are evaluated, dictionaries are
  not. `NSExtensionMain` refuses its host's connections. `finch-foundation-private-test`.
- 2026-12-28: a data task can become a download (`NSURLSessionResponseBecomeDownload`): another task with its number,
  told of as on macOS, whose file gets the body from there on, also one from the cache. Resume data is now a keyed
  archive with macOS's keys, which WebKit reads and changes; the older form is still taken. `urlsession-become-test`.
  `NSURLSessionResponseBecomeStream` is still missing.
- 2026-12-28: a file's tags and label (`NSURLTagNamesKey`, `NSURLLabelNumberKey`, `NSURLLocalizedLabelKey`,
  `NSURLLabelColorKey`) are read and set as macOS keeps them: the names in the item's
  `com.apple.metadata:_kMDItemUserTags`, the label's number in its Finder information. `finch-uti-test`.
- 2026-12-28: volumes (`NSVolumes.m`), measured against Apple's with a disk image. What is on another volume is thrown into
  its `.Trashes/UID`, which `URLForDirectory:NSTrashDirectory` also gives; one that someone else prepared isn't
  used. `unmountVolumeAtURL:` asks DiskArbitration, with macOS's errors (busy names the process that holds
  it), ejects if told to, and no longer forces. A volume says whether it's ejectable, removable and internal. Unlike
  macOS's, a name that is taken in the Trash gets " 2", not the time. `files-desktop-test`.
