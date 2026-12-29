# CoreServices

Finch builds CoreServices with Apple's framework paths and public C and
Objective-C names. `userland/CoreServices/build.sh` builds its child frameworks
and umbrella. Build Foundation and UniformTypeIdentifiers first.

The code is Finch's own, under MIT OR Apache-2.0. It uses Apple's public SDK
headers and tests the answers against macOS. It does not copy Apple's closed
frameworks into the image.

## What works

- LaunchServices registers app bundles and reads their document types and URL
  schemes. It finds apps and handlers, launches local apps and sends them what to
  open. Its type functions use Finch's UniformTypeIdentifiers database.
- Apple event descriptors hold values, lists and records. They support copying,
  coercion and flattening, in the byte format macOS uses. Events go to handlers in
  this process and in others (below). Foundation owns
  `NSAppleEventDescriptor`, `NSAppleEventManager` and `NSUserActivity`, as Apple
  does. LaunchServices re-exports the activity symbols that Apple exposes there.
- `com.apple.finder`, or an app named Finder, is the file viewer: the one the `NSFileViewer` default names, or Finch's Files.
  The app chosen for one item (its `com.apple.LaunchServices.OpenWith` attribute, as on macOS) comes before the one
  chosen for its type (`LSHandlers`), which is read again each time as another app may have changed it.
- CarbonCore covers the filesystem, resource and type helpers in the comparison
  test. Metadata comes from the files themselves. The other child frameworks supply
  the tested file-event, shared-list and operating-system helpers.

## Current limits

