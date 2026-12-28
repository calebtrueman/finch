# Finch XPC (libxpc)

**Status:** in use by the whole system. **Owner code:** `userland/libxpc/` (MIT OR Apache-2.0).

## Why

Apple's libxpc is closed, and it's load-bearing. In the macOS 26.4 ramdisk, 111 binaries
import 462 of its 800 exports. Parts of libSystem need it (libsystem_darwin and
libsystem_info won't build without `xpc/private.h`). Every Mac app reaches it through
Foundation (`NSXPCConnection`), and launchd's service model is expressed in it. Finch needs
a libxpc that is **ABI-compatible** with Apple's for the symbols that are actually used.

## Measured surface (ramdisk 25E253)

Most-imported: `xpc_get_type`, `xpc_dictionary_*`, `xpc_release`/`xpc_retain`, `xpc_array_*`,
`xpc_string_*`/`xpc_data_*`, the `_xpc_type_*` and `_xpc_error_*` objects,
`xpc_connection_*` (create_mach_service, set_event_handler, resume, send_message,
send_message_with_reply_sync, cancel), `bootstrap_look_up2`, and `xpc_pipe_*`
(Libinfo ↔ opendirectoryd). Full list: regenerate with the survey in this doc's history,
or `tools/check-exports.sh /usr/lib/system/libxpc.dylib` once ours builds.

## ABI facts (from Apple's binary)

- **XPC objects are Objective-C objects.** Each type is a class `OS_xpc_<type>` under
  `OS_xpc_object` (exported; Foundation subclasses it), which is under libdispatch's
  `OS_object`. **`_xpc_type_<type>` is that class** (same address), and
  `xpc_get_type(o)` is `object_getClass(o)`.
- **Object header** = libdispatch's `_OS_OBJECT_HEADER`: isa, `int ref_cnt`,
  `int xref_cnt`, followed by type fields. Objects are allocated with
  `_os_object_alloc_realized(cls, size)`. `xpc_retain`/`xpc_release` are
  `os_retain`/`os_release`, so ARC in client ObjC/Swift code works.
- **Singletons** (`_xpc_bool_true/false`, `_xpc_error_connection_invalid/interrupted/
  termination_imminent`, …) are statically initialised objects with a global refcount
  (`_OS_OBJECT_GLOBAL_REFCNT`), in `__AUTH_CONST` (isa signed with ptrauth).
- Error keys (`_xpc_error_key_description`, …) are `const char *` data symbols.
- Apple's libxpc depends on libdispatch (objects and `dispatch_mach` channels), libobjc,
  libsystem_*, and upward on libsystem_trace/info/notify/darwin/featureflags.

## Plan

| Step | What | Done when |
|---|---|---|
| X1 ✅ | **Object model + value types**: null, bool, int64, uint64, double, date, data, string, uuid, fd, array, dictionary, error. Create/get/set/apply, copy, equal, hash, `xpc_copy_description`. | Host unit tests pass. Exports match Apple's names for this subset. |
| X2 ✅ | **Wire format**: serialize/deserialize compatible with Apple's (`'CPX@'` message magic), so Finch processes can talk to borrowed Apple daemons and vice versa. | Round-trip tests; decodes captured Apple messages. |
| X3 ✅ | **Transport**: Mach-message connections on `dispatch_mach` channels (libdispatch `mach_private.h`), listeners, replies (sync and async), `xpc_pipe_*`, endpoints, `bootstrap_*`. | Two processes in the VM exchange messages. |
| X4 ✅ | **finch-init as bootstrap server**: owns the bootstrap port, registers Mach services from launchd-format plists (`MachServices`), launches on demand. | A test daemon is looked up and launched by name. |
| X5 ✅ | **Swap into the VM**: replace Apple's libxpc. Then unblock libsystem_darwin and libsystem_info (Finch `xpc/private.h`). | VM boots on Finch libxpc; check-exports clean for imported symbols. |

The X1 work lives in `userland/libxpc/`: C for the object types, plus one `.m` file for the
class definitions, the same way libdispatch's `object.m` does it. It's built with Finch's
own Makefile against the private-header overlay.

## Non-goals (for now)

`NSXPCConnection` itself (that's Foundation, below), sandbox extensions, and the
Apple-account-backed services.

Apple's launchd itself. finch-init is PID 1, and launchd imports private SPI nothing else
in the image uses, so Finch's libxpc doesn't export it yet, and the base image's launchd stops at "Symbol
not found" on a Finch image (`FINCH_INIT=0 tools/vm/run.sh`). As of 26.4 the missing
symbols are: the bundle SPI (`xpc_bundle_*`, `xpc_string_cache_create`,
`xpc_string_create_cached`), `_xpc_dictionary_create_reply_with_port`,
`_xpc_dictionary_extract_mach_send`, `_xpc_pipe_handle_mig`,
`xpc_pipe_create_reply_from_port`, `xpc_receive_mach_msg`,
`xpc_array_copy_mach_send`, `xpc_array_set_mach_send`, `xpc_date_get_value_absolute`,
`xpc_dictionary_apply_f` and `xpc_exit_reason_get_label`.

## Progress log

- **X1 (2026-10-06):** `userland/libxpc` builds as an arm64e `libxpc.dylib`. 39/39 host
  unit tests pass (`make -C userland/libxpc test`). Covers 100 of the 462 libxpc symbols
  the ramdisk imports. Still missing, by area: ~216 `xpc_*` (connections, pipes,
  activities, endpoints), 57 `launch_*` and 30 `vproc_*` (liblaunch, now part of
  libxpc), and 20 `bootstrap_*`.
  - Host tests run next to the system libxpc, so the ObjC runtime warns that the
    `OS_xpc_*` classes are implemented twice. That's expected: every call in the test
    binds to Finch's library.
- **X2 (2026-10-06):** Wire format for every inline value type (`serialize.c`), with
  `xpc_make_serialization` / `xpc_create_from_serialization` at Apple's ABI. Ground truth
  comes from `tools/xpc-capture`, which records Apple's own serializations on a real Mac
  (`userland/libxpc/tests/fixtures/apple-25E253.txt`). Finch decodes all 16 samples and
  re-encodes them byte for byte. The exception is multi-key dictionaries: Apple writes
  them in hash order, so those are compared by meaning, not bytes. The decoder is fuzzed
  (every truncation plus 5,000 random corruptions per sample) and is clean under
  `make asan`. Port-carrying types (fd, Mach rights, endpoints, shmem) come with X3.
- **X3a (2026-10-06):** Mach transport for messages (`message.c`), port-carrying
  values (fd as fileport, Mach send rights, endpoints), and `xpc_pipe`
  (`pipe.c`: create_from_port, simpleroutine, routine, receive, routine_reply), plus
  `xpc_dictionary_create_reply`. `tests/interop-test.c` runs Finch's and Apple's libxpc
  in one process and exchanges real Mach messages both ways, with fds crossing in each
  direction (9/9, also under ASan). Gotcha: Apple's `xpc_pipe_receive` returns `EAGAIN`
  when its wait is interrupted, and callers retry.
  Next: X3b, connections (w00t handshake, listeners, peers, async/sync replies).
- **X3b (2026-10-06):** Connections (`connection.c`): anonymous and Mach-service
  listeners, peers, clients from endpoints and service names, the w00t handshake, one-way
  messages, async and sync replies (send-once reply rights, with dropped requests becoming
  errors instead of hangs), server-to-client messages, death detection (client:
  dead-name on S, giving interrupted+reconnect for named services and invalid for
  endpoints; peer: no-senders on S, giving invalid), audit-token getters, contexts and
  finalizers. `tests/conn-test.c`: Finch↔Finch (incl. 200 concurrent requests and fds
  over a connection), an **Apple client → Finch listener**, and a **Finch client →
  Apple listener**. 9/9, clean under ASan/UBSan. `bootstrap_*` are placeholders until X4.
  Coverage: 144/462 imported symbols. Top missing: `bootstrap_look_up2`,
  `os_transaction_create`, `xpc_connection_activate`, `xpc_create_from_plist`.
- **X5 (2026-10-06): the VM runs on Finch's libxpc.** On macOS 26, libobjc links
  libswiftCore, which brings Foundation, CoreFoundation and about 170 other libraries
  into every process. The real requirement is therefore the *transitive* import closure:
  290 libxpc symbols, not the 119 that libSystem's own libraries import. `plist.c`
  (`xpc_create_from_plist`, 341/341 files identical to Apple's, fuzzed), `runtime.c`
  (libSystem initializer and atfork hooks, csops entitlements, bundles, pipe-by-name) and
  `compat.c` (sessions and listeners over connections, rich errors, entitlement-based
  peer requirements, transactions, shmem, pointers, send-once rights, reply helpers,
  `_availability_version_check`) now cover all 290. The deliberate gaps are marked
  `FINCH-NOT-YET` and fail safe: activities never fire, event streams are silent,
  launchd job routines return `ENOTSUP`, and code-signing requirements never match.
  Boot result: finch-init (PID 1), rc and zsh run with `/usr/lib/system/libxpc.dylib`
  checksum-identical to the build. The one boot bug: libnotify calls
  `xpc_copy_entitlement_for_token(key, NULL)`, where NULL means "self".
  Next: X4, finch-init as bootstrap server, after which `bootstrap_look_up` becomes real
  (user lookups via opendirectoryd depend on it).
- **X4 (2026-10-06): finch-init is the bootstrap server.** `userland/finch-init/bootstrapd.c`
  (a registry thread in PID 1) answers launchd's check_in and look_up routines
  (XPC-protocol.md, "Bootstrap"), and Finch libxpc's `bootstrap_*` now speak that protocol.
  The rules: check-in creates a service and moves the receive right to the caller; a live
  name can't be taken over; a name is released when its owner dies. Host tests:
  `tests/bootstrap-test.c` (24/24, clean under ASan/UBSan) runs the real server against the
  real client, including XPC connections and sessions resolved through it. VM:
  `finch-xpc-service-test` spawns a listener process and talks to it with a connection and
  a session, then checks that the name is released when the listener exits. All of that
  passes on Finch. Bug found on the way: libxpc must initialise `bootstrap_port` itself
  (at startup and after fork). Apple's libxpc had been masking this in the host tests.
  FINCH-NOT-YET: declared services (MachServices from launchd plists, which reserve a
  name and launch the job on demand), ownership policy, per-user domains.
  Next: libsystem_darwin and libsystem_info on Finch libxpc, then service supervision in
  finch-init.
- **libsystem_info and libsystem_darwin (2026-10-06): built by Finch, on Finch libxpc.**
  Finch's `xpc/private.h` (`userland/sdk/include`) declares the libxpc SPI these
  components compile against. Other unpublished headers are reconstructed from first-hand
  sources:
  - `opendirectory/odipc.h`: OD service names and RPC keys, taken from `launchctl` and the
    strings in macOS 26.4's libsystem_info.
  - `bootstrap_priv.h`: flags from launchd-842.
  - `dns_sd_private.h`: one symbol that libsystem_dnssd exports.
  - `dnsinfo.h`: copied from configd-1405.100.8, now pinned.
  - `os/transaction_private.h`.

  Libinfo builds without the closed Darwin Directory module. libdarwin's dead APFS
  fast path is compiled out (`userland/patches/Libc/0002`). Exports match Apple's: 431/431
  for libsystem_info and 75/75 for libsystem_darwin. In the VM, `id` and `whoami`
  resolve through Finch's libsystem_info using /etc files.
  Measured: a fresh process takes about 2 s to start in the emulator, because there's
  no dyld shared cache and each process maps about 170 dylibs one by one. A Finch shared
  cache is worth doing before services start launching on demand.
- **Caller identity (2026-10-11):** received requests and replies keep their own
  kernel-provided audit token. Reading a held request no longer returns the
  identity of a later message or disconnect notice. The connection test keeps
  a request after the client disconnects and checks its original PID and UID;
  both checks failed before this fix and passed afterward. Privileged services
  must check the request's token when deciding whether to allow a change.
- **NSXPC fixes (2026-10-09):** `xpc_connection_set_target_queue` no longer crashes
  (connection queues were made with `dispatch_queue_create_with_target`, whose target
  can't change); a client takes the server's audit token from each reply and a peer
  the client's from the handshake, so pids and uids are known as soon as Apple's are;
  canceling a client drops its dead-name request, and a dead-name notification for a
  name already gone no longer deallocates it (a Mach port guard exception when client
  and listener share a task).

- **XPC services (2026-12-27):** services in frameworks, several instances of one,
  bootstrap dictionaries, real transactions and idle exit. See "XPC services".

## XPC services

A bundle `NAME.xpc`, started for a client by finch-init (`userland/finch-init/services.c`)
when `xpc_connection_create(NAME)` or `NSXPCConnection initWithServiceName:` asks libxpc
(`userland/libxpc/service.c`) for it. `userland/tests/xpc-multi-test.c` describes the
behaviour, and prints the same on macOS and on Finch.

### Finding one

libxpc looks for `XPCServices/NAME.xpc` in the app's own `Contents`, in every framework or
bundle dyld has loaded (`Versions/X/XPCServices`; a sub-framework counts once it's loaded
itself), and in what `xpc_add_bundle` named. As on macOS, a framework that isn't loaded
doesn't count, and a name that isn't found is not looked up as a Mach service: the
connection gets `XPC_ERROR_CONNECTION_INVALID`, with the reason "Connection init failed at
lookup with error 3 - No such process".

finch-init doesn't trust that answer. It resolves the path itself and starts the service only
if the bundle is

- in `/System/Library`, or
- inside the client's own outermost `.app`, or
- beside code the client has loaded, outside any other app. This one is not for sandboxed or
  set-user-ID clients.

The bundle's `CFBundleIdentifier` must be the name asked for. A sandboxed client also needs
`mach-lookup` for the `xpc-service-name` (`application.sb` allows every name, and the rules
above decide), and must not be able to write to the bundle. A missing path and a forbidden
one get the same answer. A service runs as the client's effective user, never another one.

The service's port is private: no look-up by name finds it, so one client can't reach
another's service. finch-init hands the port only to the client it started it for.

### Instances

| Asked for | Process |
|---|---|
| nothing | One per client process and service |
| `xpc_connection_set_instance(uuid)` | One per client, service and UUID. The bundle must have `XPCService` `_MultipleInstances`, else the connection is invalid with error 137 |
| `xpc_connection_set_oneshot_instance(uuid)` | The same, and it isn't started again behind the connection's back: when it dies the connection is invalid, not interrupted |

`ServiceType` `Application` (the default) is per client. `User` is one per user, shared by
the user's processes; only an unsandboxed one may signal it. `System`, which would run as
root, isn't supported and isn't found. Finch has no audit sessions, so
`JoinExistingSession` is accepted and changes nothing.

`xpc_connection_set_bootstrap(dictionary)` gives a new instance a dictionary that it reads
with `xpc_copy_bootstrap()`, which may hold data and up to 4 descriptors or send rights.
WebKit passes its processes' settings that way. Foundation and CoreFoundation pass the
client's languages (`_NSBundleEntry`, `MainBundleLanguages`), which a service with
`CFBundleFollowParentLocalization` uses as its own.

### Ending

- A service with no connections and no transactions exits by itself after 30 s, a one-shot
  one after 2 s.
- When its client exits or execs, finch-init sends SIGTERM, then SIGKILL 5 s later.
- SIGTERM gives the peers `XPC_ERROR_TERMINATION_IMMINENT`; the process then exits once its
  transactions (`os_transaction_create`, `xpc_transaction_begin`, a message being handled)
  are done. `xpc_connection_kill` sends the service a signal through finch-init.
- A service that dies interrupts its connections, and the next message starts it again.
- finch-init forgets a stopped service 15 s later, or with its client. The limits are 256
  services per client and 512 per user, and 128 passed descriptors per user.

`launchctl print pid/PID` lists a process's services.

### Different from macOS

- `xpc_add_bundle` only works for bundles the rules above allow. macOS takes any path.
- The environment is `LANG`, `PATH`, `SHELL`, `TMPDIR`, the client's `__XPC_*` variables
  (without the prefix, never `DYLD_*`) and a few of Finch's. A sandboxed client passes only
  `LANG` and the text encoding.
- macOS keeps an idle service for longer (none ended within 20 s) and leaves a clean one
  running after a SIGTERM sent with `xpc_connection_kill`. Finch's exits.
- The reason text on a one-shot connection whose process died isn't Apple's.
- `xpc_connection_set_bootstrap` after resuming only counts for the next start.
- Missing: `xpc_connection_get_peer_instance`, and audit sessions.

## NSXPC (Foundation)

`NSXPCConnection`, `NSXPCListener`, `NSXPCInterface`, `NSXPCListenerEndpoint` and
`NSXPCCoder` (`NSXPCEncoder`, `NSXPCDecoder`) are in Finch's Foundation
(`userland/Foundation/NSXPCConnection.m`), over this libxpc. Apple's NSXPC wire format
is private and Finch only talks NSXPC to its own processes, so the format below is
Finch's own. Everything else (API, queues, ordering, errors, descriptions) follows
Apple's, as measured on the host with `finch-nsxpc-test`.

### Messages

Every NSXPC message is an xpc dictionary:

| Key | Type | Meaning |
|---|---|---|
| `nsxpc` | uint64 | `1`: an NSXPC message (anything else is logged and dropped) |
| `sel` | string | the selector |
| `proxy` | uint64 | the object it's for: `1` is the receiver's `exportedObject`; higher numbers are objects the receiver passed as proxies |
| `args` | array | one value per argument, the reply block's slot holding null |
| `reply` | bool | the sender waits for a reply (the method has a reply block and it wasn't nil) |

A message with a reply block is sent with `xpc_connection_send_message_with_reply`
(or `_sync` from a synchronous proxy); the reply, made with
`xpc_dictionary_create_reply`, is `{nsxpc: 1, args: [...]}` with the reply block's
arguments. A proxy given back is `{nsxpc: 1, release: N, count: K}`.

Arguments are encoded by the type the protocol's **extended** method encoding gives
them (`_protocol_getMethodTypeEncoding`, so both sides need the protocol compiled in):
signed integers as int64, unsigned ones as uint64, `BOOL`/`bool` as bool, `float` and
`double` as double, structs, unions and arrays as data (their bytes: Finch↔Finch is
always arm64), `char *`, `SEL` and `Class` as strings, pointers refused. An object
argument is, in order of precedence: a proxy if the interface has an interface for it
(`setInterface:…`), the xpc object itself if it has an XPC type (`setXPCType:…`, or is
declared `xpc_object_t`), otherwise its object tree (below), checked on receipt against
the argument's classes (`setClasses:…`, or the defaults: the declared class; the
property-list classes for `id` and collections).

### Object trees (NSXPCCoder)

| Object | Tree |
|---|---|
| nil | null |
| NSString | string |
| NSNumber | bool (CFBoolean), int64, uint64 (above INT64_MAX), double |
| NSData | data |
| NSArray | array of trees |
| NSDictionary | `{$class: "NSDictionary", keys: [...], values: [...]}` |
| NSSet, NSOrderedSet | `{$class: "NSSet" or "NSOrderedSet", objects: [...]}` |
| NSDate | `{$class: "NSDate", time: double}` (since the reference date) |
| NSNull | `{$class: "NSNull"}` |
| an xpc object | `{$class: "$xpc", value: <it>}` (`encodeXPCObject:forKey:`) |
| a proxy | `{$class: "$proxy", number: uint64}` |
| anything else | `{$class: "<classForCoder>", <its keys>...}`, filled by its `-encodeWithCoder:` (unkeyed values go under `$0`, `$1`, …) |

Only NSSecureCoding classes are encoded. The decoder raises (`NSInvalidUnarchiveOperationException`)
for a class that isn't allowed (a subclass of an allowed class is allowed, as with
NSKeyedUnarchiver), and the receiver then logs, drops the message and invalidates the
connection, as Apple's does. Object identity isn't kept (no shared references or
cycles), as in Apple's NSXPCCoder.

### Behaviour

- Each connection has a private serial queue (`com.apple.NSXPCConnection.user.<name>`,
  `….user.endpoint`, `….user.anonymous.<pid>` for peers). Events, exported methods,
  reply blocks, error handlers and the interruption and invalidation handlers run there,
  in order; `+currentConnection` is set while exported methods and reply blocks run.
  Synchronous proxies run the reply block (or the error handler) on the calling thread
  before returning.
- Reply blocks: the receiver gets a heap block whose invoke function is
  `_objc_msgForward`, with a class (a subclass of `__NSMallocBlock__`) that answers
  `-methodSignatureForSelector:` with the reply block's signature, so CoreFoundation's
  forwarding hands its call to `-forwardInvocation:` as an NSInvocation, which becomes
  the reply. It can be called later and from any thread; a second call is logged and
  ignored; if it's never called, the request's reply right dies with it and the sender
  sees an error.
- Errors (NSCocoaErrorDomain, `NSDebugDescription` as Apple's): 4097
  (`NSXPCConnectionInterrupted`, "connection to service named X") for replies pending
  when the service dies; 4099 (`NSXPCConnectionInvalid`, "The connection to service
  with pid N named X was invalidated from this process.", or "… was invalidated:
  Connection init failed at lookup with error 3 - No such process." when the name
  doesn't exist); 4101 for a reply that can't be decoded. Messages sent after
  invalidation fail at once (only those with a reply block report it). After
  invalidation both handlers are released.
- A connection to a Mach service looks it up when it's first resumed and is invalidated if
  that fails (Finch's libxpc would otherwise drop the messages silently). For an XPC
  service libxpc does this itself.
- `+[NSXPCListener serviceListener]` `-resume` calls `xpc_main`, which follows the bundle's
  `RunLoopType`.
- Apple's private `_setUUID:`, `_setBootstrapObject:forKey:`, `_setLanguages:` and
  `_killConnection:` work on XPC services' instances.

### Not yet

- Methods returning `NSProgress *` (Apple's progress reporting across the connection),
  `remoteObjectProxyWithTimeout:` timeouts, code-signing requirements (libxpc fails them
  closed), and passing a proxy back to the side that exported it (it becomes a proxy
  of a proxy).
- On a peer that refuses or drops a connection, Apple's endpoint clients see an
  interruption and reconnect; Finch's libxpc invalidates endpoint connections instead.
