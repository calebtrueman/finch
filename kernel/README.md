# Kernel

- `xnu/`: pristine Apple source, a submodule pinned to `xnu-12377.101.15`. Never edit it
  directly.
- `patches/`: Finch's changes, applied in order by `tools/build-kernel.sh` to a working
  copy in `build/xnu-work/xnu`. They're APSL-2.0 like the rest of XNU.

| Patch | Why |
|---|---|
| 0001-arm64-bti-safe-chkstk_darwin | The public toolchain's `__chkstk_darwin` has no BTI landing pad. It panics on BTI-enforcing SoCs before the console comes up. |
| 0002-newvers-kernel-builder-override | `KERNEL_BUILDER` env sets the banner's builder (reproducible builds; no personal username). |
| 0003-libsyscall-work-interval-instances | libsystem_kernel: Finch implementation of `work_interval_instance_*` (unpublished by Apple; imported by libdispatch). |
| 0004-shared-cache-trust-cache-counts-as-sip-protected | A dyld shared cache file whose cdhash is in a static or engineering trust cache counts as SIP-protected, so Finch-built caches load with SIP fully on (`docs/design/DYLD_CACHE.md`). |
| 0005-libsyscall-complete-exports | libsystem_kernel: the rest of the functions Apple's exports. |
| 0006-arm-console-honour-cs8 | The console tty strips output to 7 bits unless it's set to `CS8` (finch-init sets it), so UTF-8 reaches the serial console intact. Upstream strips every byte unconditionally. Input through the dockchannel UART is still read as 7-bit. |
| 0007 to 0009 (finch-sandbox) | Hook up Finch's own sandbox policy (`kernel/sandbox`), its profiles and its `__mac_syscall` interface (`docs/design/SECURITY.md`). |
| 0010-user-permission-register | Published XNU leaves out the commpage fields that tell userland how to switch JIT memory (and dyld's own data) between writable and executable or read-only, so `pthread_jit_write_protect_np` did nothing and a JIT's first store hung. This fills them in, and has every process's permission register switched with its threads: before, any program could stop the kernel by writing it. |

The same patched tree also builds userland's `libsystem_kernel.dylib`
(`tools/build-oss.sh libsyscall`, recipe in `userland/oss/libsyscall.build.sh`).

Build: `tools/build-kernel.sh [--install]`. Run `--install` to make the result
darwin-vm's boot kernel collection.
