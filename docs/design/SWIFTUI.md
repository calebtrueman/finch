# SwiftUI

Apple's SwiftUI is closed source, and most of Apple's newer apps need it: 35 of the system
apps link it, and Calculator alone imports 955 of its symbols. Finch's SwiftUI is to be open
code built to Apple's ABI, as Finch's Combine is (`docs/design/COMBINE.md`).

## The base: OpenSwiftUI

[OpenSwiftUI](https://github.com/OpenSwiftUIProject/OpenSwiftUI) (MIT) is an open
reimplementation of SwiftUI that follows Apple's API and internal structure closely. It is
about 209,000 lines, in early development, and actively maintained. The same project
publishes open replacements for the private frameworks SwiftUI runs on:

| Apple's | Open | Licence | Notes |
|---|---|---|---|
| AttributeGraph | OpenAttributeGraph | MIT | the dependency graph SwiftUI's views live in; work in progress (about 7,500 lines) |
| RenderBox | OpenRenderBox | MIT | Apple's renderer; OpenSwiftUI can render without it |
| Observation | OpenObservation | MIT | Swift's Observation is open source anyway (Swift's repository) |
| CoreGraphics types | OpenCoreGraphics | MIT | not needed: Finch has CoreGraphics |

OpenSwiftUI renders the display list into Core Animation layers and NSViews. Finch has both:
QuartzCore draws layers through CoreGraphics, and AppKit is Finch's own.

## Findings (2026-10-09)

- OpenSwiftUI builds on this Mac with every Apple private framework switched off:
  - OpenAttributeGraph in place of AttributeGraph;
  - no RenderBox, CoreUI, CoreSVG, SFSymbols, FeatureFlags or BacklightServices;
  - no private imports;
  - library evolution on.
- With its module names mapped to Apple's (OpenSwiftUI to SwiftUI, OpenSwiftUICore to
  SwiftUICore), it already defines about half the SwiftUI symbols apps import, with no ABI
  work yet:

  | App | SwiftUI imports defined |
  |---|---|
  | Calculator | 463 of 955 |
  | Font Book | 590 of 1,204 |
  | Tips | 391 of 772 |
  | Print Center | 231 of 438 |
  | System Information | 74 of 130 |

## Plan

1. Build `SwiftUICore.framework` and `SwiftUI.framework` from OpenSwiftUI, with modules
   renamed as Combine's is. The open AttributeGraph and the rest are linked privately.
   Finch's Combine, Foundation and AppKit are used underneath.
2. Run a minimal SwiftUI app built against Apple's SDK (a window with text and a button) on
   the host and in the VM. Fix the hosting, drawing and event path until it draws and
   responds.
3. ABI: freeze what Apple freezes, and export what Apple's inlinable code calls, measured
   against Apple's swiftinterface and the system apps' imports (`check-imports.py`,
   `check-swift-parity.sh`).
4. Fill the gaps app by app, starting with the smallest: System Information, Print Center,
   Calculator. Missing pieces go upstream where OpenSwiftUI would want them, as issues
   filed under the user's name.

## Status

- 2026-10-09: `userland/SwiftUI/build.sh` builds the open SwiftUICore and SwiftUI modules for
  arm64e (OpenSwiftUI at `aefa4e6`, adapted by `adapt.py`). Building them showed what Finch's
  own frameworks lacked, and those now have it:
  - CoreFoundation: `CFStringTokenizer`, public API that swift-corelibs leaves out (over ICU;
    `finch-cftokenizer-test` matches Apple's apart from Chinese and Japanese words).
  - CoreText: text styles, size categories, font designs, weights and widths, and the system
    UI font functions.
  - CoreGraphics: the path counting and enumeration functions, and image headroom.
  - QuartzCore: `CAFilter` and its filter names, `CABackdropLayer`, `CADisplayLink`, the
    presentation modifiers.
  - UIFoundation: the text context provider, `NSAdaptiveImageGlyph`, `NSTextEncapsulation`.

  Then the Swift overlays and the rest of what the link needed:
  - CoreGraphics' Swift overlay, compiled into CoreGraphics as Apple's is, and CoreText's
    (`AttributedString.AdaptiveImageGlyph`, line heights, the CoreText attribute scope);
  - Foundation: `Date.ComponentsFormatStyle`, the Combine integration, and the URL loading
    system that Apple keeps in CFNetwork (`docs/design/FOUNDATION.md`);
  - AppKit: `NSAccessibilityElement`, custom actions and rotors, `NSHapticFeedbackManager`,
    and the private accessibility entry points and accent-colour functions;
  - QuartzCore: `CAChameleonLayer`.

  `SwiftUI.framework` and `SwiftUICore.framework` now link against Finch's frameworks alone.
  Next is step 2 of the plan: a minimal app on the host, then in the VM.

- 2026-10-09: the first app. `userland/tests/apps/SwiftUIHello` (a window, text, a counting
  button, built against Apple's SDK) now finds every symbol it imports in Finch's SwiftUI.
  Getting there needed:
  - ABI fixes in `adapt.py` and `userland/SwiftUI/Finch/`: `SceneBuilder` is a struct, as
    Apple's is (the kind is in every mangled name); `WindowGroup`'s `init(id:title:lazyContent:)`,
    which Apple's inlinable initializers call; a working `Button` (upstream's is a placeholder).
  - The frameworks Apple's SwiftUI links, written as Finch's own to Apple's ABI:
    CoreVideo (the display link), Accessibility (charts, custom content, settings, braille,
    the attribute scope), CoreTransferable and DeveloperToolsSupport. Network.framework was
    only used by OpenAttributeGraph's debug client, which is left out.
  - Finch's Swift runtime now authenticates the signed method descriptor references that
    Xcode 26's compiler emits for class overrides across images (key DA, 0x675a), which
    swift-6.3.1's runtime doesn't know (`userland/swift/patches/0001`).

  The app now stops in the attribute graph: OpenAttributeGraph's core (creating attributes,
  reading and updating values) is still unimplemented upstream; on macOS OpenSwiftUI runs on
  Apple's AttributeGraph. Next: ByteDance's DanceUIGraph (Apache 2.0, about 37,000 lines, a
  complete attribute graph), which OpenAttributeGraph already has an adapter for.

