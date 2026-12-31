# Roadmap

Finch is to be a complete operating system for Apple Silicon Macs that runs Mac software,
with nothing of Apple's closed in it. The way there is to have a whole system that boots
from early on, and to replace its closed parts one at a time, using the originals to know
what correct behaviour is.

**As of 2026-12-31.** This page is the plan and the present state. It's updated with every
batch of work that lands, and `tools/check-docs.py` checks its figures. What was done when,
with the test that showed it, up to October is in [ROADMAP-LOG.md](ROADMAP-LOG.md), and after that in the
commits. [STACK.md](STACK.md) shows what the system is made of.

## The way to 1.0

```mermaid
flowchart TB
    kernel["Finch's kernel<br/>boots in the VMs"]:::done
    userland["Finch's userland:<br/>services, login,<br/>sandbox, keychains"]:::done
    first["Windows, drawing,<br/>first Mac apps"]:::done
    frameworks["Frameworks:<br/>the public Mac API"]:::now
    apps["Apps: everyday tasks<br/>in the 1.0 set"]:::now
    desktop["Fieldwork desktop"]:::now
    updates["Updates and recovery"]:::now
    volume["Finch on its own<br/>volume on the M4"]:::next
    boot["Drivers to boot: interrupts,<br/>storage, display, power"]:::next
    rest["Drivers to use it: input,<br/>sound, Wi-Fi, GPU"]:::next
    install["Installer that needs<br/>no macOS"]:::next
    daily["Daily use on the M4"]:::next
    release["Finch 1.0"]:::goal
    windows["Windows software"]:::later
    linux["Linux programs"]:::later
    phone["iPhone and iPad<br/>(research)"]:::later

    kernel --> userland --> first
    first --> frameworks --> apps --> daily
    first --> desktop --> daily
    userland --> updates --> install
    kernel --> volume --> boot --> rest --> daily
    boot --> install --> release
    daily --> release
    release --> windows
    release --> linux
    release --> phone

    classDef done fill:#dcfce7,stroke:#15803d,color:#052e12
    classDef now fill:#fde68a,stroke:#b45309,color:#3b2300
    classDef next fill:#dbeafe,stroke:#1d4ed8,color:#0b1b3f
    classDef goal fill:#111827,stroke:#111827,color:#ffffff
    classDef later fill:#f3f4f6,stroke:#9ca3af,color:#4b5563,stroke-dasharray:4 3
```

🟩 done in the VMs · 🟨 being worked on · 🟦 next, not started · ⬜ after 1.0

Everything up to now happens in virtual machines. The largest piece of work left is the
drivers, and that hasn't begun: work on the real M4 is paused while the software above it
fills in.

## Where things stand

| Part | Today | Still missing |
|---|---|---|
| **Kernel** | XNU built from source boots Finch on an emulated M4, with Finch's own sandbox. | Apple's platform drivers are still borrowed from macOS. |
| **System** | Services, users, login by text or window, locking, keychains, privileges, networking, logs, cron. Tested through restarts on a data disk. | Printing to printers. The system itself is loaded into memory at each boot. |
| **Frameworks** | 73.7% of the 569,714 public API items in the macOS 26.4 SDK are there ([by framework](COMPATIBILITY.md)). Tests compare behaviour with Apple's. | Whole frameworks, listed below. |
| **Apps** | 19 of Apple's 65 apps have all they import, and start. 10 of them pass scripted tasks ([which](APPS.md)). | The rest of Apple's apps; most third-party apps. |
| **Web** | Finch's build of WebKit shows pages of local servers in a window, with downloads, printing and media, for every user. With the same build, Wikipedia works on the Mac. | Ordinary sites on Finch itself, not tried yet; WebGL, WebRTC. |
| **Desktop** | Login window, launcher, menus, the Rail, a file manager, Settings, window placement and resizing, Day and Night. | Displays and Wi-Fi in Settings, saved workbenches, icons. |
| **Hardware** | Nothing on the real machine yet. | All of it. |

