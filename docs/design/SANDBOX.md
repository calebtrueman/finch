# Finch's sandbox library

The library sends checks and access requests to the kernel's Sandbox policy.
It does not replace that policy. Profile compilation still uses
`/usr/lib/libsandbox.1.dylib` when that compiler is available.

The exported names, request numbers and field positions were checked against
Sandbox-2680.100.174 from the local macOS 26.4.1 test disk. The build exports the
same 166 names with the same install name, version and System umbrella.
No Apple library code is included in Finch's sources.

## File trust

`rootless_check_trusted`, its file-handle form and its storage-class form first
check SIP and the sealed root volume. For other files, they send a
`file-write-data` check for PID 1 to Sandbox. The request is 160 bytes long;
the storage-class pointer sits at byte 56. A failed kernel call returns -1.
The trust answer is zero only when the kernel's result is exactly 1.

The root-volume check reads mount flags and volume capabilities, then the
extended file flags. A synthetic directory does not inherit the sealed
volume's trust. Like Apple's library, a sealed root volume without the
extended-flags query uses the older volume-only answer.

Protected-volume queries use calls 259 and 260. Directory creation uses
call 261 before setting the file flags. It opens the parent first, avoids
following links to the child, and checks the child's device, file number
and flags again after protection. On failure it removes only a directory
created by that call and keeps the original error.

Removing a storage class asks the kernel for permission with call 263,
clears the relevant flags from children before their parent, and finishes
with call 262. The walk stays on one filesystem and does not follow links.

`_amkrtemp` reads and caches the kernel's sandbox sentinel, then returns a
candidate name. It does not create the file; callers retain that job.

## System call and network rules

Measured on macOS 26.4 with rules that deny everything of a kind, and followed by the kernel policy
(`kernel/sandbox/finch_sandbox.c`):

- A `syscall-unix` rule doesn't refuse a call while an operation of the call's own could allow something:
  `connect` goes by `network-outbound`, `open` by `file-read-data` and `file-write-create`, and so on. The
  operation then decides. Where every such operation is denied outright, the number counts. WebKit's
  profiles deny every call they don't list, and don't list these. A few calls, such as `getpid` and `kill`,
  are never refused by number; `poll`, `select` and `getsockopt` are whenever a rule denies them. The
  table is in the source. WebKit's network profile lists `select` and not `poll`, so Finch's URL loading
  waits with `select` (`userland/Foundation/FinchSocketWait.h`; `socket-wait-test` compares the two).
- `system-socket` isn't asked for IPv4, IPv6 and UNIX sockets. What they connect, send or bind to is, and
  so is a number rule on `socket`, as above.
- A datagram sent with an address is `network-outbound`, as a connect is.
- `file-ioctl` isn't asked about reading a terminal's settings or size, or how much there is to read, and an
  `ioctl` on a socket or pipe has no operation.
- An extension for an IOKit class opens user clients and services of that class. A sandboxed program can issue
  one only for a class it may open itself; macOS asks for `iokit-issue-extension` alone.
- `(remote tcp "*:443")`, `(local udp)` and the like match a socket's family, type and address. The local
  address is the one the socket is bound to. The host is `*` or `localhost`: 127.0.0.1, ::1, and the
  unspecified 0.0.0.0 and `::`. As on macOS, `::ffff:127.0.0.1` isn't `localhost`, so a rule that denies
  only `localhost` doesn't stop it. `unix-socket` never matches yet.
- A UNIX socket is judged by the real path of its file: a rule that names a link, or `/tmp` for
  `/private/tmp`, allows nothing. One that isn't there is `ENOENT` whatever the rules. Making one
  by `bind` needs `file-write-create` as well as `network-bind`.

macOS leaves some more calls alone, which Finch still refuses where a profile denies them, since its policy has
no check that covers them: System V IPC, `clonefileat`, `revoke`, `searchfs`, `fsctl`,
`mount`, `setpriority`, `sem_open` and a few others the source lists.

On macOS this filter works in `(version 1)` profiles too; in Finch only in `(version 2)` ones.

`make -C userland/libsandbox compare` compares the network rules, on the loopback interface, and the
profiles of the build Mac. `sandbox-profile-test` checks the kernel's part in the VM.

## Deliberately unsupported

These nine exports have no caller in the stock boot image and return an
unsupported error rather than claiming to protect a file:

- `rootless_apply`, `rootless_apply_relative`, `rootless_apply_internal`
- `rootless_manifest_parse`, `rootless_manifest_free`, `rootless_preflight`
- `rootless_convert_to_datavault`
- `gpu_bundle_find_trusted`, `gpu_bundle_is_path_trusted`

Pointer results are null, integer results are -1, and preflight returns false.
The manifest free function accepts null; a non-null argument sets ENOTSUP.
The earlier sandbox client also retains its stated unsupported cases.

## Checks

Run `make -C userland/libsystem/sandbox check`.

The host comparison currently checks 389 results: constants, buffer layout,
length limits, sandbox queries, trust checks, bad paths and file handles,
temporary names, and protected-directory failures and cleanup. Directory
checks use a fresh test folder and remove it afterward. They do not alter
the host's sandbox or SIP settings.

The separate request test checks 1,060 conditions with supplied kernel
answers. It covers SIP on and off, sealed and synthetic paths, failed
attribute reads, trust answers other than 0 and 1, and failed kernel calls.
This covers branches that one host's SIP settings cannot exercise.

The rebuilt Finch image also reached its shell in QEMU with this library and
the added dispatch queue-thread function. `finch-images` listed the loaded
libraries, and Foundation's `plutil` checked the notifyd property list.
This does not test successful protection changes by an entitled process.