- 2026-10-09: SwiftUIHello draws: its window, title text, the counter and the button, from
  the app as Xcode builds it, on the host's headless window server with Finch's frameworks.
  - The attribute graph is Compute (MIT, `OpenSwiftUIProject/Compute` 0.6.0), a
    reimplementation of AttributeGraph that OpenAttributeGraph adapts to. OpenAttributeGraph's
    own graph is still empty upstream, and ByteDance's DanceUIGraph (Apache 2.0) builds only
    with CocoaPods and a full Swift toolchain build. Finch patches Compute for arm64e: Swift
    closures' function pointers are signed with a type discriminator C++ can't name, so they
    are re-signed before calls; the contexts of non-escaping closures (on the stack) aren't
    retained; and Compute's copy of the runtime headers gets Finch's signed-pointer patch.
  - Compute's one demangler call (`makeSymbolicMangledNameStringRef`) is Finch's
    (`userland/SwiftUI/demangle.cpp`): the toolchain's libswiftDemangle isn't on a system.
  - AppKit: layer-backed and layer-hosting views (rendered with the view tree; layer changes
    redisplay the view), `clipsToBounds`, `alphaValue`, private `-setFlipped:` and
    `ignoreHitTest`, window sizing from the content view's constraints, layout before display
    even when nothing is dirty, and `NSWindowController` loading through `-loadWindow` when
    `-windowNibName` is overridden.
  - Foundation: `-[NSBundle localizedAttributedStringForKey:value:table:]`, attributed string
    formatting, empty dictionaries bridging to Swift, locale/time zone/calendar equality with
    Swift subclasses. UIFoundation: `NSStringDrawingContext`'s private options and results.

  - Clicks work: the button counts and the text updates. This needed AppKit's private
    geometry observers and event latching (`AppKitPrivate.m`), an update pass when a view
    needs layout, and the Swift runtime authenticating `swift_lookUpClassMethod`'s
    arguments as Apple's does (descriptors signed DA/0xae86, method descriptors DA/0x675a).
    Finch's runtime now builds without clang's struct-pointer signing at its interfaces,
    matching what compiled code passes.

  - In the Finch VM (QEMU) too: the app draws and the button counts. The VM showed what the
    host had hidden: Finch's dyld, from AvailabilityVersions-157.2, knew OS version sets only
    up to 2023, so a program built with the macOS 26 SDK read as linked before 2024 and
    SwiftUI took unimplemented legacy paths. `tools/extend-version-map.py` adds the 2024 and
    2025 sets to dyld's `VersionMap.h`. Foundation also gained
    `+preferredLocalizationsFromArray:forPreferences:` and the `localization:` string lookups.

- 2026-10-09: controls. `Toggle`, `TextField`, `Slider` and `ProgressView` draw and respond,
  each as Apple's does on macOS: an AppKit control (checkbox, text field, slider) in an
  `NSViewRepresentable`, bound to the SwiftUI state (`userland/SwiftUI/Finch/SwiftUI/`).
  - AppKit hosts representable views as Apple's SwiftUI expects:
    `_NSConstraintBasedLayoutHostingView` and `-measureMin:max:ideal:stretchingPriority:`
    (a view's sizes from its intrinsic size, hugging and compression resistance).
  - `Binding` is `@frozen`, as Apple's is: apps copy it inline.
  - Pointer authentication: Compute now re-signs every Swift closure that reaches its C entry
    points (tuple buffers, field and enum visitors, graph searches, subgraph walks), and its
    main-thread trampoline is a plain C function on both sides. Conditional content asks for
    its storage type through a generic instead of calling a metadata accessor through an
    unsigned pointer (`adapt.py`).
  - Foundation: Swift strings with characters beyond ASCII lost them when copied into a
    mutable CF string (`NSMutableString` appends, attributed strings), because `NSString`
    told CF they fit in eight bits.

- 2026-10-09: `SwiftUIGallery` draws: shapes (filled and stroked), styled text, a divider,
  the controls, a `Picker` and a `List`.
  - `Picker` (on macOS an AppKit pop-up button) and `List` (rows with selection) are Finch's
    own, over variadic views: an option or row is chosen by its tag, or its identity in a
    `ForEach`. The pop-up's item titles are the options' Texts. `_TagTraitWritingModifier`,
    which `tag(_:)` uses from macOS 26, writes the tag traits.
  - `Path.strokedPath` strokes (and dashes) through CoreGraphics.
  - OpenRenderBox released a path by the address of its own handle rather than its
    storage, and couldn't turn a path into a CGPath (`patches/OpenRenderBox`).

  - The first window takes its content's size (upstream gave it a placeholder 500 x 300
    frame), is centred once laid out, and is titled by its scene or the app.
  - CoreText: a font descriptor's traits now choose the face: weight (the bold trait is
    semibold on the system font, as Apple's), italic, and the monospaced and serif designs.