## What's being done

Each list is in order: the first open item is the next one.

### Frameworks

The aim is every public item of the SDK, behaving as Apple's does, and not a shim for
single apps.

- **AppKit and QuartzCore**
  - [x] Controls, text, documents, bindings, panels, printing to PDF
  - [x] Perspective, transitions, symbol effects, text as wide as Apple's
  - [x] HITheme and Appearance
  - [x] ImageKit's views and panels
  - [x] The rest of HIToolbox's 64-bit API; eight keyboard layouts
  - [ ] CoreImage's missing filters (most are in)
  - [x] Perspective and transitions in layers another process shows
  - [x] Resizing windows with the mouse, an app's own cursors, tooltips, windows that mustn't be
        captured, the title bar's buttons, subtitle and accessories
  - [ ] Calls that are there and do nothing yet, by what a user notices: hiding and activating other
        apps, badges, spelling, focus rings
  - [ ] Scrolling by the trackpad's phases; now a view settles while the fingers only rest
  - [ ] What controls tell accessibility; then accessibility between apps, for window managers and
        screen readers
- **SwiftUI and data**
  - [x] Windows, forms, lists, tables, documents, commands, hosting both ways
  - [x] The sizes of controls, pinned list headers
  - [x] SwiftData's models, history and migrations; Core Data's conflicts and checks
  - [x] Swift Charts; SwiftData in SwiftUI and beside Core Data
  - [x] EventKit: calendars and reminders kept on the computer
  - [ ] Alarms of events and reminders going off; calendar accounts and syncing
- **Graphics**
  - [x] Metal's software device: compute, drawing, shaders from source
  - [x] Metal's first GPU family, Common1; indirect command buffers
  - [x] Tessellation, and all else of Common2 and Common3; dynamic libraries, function pointers
  - [x] Metal Performance Shaders' filters, matrices and arrays
  - [ ] The rest of Mac2: mesh shaders, ray tracing; then MPS's neural networks
  - [ ] Metal fast enough to be on by default
  - [x] SpriteKit with physics, particles and tile maps
  - [x] SpriteKit's scene files and packed atlases
  - [x] SceneKit's scenes, files, actions, animations and constraints
  - [ ] SceneKit's drawing and physics; SpriteKit's shaders, lights, sound and video
- **Media**
  - [x] Playing, editing, exporting and recording; an audio server
  - [x] Writing WAVE, AIFF and CAF from AVFoundation; fragmented MP4
  - [x] Ogg files, tags in sound files and movies, media over HTTP, timed metadata
  - [x] Closed captions, WebVTT and iTunes text; VP8, VP9 and AV1; films given in pieces
  - [x] Playing told of in metric events and access logs; interstitials and timelines, as schedules
  - [ ] HTTP Live Streaming, then content keys and asset downloads
  - [ ] Stereo video
- **Network**
  - [x] TCP to QUIC, HTTP/3, proxies and relays
  - [ ] QUIC migration and early data
  - [ ] VPN tunnels and content filters, beyond their settings
- **Web**
  - [x] WebKit in the system's build
  - [x] A trust service: HTTPS under roots the system trusts
  - [x] Downloads, media and printing in pages
  - [x] Pages for every user, not just root
  - [ ] Ordinary sites on the internet; WebGL and WebRTC
- **Not started, by how much apps want them:** MapKit, Photos,
  NaturalLanguage, Speech, ModelIO, RealityKit, CoreHID, HealthKit,
  MusicKit, Create ML, Matter.

### Apps

- [x] The 19 apps whose imports are all there start in the VM
- [x] Scripted tasks for Calculator, TextEdit, Stickies, Script Editor, Terminal, Grapher, Digital
      Color Meter, Console, Magnifier and ColorSync Utility
