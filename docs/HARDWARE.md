# Hardware

## Current dev machine

| | |
|---|---|
| Model | Mac16,1 (MacBook Pro, M4) |
| SoC | T8132 |
| macOS | 26.4.1 (25E253) |
| Kernel | `xnu-12377.101.15~1/RELEASE_ARM64_T8132` (source tag published upstream ✔) |

## Open coverage by SoC (as of Dec 2026)

| SoC | Asahi Linux | Aurora Silicon |
|---|---|---|
| M1 / M2 family | Mature, well documented | Supported (Asahi's work) |
| M3 family | Officially supported since Sep 2026 (GPU 3D still weak) | Supported |
| M4 family | Bring-up in progress | Mostly working by its own records |
| M5, M6, A18 Pro | M5 bring-up in progress | Supported to varying degrees |

[Aurora Silicon](https://aurorasilicon.org/) began as a fork of Asahi's boot loader and
kernel. Its [validation board](https://github.com/aurora-silicon/hardware-validation)
reports the display, NVMe, SMC, USB-C, input, sound, Wi-Fi, Bluetooth, GPU and sleep
working on M4 Macs, mostly the MacBook Airs and the Mac mini. On this Mac's board
(j604), most entries were still untested on 2026-12-26. Finch has not checked any of
these results itself.

## Test strategy: M4 only

There is one machine, so testing works in three tiers, from safest to riskiest. Most work
happens in Tier 1.

### Tier 1: Emulated M4 (QEMU via [darwin-vm](https://github.com/jprx/darwin-vm), MIT)
QEMU emulation of Apple Silicon Macs, M4 included, that boots Darwin to a root shell with
custom XNU kernel collections. It can't brick anything, it attaches a debugger, and it
resets in seconds. There's no GUI, GPU, Wi-Fi or Bluetooth.
- **Use for:** Phase 0 (our kernel), Phase 1 (our userland), and early driver logic
  against emulated devices.
- QEMU is a GPL host tool that we run, not link. Licensing is fine.

### Tier 2: macOS guest in Virtualization.framework
Apple's own VM, which provides a GUI through paravirtual display/GPU devices. Custom
kernel collections need patched guest iBoot stages (see Steven Michaud's
[custom boot objects gist](https://gist.github.com/steven-michaud/16cff5628850799e428a2f2c56029677)).
- **Use for:** Phase 2 (window server, first app) before touching real display hardware.

### Tier 3: Bare metal M4, isolated boot volume
Setup and boot-test steps: [`docs/BARE_METAL.md`](BARE_METAL.md).

Asahi uses the same arrangement. Finch lives in its **own APFS container** with its own
macOS-installed boot policy. Permissive Security is set on **that** OS only. The main
macOS keeps Full Security and SIP. Choose the OS by holding the power button →
Startup Options.
- **Use for:** proving each phase on real silicon, and all real driver work (Phase 3).
- **Rules on metal:**
  - Keep a current Time Machine backup before any Tier 3 session.
  - Keep Apple's SMC/PMGR/battery kexts until our replacements have been proven by
    tracing (m1n1 hypervisor). Thermal, charging and power management are the only areas
    where bad driver writes could plausibly damage hardware.
  - Never change the main macOS boot policy.
  - Recovery fallback: if both macOS and recoveryOS become unbootable, a DFU revive needs
    a second Mac (or an Apple Store). This is unlikely, since custom kernels don't touch
    iBoot or the system recoveryOS, but it isn't impossible.

## Disk space

The internal SSD had about 172 GB free after cleanup on 2026-10-06 (494 GB total). That
is enough for Tier 1–3 work. Use an external SSD for IPSW archives and old build trees
so internal space stays free for the Tier 3 container (≥40 GB).

## M4-specific reality

Phase 3's first reference for the M4 (T8132) is Aurora's
[kernel](https://github.com/aurora-silicon/linux) (read at `757d24901d5f`):

- `arch/arm64/boot/dts/apple/t8132*.dtsi` and `t8132-j604*.dts*` (`GPL-2.0+ OR MIT`)
  describe this Mac's devices, power domains and tunables.
- `drivers/gpu/drm/asahi`, `drivers/gpu/drm/apple` (DCP) and most of
  `drivers/soc/apple` are dual-licensed with MIT.
- The AIC, DART page-table and NVMe drivers are GPL-only, and `rtkit.c`, `sart.c` and
  `macsmc.c` are partly so: facts only, under the clean-room rule.
- Its boot loader, [Aura](https://github.com/aurora-silicon/aura), has notes on running
  under SPTM (`docs/sptm-*.md`). Aurora's changes there are GPL-only; use m1n1 for code.

[LICENSING.md](LICENSING.md) has the import rules. What Aurora doesn't cover we find by
tracing macOS under a hypervisor, and every fact taken from it is checked on this Mac
before a driver writes to the hardware.