- 2026-10-09: button styles. `buttonStyle(_:)` (primitive and plain styles, stacked so a
  style's `Button(configuration)` is the button as the outer styles make it), and the
  system styles as on macOS: automatic and bordered (the push button, its bezel drawn by
  AppKit's button cell so it matches Finch's), bordered prominent, borderless, plain, link.
  Buttons track the mouse as AppKit's do: pressed while it is down over them, the action on
  release over them. The system accent colour comes from AppKit's `controlAccentColor`
  (upstream reads CoreUI's asset catalogue).

- 2026-10-09: `ScrollView`, as Apple's on macOS: an AppKit scroll view whose document hosts
  the content (ideal size along the scrolling axes, the scroll view's across them). The
  content inherits the font, enablement, colour scheme, layout direction, locale, text
  layout, control size and button styles; not the whole environment, which holds the outer
  graph's state. `finch-app-test` has a `scroll:` step.

- 2026-10-10: lists scroll, within the view graph (their rows belong to the list's graph,
  so they can't move into a hosted document): the rows at full height, offset, clipped,
  with an overlay scroller, and the wheel's events taken by an AppKit view over them.
  `SwiftUIGallery` runs in the Finch VM: it draws, takes clicks and scrolls.
  - Compute compared a part of a value (an indirect attribute's) at the wrong place:
    `AttributeType::compare_values_partial` passes pointers already at the part, and
    `compare_partial` added the part's offset again, so comparisons read neighbouring
    fields as enums or objects. Which crashed depended on what memory held, so the host ran
    and the VM didn't; with malloc scribbling the host crashed too. `find_partial` also lost
    a nested layout's offset. Both fixed in `patches/Compute/0001-finch.patch`.
  - Compute read a heap object's type from its first word, which for Objective-C objects
    and Swift subclasses of NSObject is a non-pointer isa; it asks the Objective-C runtime
    now, and doesn't read tagged pointers.

- 2026-10-10: what apps use. `tools/swiftui-coverage.py` lists, for this Mac's 41 SwiftUI
  apps, the share of their SwiftUI imports Finch's SwiftUI exports (48% at first, 50% now)
  and the missing symbols most apps import, the order to write them in. Written so far:
  the accessibility modifiers (generated by `userland/SwiftUI/gen-accessibility.py`),
  `allowsHitTesting`, `onHover` and `help` (an AppKit view over the content; tooltips wait
  for AppKit to show them), the `task` modifiers of macOS 26.4, and `@AppStorage`.
  - Making them work found: user defaults weren't kept (swift-corelibs put every user's
    preferences in /Library/Preferences, `patches/0009`, and nothing wrote them without an
    explicit `-synchronize`; a change now writes them a moment later and at exit), and AppKit
    sent tracking-area events only through the view under the pointer, not by the areas'
    rects as AppKit does.
  - Observation is the Swift runtime's, as Apple's SwiftUI uses, not OpenObservation:
    apps' `@Observable` types conform to its `Observable`, and a model's changes update
    the views that read it. SwiftUI compiles against Finch's own build of the module (whose
    interface has the SPI SwiftUI uses; the SDK's doesn't), and shares its access list
    through the runtime's thread-local slot for it, as Apple's does.
  - List and picker styles (`listStyle`, `pickerStyle`; the picker as a pop-up button,
    segmented control or radio buttons), Section (headers and footers marked by the
    section traits, as upstream's group lists make them), Form and the form styles
    (columns, grouped). `SwiftUIForms` tests them.
  - Text field styles; Menu (a pull-down button), menu styles and `contextMenu` (an AppKit
    view over the content that takes right-clicks), shown as AppKit menus built from the
    content: buttons, toggles (checked), dividers, sections, pickers and submenus.
  - Sheets (an AppKit sheet hosting the content), alerts and confirmation dialogs (NSAlert
    sheets whose buttons are the actions'; the original `Alert` type too), popovers
    (NSPopover from the view's bounds) and `dismiss`/`isPresented`. A presentation follows
    its binding; `onDismiss` runs after the update that dismissed it.
  - Apple's names for SwiftUI's extensions of SwiftUICore's structs, enums and classes
    (`EnvironmentValues.dismiss`, `.scenePhase`): Swift mangles the extension context into
    them, Apple's binary mostly doesn't, and apps import the shorter name. The build exports
    both (`extension-aliases.py`, an `ld -alias_list`).
  - Toolbars (ToolbarItem, ToolbarItemGroup, the builder and its tuples, groups and
    conditions; custom content through its body) as the window's NSToolbar: navigation
    items leading, principal and status in the middle, the rest trailing, each hosting its
    content. Every `toolbar` in a window adds to the one toolbar. `navigationTitle` is the
    window's title.
  - A rounded rectangle's hit test is geometric (OpenRenderBox's path storage can't take
    elements yet).
  - NavigationStack (its own path, a NavigationPath binding or a collection binding),
    NavigationLink (by value or by view; the old isActive and tag forms), the
    `navigationDestination` forms, NavigationSplitView (sidebar, content, detail; column
    widths; visibility) and NavigationView. A stack shows its root or its top page with a
    back button in the toolbar. The pages under it stay alive but covered, so they keep their
    state, and only the top page's title and toolbar items reach the window. Links in a split
    view's sidebar replace the detail column's pages. `SwiftUINavigation` tests them.
  - AppKit controls in SwiftUI views (buttons' press trackers, sliders) keep the mouse
    after a container's SwiftUI gesture takes the mouse-down (NSWindow `_latchView`), as an
    inner control wins over its container's gestures.
  - Gradients (Gradient, LinearGradient, RadialGradient, EllipticalGradient,
    AngularGradient) as shape styles and views. A paint that isn't a color is drawn by
    CoreGraphics, clipped to the shape (filled or stroked), into its layer's contents. Upstream's
    layer helper and style renderer had no paint path.
  - Lazy stacks (as the stacks they're lazy about) and lazy grids (a Layout sizing tracks
    as Apple's: fixed, then flexible and adaptive sharing the rest), GridItem and
    PinnedScrollableViews. Every view is made; a lazy stack's headers aren't pinned yet (a list's are).
  - `mask` (_MaskEffect, _MaskAlignmentEffect): the mask view is laid out in the content's
    frame and its display list masks the content's. Finch's AppKit now draws a view's mask
    view (and QuartzCore a layer's mask) as a destination-in layer, which they kept but
    didn't use before.
  - `onSubmit` (a text field runs the submit actions around it when Return commits it),
    `submitScope`, SubmitLabel; list rows' backgrounds and insets (row traits), the minimum
    row height, `scrollContentBackground`, `menuIndicator`. `textSelection` changes nothing
    yet: Finch's text can't be selected.
  - DragGesture: built from upstream's gesture parts (a spatial event listener in a
    coordinate space, under a gesture state that tracks the start, distance and velocity).
    finch-app-test has a `drag:` step.
  - The main menu and commands: SwiftUI apps get Apple's menus (the app menu, File, Edit,
    View, Window, Help), each a run of command groups. CommandGroup adds before or after a
    group, or replaces it; CommandMenu adds a menu before Window. Commands are read from
    their content as menus are, keyboard shortcuts becoming key equivalents. Upstream's
    commands graph never reached the menu.
  - DisclosureGroup, ControlGroup (one bordered strip), ContentUnavailableView,
    scrollIndicators and contentMargins (scroll views honour both), Glass and glassEffect
    (a translucent fill of the shape, no refraction).
  - Window scenes, openWindow and dismissWindow: the app opens its first window scene's
    window as it launches; openWindow(id:) opens a window for the scene with that id after
    the current update, sized to its content and centered (a Window scene's is brought to the
    front if open).
  - LongPressGesture and onLongPressGesture, timed by the events' own timestamps (the
    graph's time doesn't move between events nothing was drawn between). `pressing` isn't
    told yet. finch-app-test has a `hold:` step.
  - ScrollViewReader and ScrollViewProxy. Inside a reader, identified views (IDView, so
    `id(_:)`) report their frames in the scroll view's document. scrollTo finds the view and
    scrolls just enough to show it, or puts its anchor at the same anchor of the visible area.
    Lists, which scroll in the graph, don't scroll to an id yet.
  - Two crashes found on the way: CoreGraphics' Swift `CGRect.equalTo` called `==`, which
    calls `equalTo`, so any comparison of rects looped forever (preference values holding
    rects hung the app). Compute grew its data region by remapping it elsewhere, and values
    reached through pointers into the old mapping diverged (about 40 rows of buttons crashed);
    it now reserves 512 MB up front.
  - Fixed in Compute (userland/SwiftUI/patches/Compute): its small vector kept its inline
    elements in an array of T, so destroying the vector ran ~T() on every inline slot again,
    popped ones included. A popped `cf_ptr`'s nulling store is dead and gets dropped, so
    `Subgraph::update`'s stack released a subgraph a second time: a dynamic container's item
    subgraph was freed while the item held it, and its outputs were read afterwards (the
    gallery's text field read garbage, or Compute stopped on "accessing attribute in a
    different namespace"). The inline buffer is raw storage now. The zone allocator's
    recycling was also wrong: it took only exact sizes (a reversed subtraction), and the
    remainder after aligning a block's end could wrap around, writing a free-list header
    over live bytes. The styled text field builds its branches as a conditional again.
  - Table, TableColumn (titles, `value:` key paths, `sortUsing:` comparators, widths), rows
    from data or TableRow builders (with `if`), single or multiple selection and a sort order
    binding. Drawn as a header of titles over rows of cells, alternating, the selection in
    the accent color; a sortable title sorts by its column when clicked, again to reverse.
    The columns and rows are read from the content, as menus are. Test app: SwiftUITable.
  - ScrollView content shorter than the scroll view starts at its top, as Apple's does
    (it was centred).
  - ShareLink and SharePreview: a button showing AppKit's sharing service picker under it,
    for the items (URLs and strings as they are, other transferables as text), the subject
    for the chosen service and the message before the items. Finch's services are Copy, Open
    (URLs) and Email (mailto:, when an app handles it); NSSharingService and
    NSSharingServicePicker are new in AppKit for it. Previews are kept but not drawn (the
    picker is a menu, not a share sheet). The default label's icon waits on SF Symbols.
  - `onLongPressGesture` fires on a timer once the press has been held for the minimum time
    (Apple's does too; no event need arrive then), and tells `pressing` true as the pointer
    goes down and false when it fires, is let go, or moves too far first.
  - ScrollViewReader scrolls Lists too: a list's rows report where they are by their
    explicit id (their ForEach element's, or `id(_:)`), and its in-graph clip scroll takes
    the reader's scrollTo like a scroll view.

- 2026-10-13: Font Book's SwiftUI. 179 symbols it imports are Finch's now (Finch/SwiftUI/
  Containers.swift, ScenesAndModifiers.swift, Canvas.swift, OutlineGroup.swift,
  DropDelegate.swift, FileDocument.swift, SceneStorageProperty.swift, Search.swift;
  Finch/SwiftUICore/Canvas.swift). Lessons for the ABI:
  - A primitive view (Body == Never) needs `_makeView`, `_makeViewList` and `_viewListCount`
    (UnaryView and PrimitiveView give the last two), or a container's view list asks for its body.
  - A conformance's witness table (`WP`) is exported only from the protocol's module, so
    `_AlignmentWritingModifier` moves into SwiftUICore (adapt.py's MOVED), as Apple's did.
  - Upstream's attribute scope was still `OpenSwiftUIAttributes`: Apple's is `SwiftUIAttributes`.
  - SwiftUICore extensions of `EnvironmentValues` mangle as SwiftUICore's; Apple's
    `symbolVariableValueMode` is SwiftUI's (an extension there), so Finch's is too.
  - Observation tracking and update-cycle detectors asked for the view graph; in a scene's
    body (an @Observable model, onChange) the current graph is the app's.

- 2026-10-15: common Mac app gaps. `Stepper` uses AppKit's native stepper and updates its
  bound value by the requested step. `TextEditor` uses an AppKit text view, so typing,
  selection and scrolling work with bound text. Canvas can fill a path with a solid color.
  `onScrollGeometryChange` reports offset and size changes for Finch's scroll views;
  `MutableCollection.move` reorders the requested elements; `onContinuousHover` reports
  pointer entry, movement and exit. `userland/tests/swiftui-gaps-test.sh` drives all six
  features in a headless app, including checking the Canvas pixel and the view callbacks.
  Coverage moved from 3286 (71%) to 3302 (71%) of 4589 imported symbols. UIKit and Catalyst
  gaps remain outside this Mac pass.

- 2026-10-15: scroll bounce settings and the checkbox toggle style. `.checkbox` draws the
  bound state with AppKit's native checkbox, including mixed state. `ScrollBounceBehavior`
  sets bounce rules per axis; Finch's scroll views apply elastic movement for the selected
  mode, then spring back after the wheel stops. The headless gap test checks a
  checkbox click, short-content behavior, and the bounce and return under `.always`, along
  with the earlier SwiftUI gaps. Full import coverage rose from 3302/4589 (71%) to 3310/4589
  (72%).

  At that point, `Text.accessibilityLabel` and `View.tableStyle` were the next tied gaps,
  each imported by five apps. Finch's text accessibility resolver does not yet turn a text
  label into an accessibility string, so adding only the `Text` method would store metadata
  without giving the accessibility tree a working label. Finch's `Table` had no style path
  then; the 2026-10-16 pass below adds one.

- 2026-10-16: the SwiftUI API pass added 803 missing public API items from the Mac-facing
  list. The coverage tool now counts SwiftUICore APIs that SwiftUI re-exports, and checks
  property accessors and constructor symbols. With that correction, a clean checkout has
  4,284 of 8,816 API items (4,532 missing); this pass has 5,087 (3,729 missing).
  These counts use the corrected tool, so they do not compare directly with the earlier
  2,301-present, 6,515-missing count.
  - DatePicker uses AppKit's `NSDatePicker`. File import uses `NSOpenPanel`. ImageRenderer
    draws a hosted view into a bitmap with Core Graphics. Gauge styles draw linear and
    circular gauges. Button repeat behavior repeats while the button stays pressed.
  - Table styles now change row backgrounds and borders. Columns support alignment,
    visibility, ordering and saved customization. ControlGroup styles draw their selected
    layout. Toolbar label styles set AppKit's toolbar display mode.
  - Added localized resource overloads for controls, WindowGroup initializers, window
    settings, gradient and shape style exports, and font size modifiers. APIs that need
    behavior Finch does not have yet, such as Gauge's marked labels, remain out.
  - `SwiftUIMore` and `swiftui-gaps-test.sh` cover the new controls and styles. The SwiftUI
    framework build, sample app build, and all gap stages passed. The four requested host
    comparisons passed.
  - The 42 checked Mac apps import 4,589 SwiftUI symbols. Finch now has 3,437 (74%).
    App Store, Calculator, Font Book, Mail, Music, QuickTime Player, iPhone Mirroring,
    Magnifier, System Information, and Numbers Creator Studio import all their listed symbols.

- 2026-10-17: second pass for SwiftUI symbols imported by current Mac apps. Added
  `AnyShape`, offset and rotated shapes, and solid-color `GraphicsContext.stroke` overloads.
  Scroll views now take a default anchor, role-specific anchors, positions, target behavior,
  and view-alignment requests into account. Buttons accept prominence and accessory-bar
  styles. Toolbars gain flexible or fixed spacers, search presentation behavior, and help
  links. Added edit-action sets, sidebar row sizing, secure-field labels, `undoManager`,
  `Link` URL titles, list separator alignment, and fitted presentation sizing. Sheet and
  popover hosts now use a sizing rule to pick their size and apply it again when their
  content changes.
  - `_TaskValueModifier` now exports the sendable async initializer apps import. The
    sample app compiles examples for the new scrolling, toolbar, shape, task, and
    presentation APIs.
  - `Shape.size`, `Shape.offset`, shape transforms and shape boolean operations now export
    SwiftUI's ABI names. Path intersection, union, subtraction and symmetric difference call
    Finch Core Graphics path operations. The line-only intersection and subtraction APIs
    remain out because Finch's path engine cannot compute them.
  - The SwiftUI framework build, `SwiftUIMore` build and every stage in
    `swiftui-gaps-test.sh` pass. The five requested host comparisons pass:
    `swift-overlay-test`, `swift-runtime-test`, `combine-test`,
    `appintents-swiftui-test` and `calculate-test`. An SDK-built probe and `nm` confirm the
    new shape and path symbols use the names Finch exports.
  - The latest app sweep finds 551 unique SwiftUI symbols missing across 24 apps (785
    imports). From the task's starting 684, 133 are now present; the target of 400 is short
    by 267. API coverage is 5,301 of 8,816 items, up 214 from the 5,087 starting point; the
    requested gain of 800 is short by 586. The app sweep reports 19 of 101 checked apps
    ready. Many others also need frameworks Finch does not provide, led by WebKit (32 apps),
    MediaPlayer (15) and UIKit (14).
  - Remaining imported gaps include indefinite symbol effects (Claude Usage, CotEditor,
    Freeform, Numbers Creator Studio); overlay preference modifiers (Developer, Freeform,
    Numbers Creator Studio, cmux); `OnMoveTraitKey` (CotEditor, Freeform, Reminders, Xcode);
    `MeshGradient` and `VisualEffect` (Freeform, Numbers Creator Studio);
    `TabBarOnlyTabViewStyle` (CotEditor, Games); scene restoration (Developer, Games,
    iPhone Mirroring); search suggestion placement (Freeform, Numbers Creator Studio, System
    Settings); and toolbar default-item removal (Gemini, Tips, iPhone Mirroring). These need
    behavior the current view graph or renderer does not provide, so they remain unsupported.
    `python3 tools/app-sweep.py --symbols` prints the full missing symbol and app list.
- 2026-12-27: drawing, measured against Apple's. Four tests (`userland/tests/swiftui-*-test.swift`)
  draw views offscreen with ImageRenderer and compare pixels and values with Apple's, kept in
  the `.pixels` files beside them (`NAME-test --measure`, run with Apple's frameworks, writes one).
  - Colour effects (`grayscale`, `saturation`, `contrast`, `brightness`, `colorInvert`,
    `hueRotation`, `colorMultiply`, `luminanceToAlpha`), `blur`, `shadow`, every blend mode,
    `compositingGroup`, transform and projection effects, and `visualEffect`. The display list
    turns them into `CAFilter`s, which QuartzCore now applies when a layer or view draws itself
    (`userland/QuartzCore/CAFilterDrawing.m`), and NSView draws its content filters,
    compositing filter and shadow.
  - All of `GraphicsContext`: transforms, clips, layers, filters, shadings (gradients with their
    options, tiled images, meshes, styles, palettes), resolved text, images and symbols.
  - `MeshGradient`, keyframes (`KeyframeTimeline`, `KeyframeAnimator`, `keyframeAnimator`),
    `PhaseAnimator` and `phaseAnimator`, and views made from preferences and anchors.
  - Gradients are interpolated in their colour space (perceptual, as Apple's, unless asked),
    premultiplied; `AnyGradient` keeps its colour space; `Color.gradient` is Apple's.
  - The system's colours, hierarchical styles, fills and backgrounds are the Mac's, in both
    schemes and with raised contrast (they were a phone's).
  - Three bugs beneath: text of several lines was as tall as one and never wrapped
    (`NSStringDrawingContext`'s results, and its `wrapsForTruncationMode`, in UIFoundation);
    custom fonts were 12 points (`CTFontDescriptorGetTextStyleSize` left its results unset); and
    a level of a style (`Color.red.secondary`) recursed without end.
  - SwiftUICore can be loaded on its own: it's linked again once SwiftUI exists, upward to it.
  - Not as Apple's: shaders aren't run (`Shader` effects and shadings draw nothing or leave the
    view as it is); perspective in a projection is drawn as the nearest affine transform;
    `.backdrop` shadings draw nothing; `backgroundFilters` are kept but not applied; blurs are
    three box blurs, within 10 levels of Apple's; a mesh with bent cells is within 14 levels;
    `drawingGroup` is the view itself; and the system font is Finch's, whose lines are less tall than SF's (13 points against 16 at the body
    size), so text isn't the size it is on macOS.
- 2026-12-27: whole families of the public API, in `userland/SwiftUI/Finch/`. Those with a
  drawn or printed result are compared with Apple's by the `swiftui-*-test` programs; those
  that need a window are driven on the headless window server with Finch's frameworks only.
  - Scrolling (transitions, phases, visibility, container-relative frames), search, focus,
    dialogs, file panels, drag and drop, previews, split views, tabs as values, editable
    lists, scenes and window placement, and sequence gestures.
  - Accessibility: views' nodes go to AppKit as `NSAccessibilityElement`s, compared with the
    tree Apple's gives. Speech and style attributes aren't in it, and Finch has no
    accessibility server for another process to read it through.
  - Tables: outlines, sections, `ForEach` rows. Rows aren't lazy, arrow keys and shift don't
    select, and columns can't be dragged wider.
  - Document groups: value and reference documents opened, edited, undone and saved. The
    panels, autosaving of untitled documents and viewer-only launches are untested.
  - Symbol effects animate the whole symbol: Finch's symbols have no layers, and drawing on
    and off is appearing and disappearing. A symbol's size follows its font and image scale
    (it was always 15 points), within a few points of Apple's; its weight doesn't widen it.
  - Smaller pieces: slider ticks, button border shapes, context menus as values,
    `NSHostingMenu`, sheets of hosting windows, line intersections of shapes, text input
    suggestions, spatial events, AppKit gesture recognizers, custom detents.
  - Kept but without effect: navigation transitions, shared toolbar backgrounds, background
    extension, section index labels, presented window styles, toolbar customization by the
    person, menu dismissal, writing tools, `scrollInputBehavior`, materials' active appearance.
    Background tasks never run, and glass doesn't join shapes.
  - SwiftUI has 8,412 of 8,816 public items and SwiftUICore 3,643 of 3,803. An item present
    isn't an item checked: the spatial events, AppKit gesture recognizers, custom detents,
    hosted sheets and suggestion panels are built but have no test.
  - `size(_:anchor:)` adds its rectangle's origin, which Apple's leaves out.
  - Still missing: preview modifiers, section actions, scene hosting in AppKit
    apps, immersive spaces.
- 2026-12-27, later: text and data, compared with Apple's by `swiftui-text-test` and
  `swiftui-coredata-test`.
  - Text renderers (`TextRenderers.swift`, `OpenSwiftUI-zz-text-layout.patch`) are given the
    text's real lines, runs and glyphs, with their bounds, characters, directions and custom
    attributes, and draw any of them, moved, scaled or faded; they can size the text and draw
    outside it. The layouts of views' texts are in `Text.LayoutKey`. The lines are UIFoundation's
    string drawing's (`-[NSAttributedString _finchLinesInSize:context:truncated:]`), where Apple's
    are TextKit's. Not as Apple's: an empty text's renderer isn't asked to draw, an empty line's
    bounds don't have the line spacing in them, and Finch's glyphs have about a tenth less ink.
  - Attributed text formatting (`AttributedTextFormatting.swift`): definitions limit text to
    their scope, then apply their constraints in order, each to what the one before left. A text
    editor shows its text so constrained and leaves the binding alone until the text is edited;
    then what was there keeps the attributes outside the scope, and what was typed has none.
  - Core Data (`FetchRequests.swift`): `FetchRequest`, `SectionedFetchRequest`, their results
    and configurations, and the environment's context, over a fetched results controller. A
    request made again by its parent takes back what the view had set, as on macOS.
  - Images (PNG, JPEG), colours and attributed text (RTFD, RTF) are transferable (`Transfers.swift`).
  - Several lines of text are aligned as asked. They were always at the left: the paragraph
    style's private horizontal alignment, which SwiftUI sets, did nothing in UIFoundation.
  - `ignoredByLayout()`, colours from an app's own styles with a headroom, `Material.ultraThick`,
    and attributed text's alignment and line height (which its Codable form leaves out).
  - SwiftUI has 8,540 of 8,816 public items and SwiftUICore 3,715 of 3,803. Much of the rest is in
    other frameworks (CoreTransferable's and DeveloperToolsSupport's types, which Apple's SwiftUI
    re-exports), needs a headset, or is a widget's.
- 2026-12-27, crashes while exiting: `exit()` ran the destructor of Compute's page table, with
  every graph's memory, while the display link's thread still drew (seen as an abort in
  `renderAsync` that came and went). The table is never destroyed now. `swiftui-stress-test` has
  views animate, come and go in several processes, which end in the middle of it. It also found
  a `PhaseAnimator` that went round for ever once its view was gone.
- 2026-12-27, windows and options:
  - The accessibility display options (reduced motion and transparency, no meaning by colour alone,
    inverted colours, contrast, button shapes) come from `NSWorkspace` and follow its
    notification. A view's own value wins, and images are rendered without any.
  - A window has its size and place, or its restored frame, before it is first shown.
- 2026-12-27, forms, labels and hosting, compared with Apple's by `swiftui-forms-test` and
  `swiftui-hosting-test`:
  - A grouped form puts headers, boxes of rows, footers and sections' actions where Apple's does;
    a form of columns has its labels end at one line and its controls begin after it, with no
    padding of its own (`LabeledControls.swift`). Fields in a grouped form have no bezel and its
    toggles are switches. Labels of controls are beside them as labelled content's are.
  - A stack's explicit guides are where its children are, several texts' last baseline is the
    lowest and their first line's centre the highest (OpenSwiftUI had these otherwise).
  - `Section` actions, also through `Group(sections:)`; scroll targets' properties; content
    toolbars of a tab view's sidebar; previews' traits and modifiers (types only: nothing shows
    previews); `NSHostingSceneRepresentation`.
  - `NSHostingView` tells AppKit its first and last lines of text, validates menu commands for
    what has the keyboard in it, and is the source of its content's drags.
  - Speech announcements' queueing is a priority chosen from the documentation, not measured.
- 2026-12-27, commands, lists and windows, compared with Apple's by `swiftui-hosting-test`,
  `swiftui-forms-test` and `swiftui-list-test`; `swiftui-windows-app-test` drives an app's windows
  on the headless server, with Finch's frameworks only:
  - Commands (`Commands+Responder.swift`): `onCommand`, `onDeleteCommand`, `onExitCommand`,
    `onMoveCommand` and the pasteboard's are answered where the keyboard is, by the selectors
    AppKit sends (`cancelOperation:`, `moveUp:`...).
  - Lists (`List.swift`): rows, insets, headers, footers, the lines between them and the column of
    icons are where Apple's are. A row's top inset is its bottom one too, and what is asked for
    the bottom changes nothing; the section separator modifiers change nothing. Both are so on
    macOS.
  - `formInsets`, `buttonSizing` and its older form, `interactiveDismissDisabled` (Escape leaves the
    sheet), and `scrollEdgeEffectStyle` with its modifiers: a hard edge has its background and line,
    a soft one isn't blurred. With a bar at the bottom only, Apple's scroll geometry has no
    insets; Finch's has the bar's.
  - A window group finds, opens and closes its windows by their values. A window that its content
    makes smaller keeps its top leading corner, or its `windowResizeAnchor`; Apple's was measured
    in windows never shown, where the corner is the same and an anchor changes nothing, and the
    anchor's effect is from the documentation.
  - `ImageRenderer` tells who observes its image, once `isObservationEnabled`, and its publisher
    of changes in what the content read.
  - A child of a variadic view (a tab's page) was made again whenever its parent was laid out, so it
    lost its state and appeared twice (OpenSwiftUI compared the ids the wrong way round).
  - `contentToolbar(for:)` can't be called on macOS: no `ContentToolbarPlacement` is available there.
  - Not there: widgets and control widgets; immersive spaces, their styles, compositor
    content and world tracking, with `pose3D` and `selectionRay`; `LimitedAvailabilityConfiguration`;
    the private `SwiftUIGlue` classes. The coverage tool also counts CoreTransferable's and
    DeveloperToolsSupport's types as missing here, which are in those frameworks and re-exported.
- 2026-12-28, control sizes, a list's headers and drops (`swiftui-forms-test`, `swiftui-list-test`):
  - Control groups, segmented pickers, date pickers and colour wells have Apple's sizes at each
    control size, from AppKit's own controls. Open, by up to 5 points: a mini or small segment with a
    symbol in it, a mini one beside a much wider one, a mini date picker's label, and a control
    group around a view that isn't a label.
  - A header stays at the top of an inset, plain or bordered list while its section scrolls under it,
    with the line under it, until the next one pushes it out. Headers and footers are in the middle
    of at least 20 points with 4 over and under them (19 and none in a sidebar).
  - A drop is before a row in its first quarter and after it in the rest, as in a table view. A header
    or a row that takes no drops stands for the place before the row under it; the margin over the
    first row and the space under the last are the end of the last collection. Not followed: in an
    inset list with several sections Apple refuses drops between two sections and takes some over
    the first header for the last section.
  - What a control makes for each thing it is given has an id of a private type, so that a scroll
    view's reader looking for a number finds the app's view.
  - An enum's payload that isn't at the start of its type was compared at twice its offset
    (Compute's layout descriptors), which read past it: lists crashed now and then.
- 2026-12-28, freed memory read when a view goes: a part of Compute's graph whose removal waits is
  marked deleted already, and what refers to it weakly counts as expired. When another part that read
  from it went first, its edge wasn't found through such a reference and stayed, leading to a freed
  subgraph (`swiftui-containers-test` crashed in the VM). Edges are now followed until the memory is
  really gone. The host suite runs that test a second time with guard malloc, which shows it at once.
- 2026-12-28, for Swift Charts and what it found:
  - A style gradient in a graphics context is drawn as a gradient over the shape, in the context's
    own colours, not in its middle colour.
  - `ForEach.create` makes one of any content, as Charts and other frameworks do for their own.
  - An element of the accessibility tree is where its own content is, also under padding and
    identifiers around it; several under one identifier had no place at all. A lone text or control
    that represents a view, or is its only child, has the view's place. Several children given with
    `accessibilityChildren` are laid out in the view's own area, as Apple documents it; macOS gives
    them the window's size from the view's corner, so they stick out of the view. That is left so.
  - A button's place is what is drawn of it (or its content shape), without the padding in its label,
    and a plain one is pressed only there; borderless ones and links anywhere in their label, bordered
    ones on all of their bezel. `Path.contains` was never true for a path of more than one simple shape.
    Where that is gets asked in the hosting view's own space, with the responders brought up to date first:
    the global space is the window's, with its title bar, and responders are from an earlier layout until
    an event asks for them. swiftui-hosting-test presses under a title bar too, and swiftui-controls-app-test
    clicks on a button of each style through the window server.
  - A view can be `Animatable` itself. Such views stopped the program: a client passes the witness
    tables of two protocols in the order of the modules that the protocols were first in, and here only
    `View` said that it was first in SwiftUI. `Animatable` and `ShapeStyle` say it now too; they are the
    only others that the public interface asks for together with `View`.
  - Open: AppKit's own controls (`NSSlider`, `NSTextField` and so on) tell accessibility nothing yet, so
    neither do SwiftUI's that are made of them, beyond what their labels say.
  - `touchBar` and what its items say of themselves are there. A view with a touch bar is the view as it
    is without, as macOS has it on a Mac that has no Touch Bar: the bar's content is never made.
  - Left out, since nothing here could be behind them: widgets and control widgets (no program shows
    them), immersive spaces and compositor content (a headset's).