- [x] An Electron app's window, drawn whole and free of tearing in the VM
- [ ] Electron apps that end when asked to quit; then VS Code and Chrome
- [ ] Recorded tasks for every app of the [1.0 set](APPS.md#the-10-app-set): open, edit, save, reopen, copy, print

### Desktop ([Fieldwork](design/FIELDWORK.md))

- [x] Every control, the Rail, the Instrument Bar, window zones
- [x] First account, login, lock, log out, restart and shut down
- [x] A file manager, Files
- [x] In Files: tags, tabs, searching inside files, ejecting volumes,
      also ones another program mounted
- [x] Settings: the look, the keyboard, sound, default apps, the network, accounts
- [ ] Settings for displays, Wi-Fi and proxies; removing accounts
- [ ] Workbenches that are named and kept, in text files
- [ ] Finch's own icons; the mascot in first use and empty states

### System

- [x] Signed, resumable updates with rollback, on a system folder
- [ ] Switching the version of the system that is booted
- [ ] A system image that is read from its disk and not held in memory
- [ ] POSIX conformance runs

### The Mac itself (paused)

Drivers are written from public documentation and code whose licence allows it
([rules](LICENSING.md#clean-room-rule-for-gpl-drivers)). Aurora Silicon's work on the M4 is
the first reference ([HARDWARE.md](HARDWARE.md)).

- [ ] Finch's own APFS container on the M4, with reduced security for that one only
- [ ] To boot: interrupts and memory protection (AIC, DART), storage (ANS), display (DCP),
      power and battery (SMC, PMGR)
- [ ] To use: USB, keyboard and trackpad, sound, Wi-Fi and Bluetooth, the GPU with Mesa's driver
- [ ] Installing from recoveryOS, with no macOS on the Mac and a way back

## What 1.0 has to show

A library that builds, an import that resolves or a window that opens closes none of these.

| Check | What must be seen | State |
|---|---|---|
| Install and boot | Installed on the M4, Finch's kernel and userland start, make the first user and log in, with no macOS there. Recovery still works. | **Open.** Passes in the VM; nothing installed on the Mac. |
| Stored data | Files, accounts, passwords and settings survive two restarts, with the same access rights. | **In part.** Passes in the VM for the data disk. |
| Updates and recovery | Signed updates; going back a version keeps the user's changes; an interruption at any step can be recovered from ([design](design/RELEASE.md#installed-system-design-required-for-10)). | **In part.** Works on a system folder, not yet on the booted system. |
| Devices and services | Display, input, sound, network and storage work through ordinary apps; a service can fail and restart without losing data. | **In part.** Services pass in the VM; devices need the drivers. |
| Separate users | One user can't read another's files or change the system. | **Passes in the VM.** To repeat on the Mac. |
| Apps | Recorded tasks with their expected results, for each supported app. | **In part.** 10 apps. |
| Daily use | Accessibility, keyboard use, sleep and wake, a full disk, disk errors, on the M4. | **Open.** |
| What is released | The very image that ships is built, checked, installed and recovered with, and its sources recorded. | **In part.** Checks and records exist; nothing to install yet. |

## The phases

Other pages speak of phases by number.

| Phase | Goal | State |
|---|---|---|
| 0 | Finch's kernel boots | Done in the VMs |
| 1 | Finch's userland boots | Done in the VMs |
| 2 | Open graphics and the first apps | Done in the VMs, but for the API gaps above |
| 3 | Open drivers, and an install without macOS | Paused |
| 4 | Open frameworks | Being worked on |
| 5 | Finch 1.0 | Being worked on: desktop, updates, the checks above |
| 6 | Windows software: Wine, first ARM64, then x86-64 through an open translator (FEX or Box64) | After 1.0 |
| 7 | Linux programs: arm64 ones directly on XNU, with their system calls translated; no virtual machine and no Linux code | After 1.0 |
| Beyond | iPhone and iPad | Research: needs a way to start unsigned code |
