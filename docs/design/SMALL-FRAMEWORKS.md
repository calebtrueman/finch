# Small framework images

These images cover app imports that Finch previously could not load at all. Each build uses declarations from the macOS SDK at compile time. Finch does not ship those headers or Apple's binaries.

The API coverage tool finds 1,107 of 1,832 items across the first eight images. That count records names and selectors found in the images; the host comparisons below check behavior for the cases they exercise.

| Image | Present | Main behavior checked |
|---|---:|---|
| MediaPlayer | 275 / 635 | Now-playing state, command targets, artwork, and item keys |
| MediaAccessibility | 41 / 53 | Caption defaults, profiles, selected languages, and image-captioning errors |
| CoreBluetooth | 136 / 225 | UUID parsing, GATT values, constants, and unsupported manager callbacks |
| libsandbox.1.dylib | 7 / 27 | Unsandboxed checks, local extension tokens, and parameter storage |
| CryptoTokenKit | 154 / 221 | BER, Simple, and Compact TLV records, token values, and PIN formatting |
| WidgetKit | 99 / 272 | Timeline values, rendering modes, no-host results, and push info |
| Symbols | 272 / 276 | Every effect, transition and option: contents, equality, archives, and both languages' forms |
| MetricKit | all public classes and functions | Payloads and diagnostics read from archives: values, dictionaries, JSON, their own archives; launch tasks; no payloads |
| DataDetection | 123 / 123 | Everything but payment identifiers: places, contents, labels |

## MediaPlayer

`MPNowPlayingInfoCenter` keeps the current dictionary and playback state in the process. `MPRemoteCommandCenter` exposes its command objects and records target handlers. Artwork requests render from Finch `NSImage` values at the requested, bounds-limited size.

Finch has no menu-bar now-playing service, and its window server does not report media-key events to these commands. The app can still read and update its state or invoke a command directly.

## MediaAccessibility

Caption appearance reads the user's accessibility preferences and uses Apple's default values when a setting is absent. Profile names, active profiles, profile-scoped reads, selected languages, and the image-caption metadata key match the host comparison.

Finch has no image-captioning model. Captioning requests report the same unavailable error as Apple does when its service is absent.

## CoreBluetooth

`CBUUID` parses short, wide, and full UUID forms, expands Bluetooth base UUIDs, and compares the normalized bytes. Mutable services, characteristics, descriptors, and L2CAP value types keep their public values.

Central and peripheral managers report `CBManagerStateUnsupported`. They deliver the state callback on the requested queue. Authorization and error values match the host comparison. Finch has no Bluetooth radio, so scans return no devices and no channels open.

## libsandbox.1.dylib

Finch currently runs apps without per-process sandbox enforcement. `sandbox_is_sandboxed` reports that state, and `sandbox_check` allows valid requests. File and generic extension tokens are random, process-local values that can be consumed and released. Parameter sets hold copied key/value pairs. The profile compiler is not available, so compile requests and attempts to install a sandbox profile return `ENOTSUP` with an error string.

This compatibility library does not change the sandbox client or the future kernel policy described in `SANDBOX.md`, and it does not claim that Finch apps are sandboxed.

## CryptoTokenKit

The watcher reports no tokens; the smart-card slot manager is absent and reports no slots. BER, Simple, and Compact TLV records parse and encode their formats. Token keychain values and `TKSmartCardPINFormat` hold their public data, with the defaults and property changes checked against Apple.

Finch has no card reader or token service. It does not create smart cards or report a token that is not present.

## WidgetKit

Timeline entries, reload policies, provider protocols, widget families, rendering modes, and `WidgetInfo` are Swift values. `WidgetCenter` returns Apple's no-host error for configuration requests and no current push info.

The SDK declares `Widget` and `WidgetConfiguration` in Finch's SwiftUI module. This task forbids changes to SwiftUI, so those protocols and configuration builders remain unsupported. Finch does not have a widget host to display or schedule widgets.

## Symbols

Symbols holds descriptions of symbol effects, not the drawing: `NSSymbolEffect` and its family, `NSSymbolEffectOptions`, and the Swift effect types, protocols and options. All of it is values, and the contents, equality, archives, copies and printed forms are Apple's. The four items the coverage tool counts as missing are Swift marker protocols (`DiscreteSymbolEffect` and the like), which leave nothing in a binary, Apple's included.

The Swift types turn into the Objective-C objects through the same entry points as Apple's, which is how AppKit's Swift overlay passes them on. Apple's private RenderBox configuration (`rbOptions`, `rbAnimation`) is left out. AppKit's image views do the animating ([APPKIT.md](APPKIT.md)).

## DataDetection

`text.dataDetectorMatches()` and the `DDMatch` classes AppKit's pasteboards give, over Foundation's `NSDataDetector`. That finds links, email addresses (with "work:" and the like as labels) and phone numbers, and by its finder (`NSDataDetectorFinder.m`) dates, postal addresses and flights. `DDMatch.m` finds amounts of money, parcels (UPS, USPS, FedEx, DHL, TNT, OnTrac, Canada Post) and measurements. The rules were written from what Apple's finds in about 3,000 texts, in English. Where matches would overlap, links come first, then parcels, addresses, flights, dates, money, measurements and phone numbers.

Open: payment identifiers are never found; days and months are read in English only; Hong Kong addresses aren't found. On purpose, a parcel's page is the carrier's own (Apple's goes through a server of Apple's), and numbers in words are read whole ("ninety-nine dollars" is 99, where Apple's takes 9). Finch finds some street addresses that Apple's misses.

It differs from Apple's where `NSDataDetector` does. Of phone numbers it misses seven-digit ones, many international ones ("+44 20 7946 0958") and runs of more than ten digits, and drops the "1-" before a number and an extension after it. The other way round, Apple's finds no phone numbers when only phone numbers, email addresses and links are asked for; Finch's does. A link ending in brackets loses its closing one. The kinds Apple keeps private (invitations, sign-in codes, identity numbers) are left out.

## MetricKit

Every payload, metric and diagnostic class holds what macOS's does, comes out of macOS's archives and writes the same ones, and tells itself as the same dictionary and JSON, down to the rounding and the odd cases (a histogram with an empty bucket in it is read as having none). `userland/MetricKit/MXPayloads.m` says in one table what each class holds and under which key.

Finch measures nothing for apps, so there is nothing to report: `MXMetricManager` takes subscribers, never calls them, and has no past payloads. Launch tasks can be started, with macOS's limits and errors, but finishing one answers with an internal failure, as on macOS in a program whose launch isn't measured. macOS's "too late" is never answered. Signposts made with `mxSignpost` and the C macros are logged like others, without the resource use macOS adds to them.

## Tests

`tools/host-tests.sh` compares `media-player-test`, `media-accessibility-test`, `corebluetooth-test`, `libsandbox-test`, `cryptotokenkit-test`, `widgetkit-test`, `symbol-effects-test`, `symbol-effects-swift-test`, `metrickit-test` and `data-detection-test` with Apple's output. Finch-only tests check unsupported Bluetooth state and the empty token/slot state.

The app sweep now finds no missing `libsandbox` or CryptoTokenKit imports. It still finds five apps looking for the separate iOS support copy of MediaPlayer and eight looking for the iOS support copy of WidgetKit; this build provides the regular macOS framework images. It also finds missing MediaPlayer symbols in Music (413 imports), MediaAccessibility symbols in Preview (2), and CoreBluetooth symbols in Find My and VoiceOver Utility (7 total).
