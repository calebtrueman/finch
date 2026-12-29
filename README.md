<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="branding/svg/logo-dark.svg">
    <img src="branding/svg/logo.svg" alt="finch: an open OS for Apple Silicon" width="440">
  </picture>
</p>

<p align="center"><b>Darwin, evolved.</b> An open-source operating system for Apple Silicon Macs,<br>
built on Darwin/XNU, that aims to run Mac software.</p>

<p align="center"><i>Built in the open. For a more open tomorrow.</i></p>

<p align="center">
  <img src="docs/images/desktop.png" alt="Finch's desktop: the Instrument Bar along the top, the Rail on the left, the launcher open over a window" width="720"><br>
  <i>Fieldwork, Finch's own desktop, with the launcher open.</i>
</p>

## Where it stands

**Finch isn't ready to install.** It runs today in virtual machines: an emulated M4 (QEMU), and
a guest of Apple's Virtualization framework. Running on a real Mac needs open drivers, which
haven't been started. As of 2026-12-28:

- **It boots and you can log in.** Apple's open-source kernel, built here, starts Finch's own
  services, a login window and a desktop. Users, passwords, keychains, sandboxed apps and
  restarts work.
- **Nothing above the kernel is closed.** Everything is built from open source or written for
  Finch, and a check ([how](docs/design/PHASE1-EXIT.md)) keeps it so. In the kernel, Apple's
  hardware drivers are still borrowed from the user's own macOS.
- **72.1% of the Mac's public API is there**, counted item by item against Apple's SDK
  ([by framework](docs/COMPATIBILITY.md)). Test programs run on Apple's frameworks and on Finch's
  and must print the same.
- **Some Mac apps run unmodified.** 19 of the 65 that come with macOS have all they need and
  start, among them TextEdit, Calculator, Terminal and Grapher; 10 pass scripted tasks
  ([which](docs/APPS.md)).
- **Pages show in WebKit**, built from Apple's source, in sandboxed processes and for every
  user, so far from local servers.

**Being worked on:** the missing frameworks, ordinary web sites, Electron apps.
**After that:** drivers for the M4 and an installer that needs no macOS. The
[roadmap](docs/ROADMAP.md) has the whole way to 1.0, and the [stack](docs/STACK.md) shows
how the system fits together.

## Principles

1. **Built for the hardware.** Finch targets Apple Silicon only. There is no portability
   tax and no lowest-common-denominator drivers.
2. **Apple's open source first.** If Apple publishes it (XNU, libc, dyld, launchd,
   CoreFoundation, Security, WebKit, clang, and so on), we build from it.
3. **Diverge at the proprietary boundary.** Where Apple stops publishing, we write our
   own implementation, informed by public documentation and the Asahi Linux team's
   reverse engineering.
4. **Binary compatibility is the product.** The goal is for an unmodified `.app` from
   macOS to launch. Source compatibility is a fallback.
5. **Never redistribute Apple binaries.** During bootstrap, Finch may *load* proprietary
   components from the user's own macOS installation. It never ships them. Every one is
   to be replaced ([roadmap](docs/ROADMAP.md)).
6. **No Apple account features.** iCloud, App Store, iMessage, FaceTime and Apple ID are
   out of scope.

## Windows software

A later goal (roadmap Phase 6): run Windows applications through Wine, with an open
x86-64 translator (FEX-Emu / Box64) instead of Rosetta 2.

## Long-term

If Finch works on the Mac, the same base (kernel, drivers, frameworks) becomes the
foundation for an open replacement for iOS on iPhone/iPad hardware.

## Finding your way

| To learn | Read |
|---|---|
| What is planned, and how far it is | [Roadmap](docs/ROADMAP.md) |
| What the system is made of | [Stack](docs/STACK.md), with flowcharts |
| Why it's built this way | [Architecture](docs/ARCHITECTURE.md) |
| Which apps work | [Apps](docs/APPS.md) |
| How much of each framework is there | [API coverage](docs/COMPATIBILITY.md) |
| How to build it and start it in a VM | [Dev VM](docs/DEV_VM.md) |
| What code may be used, and how | [Licensing](docs/LICENSING.md) |
| Everything else, with the design notes | [All documents](docs/README.md) |

```
kernel/        XNU, Apple's open-source kernel, and Finch's sandbox
userland/      everything above it: libraries, services, frameworks, the desktop,
               each with its build script, and their tests
boot/          making the kernel collection that boots
drivers/       open drivers (to come)
tools/         the build, the VMs, the checks
branding/      logo, icons, colours
third_party/   other projects and their patches
docs/          documents
```

## License

Finch's own code is dual-licensed under [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE),
at your option. Changes to Apple's open-source files keep Apple's license (APSL-2.0). See
[docs/LICENSING.md](docs/LICENSING.md).
