# WebKit

WebKit is the framework that blocks the most apps ([APPS.md](../APPS.md)). Apple publishes
its source, so Finch builds Apple's: JavaScriptCore first, which is done, then WebCore and
WebKit, which are not. There is no `WebKit.framework` in the image until it can load a page:
an app that needs it still fails to launch, with dyld naming the missing library.

## The source

`userland/projects.txt` pins tag `WebKit-7624.1.16.11.4` of Apple's
`apple-oss-distributions/WebKit`, commit `badd14b6a3837bc404f0391ac2e7fc5ece552b81`. It is
the tag Apple's own manifest for macOS 26.4 names, and what the framework of macOS 26.4.1
says it is (bundle version 21624.1.16.11.4, library version 624.1.16).

The whole tree is large, mostly tests, so `tools/fetch-src.sh` makes a sparse checkout
without other history: `userland/oss/WebKit.sparse` lists the folders. JavaScriptCore needs
about 120 MB on disk.

## JavaScriptCore

`userland/JavaScriptCore/build.sh` builds bmalloc, libpas, WTF, JavaScriptCore and the `jsc`
tool with WebKit's own Xcode projects, for arm64e, unpatched. As in Apple's framework, WTF
and bmalloc are inside JavaScriptCore, and ICU is the system's libicucore. It takes about
five minutes with four compilers and leaves a 28 MB library.

The projects' `Production` configuration is used, with Xcode's public SDK, because `Release`
includes a file Apple doesn't publish. `Production` looks for the products of earlier
projects in Apple's internal SDK, so the script points those settings at the build folder.
Two more differences from Apple's build:

- No link-time optimisation, which takes several GB of memory.
- No link to BrowserEngineCore, which the public source never calls.

### What matches Apple's

- Exports: 5,668 of Apple's 5,669 symbol list. Apple's has three that only its internal
  build compiles (`WTF::applicationAuditToken`, `WTF::setApplicationAuditToken` and one of the
  disassembler's); Finch's has one extra (`WTF::Thread::s_key`).
- `finch-javascriptcore-test` (598 lines) and `finch-javascriptcore-swift-test` (24) print the
  same on Apple's framework and on Finch's over Finch's Foundation, CoreFoundation, Security
  and ICU: evaluation, exceptions, conversions both ways, JSExport, blocks, promises, typed
  arrays, garbage collection with JSManagedValue, source URLs, WebAssembly, 16 threads and
  the C API's classes. They print the same with the JIT off (`JSC_useJIT=0`).

The tests found faults in Finch's own frameworks, now fixed: `-[NSInvocation invoke]` didn't
call a block when the signature was a block's, which every block given to JavaScript needs,
and NSNumber compared NaN and large integers with doubles differently from Apple's.

### JIT, PAC and memory

All the tiers are on: the LLInt interpreter, Baseline, DFG and FTL, and WebAssembly's. A
summing loop on the build Mac:

| | Finch's | Apple's |
|---|---|---|
| All tiers | 13 to 14 ms | 13 ms |
| No FTL (`JSC_useFTLJIT=0`) | 58 ms | |
| No DFG (`JSC_useDFGJIT=0`) | 92 ms | |
| No JIT (`JSC_useJIT=0`, or refused) | 228 to 240 ms | 249 to 277 ms |

What the JIT needs from the system:

- **`MAP_JIT` memory.** JavaScriptCore maps one executable region at start. The kernel allows
  that to a process without the hardened runtime, or with
  `com.apple.security.cs.allow-jit`. If the mapping is refused, JavaScriptCore runs in the
  interpreter and everything still works, except that WebAssembly is slow.
- **The sandbox.** Finch's checks `MAP_JIT` as `dynamic-code-generation`, so a sandboxed
  program needs a profile that allows it.
- **A way to write to that region.** On hardware where a thread can switch its own view
  (SPRR, on every Apple silicon Mac), `pthread_jit_write_protect_np`. Where
  `pthread_jit_write_protect_supported_np()` says no, JavaScriptCore maps the region a second
  time, writable, at an address only a generated execute-only copy routine knows.
- **PAC.** The library is arm64e, and signs return addresses, code pointers and JIT code.
- **Address space.** The Gigacage reserves 64 GB of addresses (not memory) for typed arrays'
  contents, plus up to 4 GB of random offset.

Apple's build also asks whether the process has the entitlement before it tries. The public
source leaves that check to the kernel, so on macOS an unhardened, unentitled process gets
the JIT with Finch's framework and only the interpreter with Apple's. `jsc` is signed with
the entitlement.

**Not tested in the VM.** QEMU's darwin-vm has no SPRR, so there JavaScriptCore should take
the second-mapping path, which has not run anywhere yet: on the build Mac, claiming that SPRR
is missing crashes with SIGBUS, and that proves little, since the hardware still enforces it.
The first thing to run in the VM is `finch-javascriptcore-test`, and if it crashes,
`JSC_useJIT=0 finch-javascriptcore-test`.