User activities keep local state; they do not reach Handoff, Spotlight or Siri. Metadata queries go through the
files themselves, as there is no index ("Metadata queries" below). DictionaryServices finds no term, as
Finch has no dictionaries. Keychain Core (41 functions, the keychain before Security's) is left out.
Some private CoreServices helpers remain.

## Metadata queries

`MDQuery.h` is whole (`Metadata/MDQuery.m`; `MDQueryGetSortOptionFlagsForAttribute` is left out, as Apple declares it but
doesn't export it). macOS asks Spotlight's index. Finch has none yet: a query walks its scopes on a queue of its own and
tests each file, so its time grows with the number of files. `coreservices-query-test` compares the query language, what is
found in the system's apps, sorting, value lists and notifications with Apple's; `coreservices-query-files-test` is Finch's alone, as
Spotlight doesn't index temporary folders.

- **What a file says** (`kMDItemTextContent`, `Metadata/MDText.m`) is read when a query asks: text of every kind, HTML and XML
  without their tags, RTF, RTFD, Word, OpenDocument and web archives through UIFoundation, PDFs through PDFKit. The
  first 8 MB of a text and documents of up to 64 MB are read; what is only in the cloud isn't. Words are matched whole,
  as in the index, unless a `*` says otherwise. An expression's cheaper side is tried first.
- **Not found**, as in Spotlight: hidden files, what is inside packages, folders with a `.metadata_never_index`, and a scope's own
  folder.
- **Different from macOS:** a `*` in the middle or alone matches in every place; Apple's index misses some of these for the system's
  apps. A caller's own result objects are made when asked for, as the header says, and not all at once. Relevance is
  Finch's own measure, from 0 to 1. The system's apps have the dates and owners that Apple's index leaves out.
- **Live queries** hear through FSEvents (docs/design/SERVICES.md, "What changes in the file system") of what comes, changes
  and goes anywhere below their scopes, and look at that alone. Where events were lost they look through the folder again.
- **Open:** an index, and a service that keeps it. Text in spreadsheets, presentations and pictures; titles, authors and
  what else importers give (MDImporter). `NSMetadataQuery` still tests its predicate itself, without texts or live updates.

## Apple events between processes

A process that installs a handler, or asks for `AEGetRegisteredMachPort`, has a
Mach port for events. `finch-appleeventsd` (`userland/appleeventsd`), one root
LaunchDaemon with the service `org.finch.appleeventsd`, gives a sender the right to
another process's port. The events do not go through it. `AESendMessage`
(`AE/AETransport.c`) sends the flattened event as one Mach message with a send-once
right for the reply; if the receiver dies, the kernel reports it on that right and
the sender gets `connectionInvalid`.

- **Addresses:** process serial number, process ID, bundle identifier, application
  URL and Mach port. A PSN is `{1, pid}`, as in HIServices.
- **Who sent it:** the sender attributes (process ID, user and group IDs, audit
  token) come from the message's audit trailer. What a sender writes in them is
  replaced.
- **Who may send:** a process of the same user, or root. A sandboxed app also needs
  the receiver's code-signing identifier in its
  `com.apple.security.scripting-targets` or
  `com.apple.security.temporary-exception.apple-events` entitlement; otherwise it
  gets `errAEEventNotPermitted`. The access groups of `scripting-targets` are not
  checked.
- **Consent:** Finch has no prompt and no record of what a user allowed.
  `AEDeterminePermissionToAutomateTarget` returns what a send would be allowed:
  `noErr`, `errAEEventNotPermitted`, or `procNotFound` if the target handles no
  events.
- **Dispatch:** events are handled on the main run loop. While the main thread is in
  `ReceiveNextEvent` and would take `kEventAppleEvent`, they go to the Carbon event
  queue instead, and `AEProcessEvent` handles them.
- **Suspending:** AE keeps a suspended event until it is resumed. HIToolbox's calls
  and `NSAppleEventManager`'s are both over it.

Launch Services (`LSOpen.m`) and `NSWorkspace` start an app suspended, ask the
daemon to hold a port for it, send `oapp`, `odoc`, `pdoc` or `GURL` there, and let
it run. The app finds the events waiting when it checks in. A running app gets
`rapp`, `odoc`, `pdoc` or `GURL`; a file's sandbox extensions go in the event.
AppKit (`FinchAppleEvents.m`) handles them and calls the delegate, between
`applicationWillFinishLaunching:` and `applicationDidFinishLaunching:` at launch.
`NSRunningApplication`'s `terminate` sends `quit`; it falls back to `SIGTERM` for
a process that handles no events. If the daemon cannot be reached, files go on a
new app's command line, as before.

Differences from macOS, and what is missing:

- A plain CoreFoundation tool's events are handled by its main run loop. macOS's
  are not unless HIToolbox is loaded.
- `AESend`'s idle and filter procedures are not called. Events do not go to
  other Macs; `AERemoteProcessResolver` finds nobody, as macOS 26's.
- Restarting `finch-appleeventsd` loses the registrations of running processes.
- A sandboxed app cannot open other apps, because Launch Services runs inside the
  caller.
- `NSWorkspaceOpenConfiguration`'s `appleEvent` is not sent. An app that Launch
  Services starts still comes to the front when the opener asked it not to.
- AppleScript's `tell application` can activate, quit, open and open a location.
  Other commands are not sent.

`AE/AEBuild.c` has the calls that make descriptors and events from a format
(`AEBuildDesc`, `AEBuildAppleEvent`) and piece by piece (`AEStream`).
`finch-appleevents-build-test` compares what they make, and each mistake's code
and position, with Apple's.

`finch-appleevents-test` compares flattening, suspension and two-process events
with Apple's. `finch-appleevents-finch-test` covers the daemon, the Carbon queue
and app launching against `appleevents-finch-test.expected`, with a daemon under a
private name (`FINCH_APPLEEVENTSD`). `tools/vm/test-appleevents.sh` runs them in the
VM.

The private `LSApplicationWorkspace.openApplicationWithBundleID:` call differs
from Apple's for the test fixture. Apple's returns NO; Finch's local launcher
opens it and returns YES. Run the test with `--private-launch` to exercise this
separately. The public launch calls remain in the normal comparison.

## Checks on 2026-10-09

`finch-coreservices-test` prints 1,366 matching lines after its framework-path
line when run against Apple's and Finch's frameworks. The scratch app needs a
fresh identifier, extension and URL scheme for each comparison. On macOS it must
live under the build folder; LaunchServices ignores this fixture under `/tmp`.
The test needs access to the host's LaunchServices service.

Together with the asset work, the new exports resolve 530 previously missing
imports across 45 bundled apps. There are still 86 missing imports in those
areas. This checks the names apps link to; it does not prove those apps work.

## App imports on 2026-10-15

The rebuilt CoreServices images leave 19 apps missing 107 strong imports across
78 names. The largest groups are private LaunchServices and code-signing helpers,
text-encoding conversion, Metadata queries, and DictionaryServices. The saved
before-scan report did not include direct `CoreServices.framework` imports, so it
does not give a comparable starting count for this framework.

DictionaryServices needs Finch's own dictionaries. The code-signing and LaunchServices helpers need private system
services Finch does not have. The five LaunchServices open-option key strings now
match Apple's in the focused comparison, but that does not supply those services.

## CarbonCore work on 2026-10-17

The CoreServices coverage scan started at 2,721 of 3,740 public API items. It
now finds 3,222, a gain of 501. The 157 items already marked behavior-verified
remain verified. The new CarbonCore code adds file reference, fork, catalog,
volume, range-lock, parameter-block, folder, file-security and HFS string calls.
It also adds collection saving, date and time conversion, Pascal string helpers,
Unicode conversion, character properties, thread and timer helpers, and
pthread-backed Multiprocessing calls. The OSServices additions read local POSIX
users and groups through `CSIdentity`; they report the authority error for
changes because Finch has no writable identity database. A password is the
exception: it is checked, and set by root, through Open Directory.

The host comparison suite covers the new file, folder, collection, text,
time, thread, locale, Multiprocessing, timer and identity behavior against
Apple's frameworks. `FSDetermineIfRefIsEnclosedByFolder` returns Apple's current
`errFSBadFSRef` result on this macOS version. The retired Power Manager calls
return the same zero values as Apple's current implementation. These checks run
on the host; they do not prove that every call works inside the Finch guest.

## The rest of the public headers

`CarbonCore/Collation.c` has the collators, over ICU: texts are compared
without what the options ignore, then as they are. Collation keys compare as
the texts do; their contents are Finch's own. `finch-collation-keys-test`
compares every pair of some forty words in seven ways with Apple's.

SpeechSynthesis.framework, under ApplicationServices, has all of its calls but
no synthesizer: Finch has no speech engine. The voice list is empty, a named
voice is `voiceNotFound`, the default one `noSynthFound`, and so no channel is
ever made; calls on one say `paramErr`, macOS's answer for a channel that
isn't there. `finch-speech-synthesis-test` compares this and the constants
with Apple's without making a sound. What works only with a voice (speaking,
phonemes, dictionaries, properties) is open until there is an engine.

`MDSchema` has the public attributes with macOS's types and names, no
descriptions, and its lists for a type of content follow the groups of Apple's
documentation, not macOS's own lists. `MDLabel` keeps private labels in
`~/Library/Metadata/Labels.plist`, has none from label bundles, and its
notifications stay in the process. A label's expression is read by
`MDExpression.m`, a query's by `MDQuery.m`.

`finch-metadata-query-test` compares with Apple's a query's own state, an empty
search, the schema, and labels where there are none. New labels and a search
among them are in `finch-metadata-query-finch-test`, whose expected output is
written from Apple's documentation and **unconfirmed**.

`CarbonCore/FileOperations.c` copies, moves, trashes and replaces files and
folders: at once, or on a thread with progress told on a run loop. A copy is
made under a name of its own beside its destination, so what it replaces stays
until it is whole. A folder copied into itself is copied once, where macOS
copies the copy too. Progress counts what was copied; macOS's numbers differ by
a few bytes and calls. `CarbonCore/Volumes.c` says what volumes are from the
kernel and mounts, unmounts and ejects local ones through DiskArbitration.
Servers can't be mounted (`errFSOperationNotSupported`), as Finch has no
network file systems, so there is no mount information to give either. APFS
can't be searched by catalog, on macOS or here. `finch-file-operations-test`
compares all but the Trash and the mounting with Apple's;
`finch-file-trash-finch-test` checks the Trash on Finch. Nothing has mounted or
ejected a disk through these calls yet.

SearchKit.framework (`userland/CoreServices/SearchKit`) has the documents,
the indexes, the analysis of texts, the queries, the old search groups and the
summaries. Terms and their numbers, query grammar and scores come out as
macOS's; `finch-searchkit-test` compares some 930 lines. The differences:

- An index is a property list of Finch's own, kept whole in memory and written
  whole by a flush. macOS's index files can't be opened, nor Finch's there.
- Phrases of three words and more have scores of Finch's own, and results come
  in the order of their numbers, where macOS gives them in none.
- An accent that's a character of its own stays in its word; macOS ends the
  word there. Japanese is divided by ICU's dictionary, not macOS's.
- `SKIndexSetMaximumBytesBeforeFlush` is obeyed; macOS ignores it.
- `SKIndexAddDocument` reads plain text and what AppKit's readers do (HTML,
  RTF, Word, OpenDocument). There are no Spotlight importers, so not PDF.
- Which sentences a summary takes is Finch's own ranking: words that the text
  uses often count, a list of common English words doesn't.

**Threads.** The Thread Manager's threads are pthreads of which one runs at a time, until
it yields, stops or ends. The order is macOS's: a round goes through the threads as they
were made and then to the application, a thread asked for with `YieldToThread` takes no
turn, and a round begins again when the thread whose turn it was has gone. Schedulers,
switchers, terminators and critical regions are called and obeyed as there
(`thread-manager-test`). A pool of threads is accepted and makes none in advance.

**The small headers.** `finch-carboncore-small-test` compares some 900 lines: decimals
(`Decimal.c`), debugging components and assertions (`Debugging.c`), collections, queues,
low memory, the Script Manager's variables, locales' names and codes, converting with
fallbacks, the Mac's encodings nearest to others, resource chains, and items' extensions.
What differs, or does nothing:

- `GetMacOSStatusErrorString` has the names of the SDK's headers, generated by
  `tools/constants/error-names.py`. macOS knows 183 more of 2,261, and for about 50 it
  gives other names or another order.
- `MPGetNextCpuID` and `MPGetNextTaskID` end their lists as the header says; macOS 26's
  never end. A debugging component's name is given, which macOS leaves empty.
- `CSDiskSpaceStartRecovery` frees nothing, as Finch has nothing that may be purged: it
  says whether there is room already. The estimate is 0.
- `QueryUnicodeMappings` lists Finch's encodings with Unicode's three forms, not macOS's
  1,536 pairs. `InstallExceptionHandler` and `AddFolderDescriptor` change nothing, there
  or here.
- Never run: `SleepQInstall` on a computer that goes to sleep, and `LaunchApplication`.

**Icons.** LaunchServices has the IconRefs (`LaunchServices/Icons.m`): of a type, an item,
an icon family or two icons on each other. HIServices draws them and makes and reads icon
families (`HIServices/Icons.m`), with IconServices' pictures. `iconref-test` compares both
with macOS; `iconref-finch-test` has what isn't tried on a Mac (registering) and what
differs. ImageIO also reads the older 24-bit pictures in an icon file (`is32`, `il32`,
`ih32`, `it32` with their masks), but not those with a palette or one bit.

- `OverrideIconRef` does what the header says; macOS 26 takes the call and draws the icon
  as before. A composite is its two icons on each other, which macOS places oddly.
- An icon aligned to the top or bottom touches the edge; on macOS it stops 2 of 40 points
  before it.
- `GetIconFamilyData` of an element that's missing is `noIconDataAvailableErr`; macOS makes
  one up. A mask comes back as it was put in, which it doesn't on macOS.
- `HIShapeCreateWithQDRgn` and `HIShapeGetAsQDRgn` are left out: Finch has no QuickDraw
  regions.

**Components.** `CarbonCore/Components.c` is the Component Manager of one process:
components registered as a routine or from the `thng` resources of a bundle, in macOS's
order, with instances, delegation, capturing and versions. `components-test` compares it.
AppleScript and the generic scripting system are registered; macOS also has JavaScript.
`CarbonCore/CoreEndian.c` turns resources' numbers around when the Resource Manager reads
and writes them, as macOS does: with the program's own procedures, and for the types in its
table. Menus, dialogs, controls, windows, cursors, fonts, sounds and terminologies aren't
in it, so these come with the file's order of bytes.

- A component that asks to be told (`cmpWantsRegisterMessage`) is asked whenever a new one
  is first looked for; macOS asks only those that are there at the first search.
- `CaptureComponent` without one of the two gives NULL. The search mask that
  `GetComponentInfo` gives back is 0, where macOS has a number of its own there.
- A component of a resource file inside a bundle opens with that bundle's code; macOS wants
  the bundle itself to be registered.
- Aliases (`thga`) and public resources (`thnr`) aren't read, and no list of public
  resources is made: that takes QuickTime's atom containers.

## The rest of HIServices

**Internet Config** (`HIServices/InternetConfig.m`) finds URLs in a text, keeps shared
preferences and maps files by the end of their name. `internet-config-test` compares what
needs no preferences; those are in `internet-config-finch-test`, in a home folder of its
own. Finch's preferences are in the domain `com.apple.internetconfig` in a form of its
own, so ones that macOS wrote aren't read. The helper of a URL scheme is Launch Services'.
The table of files comes from Uniform Type Identifiers for about 90 common endings and
names no programs; macOS's has 339 with those of its time. A locked preference can't be
changed; macOS ignores what `ICBegin` allowed, and so does Finch.

**Translation Services** (`HIServices/Translation.m`) has macOS's translations: between
encodings of plain text, and from pictures to what ImageIO writes, which are fewer types
in Finch. Text for the old Mac encoding is whole, with "?" for what it lacks; macOS 26
stops at the first character beyond ASCII.

## Web Services Core

`OSServices/WebServices.m` calls methods with XML-RPC and SOAP 1.1 over CFNetwork's HTTP
stream. The documents are macOS's to the byte, with its limits: integers have 32 bits, and
XML-RPC's fractions six digits. `web-services-test` compares them, and calls a server that it
runs on the loopback. Finch is right on purpose where macOS 26 isn't:

- A space beside an entity in a reply stays; macOS drops it (`a &amp; b` is read as `a &b`).
- Characters beyond the BMP are written as one reference, not as two halves of a pair, and
  control characters that XML can't have are left out.
- A fraction of a second in a date is read; macOS takes it for a time zone.
- `WSMethodInvocationCreateFromSerialization` works (macOS makes nothing of its own
  serialization), functions for reading a type are called (macOS never called them in the
  test), and an invocation can be used again (macOS crashes).
- The text of a SOAP fault is escaped, and `Host` has the port when it isn't the usual one.
- After a redirect to another server, `Authorization` and `Cookie` headers aren't sent on.
