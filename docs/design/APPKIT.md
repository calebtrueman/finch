# AppKit, and UIFoundation under it

Mac apps are written against AppKit, which Apple ships closed, so Finch
writes its own (Phase 2, `docs/ROADMAP.md`). It draws with Finch's
CoreGraphics and CoreText, and its windows and events come from Finch's
window server (`docs/design/WINDOWSERVER.md`).

## How Apple's is split

Measured on the host (`dyld_info -exports`, `-linked_dylibs`, macOS 26.4):

- **AppKit** (`/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit`,
  current version 2685.50.116, compatibility 45) exports 8,774 symbols: 667
  classes (572 `NS*`) and 2,115 other `NS*` symbols (constants and
  functions). It re-exports Foundation, ApplicationServices (CoreGraphics,
  CoreText, ImageIO, ColorSync, HIServices, ...) and two private frameworks,
  UIFoundation and CollectionViewCore.
- **UIFoundation** (private, re-exported by AppKit, 988 exports, 125 classes)
  holds what AppKit shares with UIKit: `NSFont`, `NSFontDescriptor`,
  `NSParagraphStyle`, `NSShadow`, `NSTextAttachment`, `NSStringDrawingContext`,
  string drawing, and the text system (`NSTextStorage`, `NSLayoutManager`,
  `NSTextContainer`).
- **AppKit itself** holds the rest: `NSApplication`, `NSWindow`, `NSView`,
  `NSEvent`, `NSResponder`, `NSColor`, `NSColorSpace`, `NSBezierPath`,
  `NSImage`, `NSGraphicsContext`, controls and cells, menus, nibs, and so on.
- Apps link **Cocoa** (re-exporting AppKit, Foundation and CoreData), or
  AppKit directly. A symbol an app takes from AppKit can live in any image
  AppKit re-exports, so Finch's must re-export the same set.

Finch keeps the same split and install names: an `AppKit.framework` that
re-exports a private `UIFoundation.framework`, an `ApplicationServices`
umbrella re-exporting CoreGraphics, CoreText and ImageIO, Foundation, and a
`Cocoa` umbrella. CoreData now joins Cocoa's re-exports. Other framework
exports join as Finch adds them.

## Implementation

Objective-C (MRC, as Foundation), compiled against the SDK's AppKit headers so
every method has Apple's signature and every constant Apple's name. Classes
apps subclass (`NSView`, `NSWindow`, `NSApplication`, `NSResponder`,
`NSDocument`, `NSCell`, ...) work with the non-fragile ivar ABI, so Finch's
ivars are its own.

- **Drawing**: `NSGraphicsContext` wraps a `CGContextRef`; `NSColor`,
  `NSBezierPath`, `NSImage` and string drawing draw through CoreGraphics and
  CoreText.
- **Windows**: an `NSWindow` is a window-server window. Its content is drawn
  into the window's shared buffer through a CG bitmap context, then flushed.
  The title bar and frame are drawn by AppKit, in Finch's own look (Apple's
  artwork is theirs).
- **Events**: the window-server connection is a run-loop source on the main
  thread. `-[NSApplication nextEventMatchingMask:...]` runs the run loop and
  turns `FWSEvent`s into `NSEvent`s; `-sendEvent:` routes them to windows,
  which route them to views (hit testing, the first responder).
- **Nibs**: compiled nibs are keyed archives (`NSKeyedArchiver`), so loading
  one is unarchiving Finch's own classes plus `NSIBObjectData`'s connections.
- **Layout and bindings**: CoreAutoLayout solves the rules that place and size
  views; AppKit applies them to windows, views and stack views. Cocoa bindings
  connect controls to values and controllers. Storyboards load their scenes and
  connections. The October 9 entries below describe the supported parts and gaps.

## HITheme, in Carbon

`userland/Carbon/HITheme.m` and `HIThemeDraw.m` have all of `HITheme.h` and `Appearance.h` that a 64-bit process can
call (macOS 26 still draws with them; so do Qt, wxWidgets and Java programs). What can be measured is macOS's: metrics,
brushes and text colours, text, and the areas, parts and hits of buttons, tabs, tracks and windows (the numbers are in
`HIThemeMetrics.h`, made by asking macOS over all sizes from 12 to 60). The controls are drawn by AppKit's cells, found
when something is first drawn, since HIToolbox is below AppKit; so they look as the rest of the system does.
`carbon-theme-test` compares it all but the look, of which it only asks whether something is drawn. Different on
purpose or by neglect:

- The look follows Finch's theme, and is the light one always, as it is on macOS.
- NULL where macOS crashes gives `paramErr`; a disclosure triangle with a focus ring draws (macOS throws).
- The round corners of a button's click shape are within a point or two of macOS's.
- Inactive controls (`kThemeStateInactive`) are drawn as active ones, apart from windows' title bars.
- The numbers of a pop-up button, list header or textured button smaller than its own arrow or border may differ.
- Window regions by numbers no header names (9 to 44, but for 32 to 34 and 40) are empty.

### The rest of HIToolbox

Every function that HIToolbox's headers declare for 64 bits is there but `HIDictionaryWindowShow` and
`HISearchWindowShow` (Finch has no dictionary and no Spotlight window to show). `HIObject.c` has HIObject: classes made
from an event handler, objects that are CF types with an event target, and delegates, whose handlers get an object's
events before or after its own. `EventTargets.c` works out the way an event goes when it's sent, so a handler that
passes it on with `CallNextEventHandler` doesn't have the rest called twice. `Toolbox.m` has the calls that stand by
themselves; the UI mode is AppKit's presentation options. `hitoolbox-test` compares them. Different from macOS:

- A delegate that is both before and after an object is called once on each side; macOS's `CallNextEventHandler` goes
  round for ever.
- `AEResetTimer` works each time it's called; on macOS 26 the sender can wait for ever once it has been, so
  `appleevents-finch-test` tests it on Finch only.
- `AEInteractWithUser` doesn't ask for attention in the Dock while it waits, nor show the notification it's given.
- `DebugPrintEvent` names the keyboard's and the mouse's events; the others are printed by class and number.
- A Carbon menu is never being tracked, and AppKit's text isn't a document of the Text Services Manager's:
  `GetMenuTrackingData` and `TSMGetActiveDocument` say so.

**Left out: the functions no header declares any more.** macOS's HIToolbox still exports 476 functions that its headers
have only for 32 bits: Carbon's windows (104), menus (82), HIView (77), controls (48), the data browser, toolbars,
dialogs, nibs and help tags. They do still work there. Together they are a second window, view and menu system beside
AppKit's, with its own drawing, layout and event handling, and no 64-bit program can call them from a header: the ones
that do have declared them themselves. Some of the family (`CreateDataBrowserControl`, `GetControl32BitValue`) aren't
exported even on macOS, so what uses the whole of it can't run there either. They aren't stubbed, so a program that needs
one fails to load and says which.

## Testing

As Finch's other frameworks: test programs built against the SDK, run on the
host against Apple's AppKit and against Finch's (`DYLD_FRAMEWORK_PATH`), and
diffed. Geometry, state, responder chains and drawing into bitmaps compare
directly. Controls are drawn in Finch's own look, so their pixels are not
compared with Apple's. Windows and events are tested against a headless
window server, Finch-only.

`finch-app-test` can drive an app on a headless window server. Its
`screenshot:PATH` step saves the whole screen as a PNG for checking what the app
draws (`userland/tests/app-test.c`).

## Status

- 2026-10-08: design; framework skeletons.
- 2026-10-08: UIFoundation's public API, over Finch's CoreText and CoreGraphics.
  `NSFont` and `NSFontDescriptor` are CoreText's objects, as on macOS: UIFoundation
  bridges CTFont to `NSCTFont` and CTFontDescriptor to `NSCTFontDescriptor` (under
  `UIFont`/`UIFontDescriptor`), so `CTFontCreateWithName` returns an NSFont and CF,
  CT and NSFont calls work on the same object. This needed
  `_CFRuntimeBridgeTypeToClass` to sign the class it stores, as the arm64e class
  table is read (CF patch 0004). Fonts are cached as Apple's are; the system
  fonts (Inter, through the font aliases) report Apple's sizes, UI-usage
  descriptors and archive names and flags (`.AppleSystemUIFont`, `NSfFlags`), so
  macOS archives read back; `systemFontOfSize:weight:` rounds weights as Apple's.
  Metrics, glyph APIs, `-set`, coding, descriptions. Descriptors: attributes,
  traits, size/face/family/matrix/design variants, matching, text styles.
  `NSParagraphStyle`/`NSMutableParagraphStyle` (Apple's description, archive keys
  and their legacy alignment values), `NSTextTab`, `NSTextList` (all marker
  formats), `NSShadow`, `NSStringDrawingContext`, `NSTextAttachment` basics, and
  the 300 string and number constants (attribute names, document attributes,
  descriptor keys and traits, weights, text styles; the font-descriptor ones Apple
  exports from AppKit itself live in UIFoundation, which AppKit re-exports).
  String drawing (`NSStringDrawing.h`) and a TextKit 1 text system
  (`NSTextStorage`, `NSTextContainer`, `NSLayoutManager`: one glyph per
  character, rectangular containers, flowing across containers) share one layout
  (`UIFTextLayout.m`) that reproduces TextKit's: rounded line heights (Helvetica,
  Times, Courier and Palatino get a fifth more above, and so do the fonts that stand
  for them, but only when asked for by those names: a font keeps which one it was
  found for, with its heights, in `userland/fonts/FinchFonts.h`, and `fontName` then
  says that name), leading below the line in fractions of a point, line and
  paragraph spacing (`finch-text-metrics-test` compares these in TextKit 1, TextKit 2
  and string drawing), wrapping, alignment, truncation, the extra line fragment,
  pixel-snapped underlines and strikethroughs. AppKit classes (`NSGraphicsContext`,
  `NSColor`) are reached by name; UIFoundation doesn't link AppKit. CoreText's
  registry now also finds process-registered fonts by full and family name.
  `finch-uifoundation-test` (constants, fonts and descriptors with Roboto for
  exact metrics, UI fonts, paragraph styles, tabs, lists, shadows, string sizes,
  the text system's geometry and editing, 18 drawing scenes against renders from
  Apple's frameworks) prints identical output against Apple's frameworks and
  Finch's on the host, and Finch's in the VM. TextKit 2 was added on October 9
  (see its entry below). Still missing: `NSTextBlock`/`NSTextTable`,
  `NSGlyphInfo`, `NSTypesetter`, exclusion paths, Apple's tightening before
  truncation, and reading and writing RTF/HTML/document formats.
- 2026-10-08: the drawing classes. `NSGraphicsContext` (per-thread current context and
  save/restore stack; its rendering options live in the CGContext's graphics state, read
  through Apple's private CG getters, now exported by Finch's CoreGraphics too),
  `NSColor` (Apple's classes and behaviours: component colours in an `NSColorSpace` or
  the legacy device/calibrated spaces, catalog colours with the light appearance's
  measured values, pattern colours; Apple's descriptions, including which colours its
  tagged-pointer encoding would hold, the exceptions accessors raise, conversions
  through CoreGraphics at ColorSync's float precision, blending, archives with Apple's
  keys), `NSColorSpace` (the named spaces as singletons, Apple's names and archive
  IDs), `NSBezierPath` (Apple's element generation for closes, rects, ovals, rounded
  rects and arcs, its flattening subdivision, reversal, tight bounds, containment as
  `CGPathContainsPoint` answers it, `NSSegments` archives), `NSGradient` (premultiplied
  interpolation in extended sRGB by default), `NSAffineTransform`'s AppKit additions,
  the `NSGraphics.h` functions (fills use copy, as Apple's; the bezels are Finch's own
  flat look), `NSImageRep`, `NSCustomImageRep`, `NSBitmapImageRep` (every format
  Apple's accepts, its row padding, pixel access, contexts over its pixels,
  ImageIO-backed reading and writing) and `NSImage` (reps, `lockFocus` at 1x,
  drawing handlers, `+imageNamed:` for named images and bundle files).
  `finch-appkit-draw-test` (state, conversions, path elements, archives, formats, and
  23 drawing scenes against Apple's renders) prints identical output against Apple's
  AppKit and Finch's on the host, and Finch's in the VM. Asset-catalog colours and
  images followed on October 9 (see [Asset catalogs](ASSETS.md)). Not yet: dark-appearance
  system colours, Apple's system images,
  `NSPDFImageRep`/`NSCIImageRep`/`NSEPSImageRep`, TIFF (until ImageIO writes it),
  glyph paths beyond CoreText's outlines, pasteboard reading and writing for colours
  and images.
- 2026-10-08: the core. `NSApplication` (the event queue on the main run loop, fed by
  CoreGraphics' window-server client; dispatch, activation, modal sessions, action
  routing through the key and main windows' responder chains to the app and its
  delegate, `NSApplicationMain`), `NSWindow` (a window-server window drawn through a CG
  bitmap context over its shared buffer; Finch's own title bar in `NSThemeFrame`;
  frames, ordering, key and main, first responders as Apple's rules, dragging by the
  title bar, close/miniaturize/zoom), `NSView` (geometry, conversions, hit testing,
  autoresizing with Apple's pixel alignment and its unrounded carry-over, drawing the
  tree, tracking areas), `NSResponder`, `NSEvent` (Apple's validity rules, exceptions
  and descriptions), key bindings (Finch's table of the standard Cocoa bindings in the
  documented DefaultKeyBinding format, plus the user's own), `NSScreen`, `NSAppearance`,
  `NSTrackingArea`, `NSWindowController` and `NSViewController`. Nibs: Finch's own
  NIBArchive decoder (`NSNib.m`'s header describes the format), `NSIBObjectData`,
  `NSCustomObject`, `NSCustomView`, `NSClassSwapper`, `NSWindowTemplate` and the
  outlet and action connectors. `finch-appkit-core-test` and `finch-nib-test` print
  the same as Apple's AppKit on the host (the core test also in the VM);
  `finch-appkit-window-test` runs a window end to end on a headless server.
- 2026-10-08: the document architecture: `NSDocument` (reading and writing through
  URLs, file wrappers or data, untitled names as Apple numbers them, the change count
  and its undo-manager tracking, window controllers, saving) and `NSDocumentController`
  (the shared controller, document types from `CFBundleDocumentTypes`, making and
  opening documents, recents). `NSViewController` joins the responder chain between
  its view and the superview, and the nib decoder allocates `NSClassSwapper`
  classes directly so objects that refer back to them get the real object.
  `finch-appkit-document-test` matches Apple's on the host. Open and save panels
  were added on October 9 (see the alerts and panels entry below).
- 2026-10-08: controls and cells. `NSCell` (types, states and the mixed-state cycle,
  values and their conversions with Apple's string forms, formatters, which setters imply
  which, tracking, editing through the field editor), `NSActionCell`, `NSControl` (its
  own tag, value and target without a cell; value accessors that end editing; action
  routing; mouse tracking; the field editor's delegate, turned into the
  `NSControlTextEditingDelegate` methods and notifications), `NSButton`/`NSButtonCell`
  (every button type's `highlightsBy`/`showsStateBy`, the state as the value, titles,
  images and positions, bezel styles, key equivalents, the factories, radio groups by
  superview and action, the window's default button), `NSTextField`/`NSTextFieldCell`
  (labels and fields, the factories, placeholders, bezels, editing with action on Return
  and end editing, Tab to the next key view), `NSSecureTextField` (bullets, while editing too, in a
  field editor of its own that gives its text to no pasteboard, drag, service or accessibility client and
  turns secure event input on; `appkit-secure-window-test`), `NSSlider`, `NSStepper`,
  `NSProgressIndicator`, `NSSegmentedControl`, `NSColorWell` (the colour panel followed on October 9),
  `NSImageView`/`NSImageCell`, `NSBox`, `NSLevelIndicator`, and the nib classes
  `NSCustomResource`, `NSButtonImageSource` and `NSSegmentItem`. Each decodes Apple's
  nib keys; the cell and button flag bits, learned from ibtool's output, are in
  `NSControl_Finch.h` and `NSButtonCell.m`. Controls are drawn in Finch's own flat look
  (rounded bezels, the accent colour for the default button and for "on"); sizes follow
  Apple's where layout depends on them (push buttons 24 high, text fields 24, labels a
  line). `finch-appkit-controls-test` (cells, values, states, actions, every control, a
  nib of controls) prints the same as Apple's AppKit on the host and in the VM;
  `finch-appkit-controls-window-test` clicks, drags and types at a window of controls
  on a headless server and samples what they draw. The window now offers key
  equivalents without Command (Return, Escape) when nothing else takes the key, lets a
  text field hand first responder on to its field editor, and doesn't give the focus to
  a clicked button or slider. The remaining controls and colour panel followed on October 9
  (see their entries below). Not yet: image dragging into image views and periodic events
  for continuous buttons.
- 2026-10-08: text editing and scrolling. `NSClipView` (the document view, flipped as
  it is; `-scrollToPoint:` goes where asked while `-setBoundsOrigin:` is held to the
  document and its content insets by `-constrainBoundsRect:`; follows the document's
  frame), `NSScrollView` (overlay scrollers by default, legacy ones taking room; borders;
  autohiding; line and page amounts; precise and line scroll-wheel deltas,
  predominant-axis scrolling, handing the wheel on when it can't scroll; content insets;
  magnification about the centre, a point or a rect; the size class methods; rulers
  recorded but not drawn), `NSScroller` (Finch's flat overlay knob, dragging and
  jump-to-click; value, proportion and target kept by the scroller itself), `NSText` and
  `NSTextView` over UIFoundation's TextKit 1 (editing through
  `shouldChangeTextInRange:`/`didChangeText` with Apple's delegate and notification order,
  including ending editing after each change when not first responder; selection with
  delegate vetting, still-selecting drags, typing-attribute updates; every
  `NSStandardKeyBindingResponding` movement, selection, deletion, kill/yank, transpose,
  case and newline/tab action, with Apple's goal column, upstream affinity at wrapped
  line ends, which-end-moves and stop-at-anchor rules; undo of typing (coalesced),
  deletes, cut and paste through the window's or delegate's undo manager; clicks,
  shift-clicks, double and triple clicks and drags; the blinking insertion point;
  sizing (`sizeToFit`, min/max size, resizable axes, container inset and tracking);
  Command-X/C/V/A/Z when no menu takes them; `NSTextInputClient` with simple marked
  text; nib decoding with Apple's keys, including `NSTextViewSharedData`'s flags), the
  field editor (`-[NSWindow fieldEditor:forObject:]`, `-endEditingFor:`; Return, Tab and
  Backtab end editing with their `NSTextMovement`), and a minimal in-process
  `NSPasteboard`/`NSPasteboardItem` (named pasteboards, strings, data and property lists,
  Apple's type and name constants; nothing crosses processes yet). UIFoundation's text
  system gained what the text view needs: insertion-point rects for empty ranges from
  `boundingRectForGlyphRange:`, the text view's typing attributes for empty text, edit
  callbacks to text views, `NSLayoutManager` and `NSTextStorage` archiving, and the
  default container height when a nib leaves it out. `finch-appkit-text-test` (editing,
  movement, selection, undo, delegate order, pasteboard, field editor, clip and scroll
  view geometry, magnification, a nib) prints the same as Apple's AppKit on the host and
  in the VM; `finch-appkit-text-window-test` clicks, types, uses arrows and the
  equivalents, and scrolls a text view on a headless server, sampling what it draws.
  The font panel, colour panel and TextKit 2 were added on October 9 (see their entries below).
  Still missing here: rich-text pasteboard types (RTF), spelling,
  find, rulers, smart insert/delete and substitutions, multiple selections, a
  pasteboard server.
- 2026-10-08: menus. `NSMenu` and `NSMenuItem` (all of the public API; `NSMenu.m`,
  `NSMenuItem.m`) behave as Apple's, as measured: building and indexes, submenus and
  supermenus (an item's submenu takes `submenuAction:` and the submenu as target when it has
  no action), the add/remove/change notifications (which setters post, which don't),
  states, indentation and modifier masks clamped as Apple's, `isEnabled` false under a
  disabled parent item, copying, and archives with Apple's keys (`NSTitle`, `NSKeyEquiv`,
  `NSKeyEquivModMask`, `NSIsDisabled`, ...). Validation (`-update`) asks
  `-[NSApp targetForAction:to:from:]` for each item, then `validateMenuItem:` or
  `validateUserInterfaceItem:`; items with submenus are enabled, separators left alone.
  Key equivalents: delegates' `menuHasKeyEquivalent:...` first, then each menu validates
  and matches `charactersIgnoringModifiers` exactly with the same Command, Option and
  Control (Shift doesn't count, as Apple's with synthesized events); disabled matches are
  consumed. Nib menus named `_NSMainMenu`, `_NSWindowsMenu`, `_NSServicesMenu`,
  `_NSHelpMenu` become NSApp's (`NSCustomResource` and `NSIBHelpConnector` were added for
  the state images and tool tips nibs carry). `NSApplication` validates Hide and Show All;
  `-targetForAction:to:from:` returns an explicit target as Apple's, and `-sendAction:` no
  longer goes through the overridable method. The menu bar and menus are drawn by the app
  (`FinchMenuWindow.m`; Finch has no system UI): a 24-point bar at `NSMainMenuWindowLevel`
  with the app name in bold, shown while the app is active once it has launched and redrawn
  when the main menu changes; menus are pop-up-level windows in Finch's own flat look
  (state marks, images, indentation, right-aligned key equivalents with ⌃⌥⇧⌘,
  submenu arrows, greyed items, separators, alternates swapped in by the modifier keys).
  Tracking: press-drag-release or click-to-open and click-to-choose, hover highlighting,
  submenus, moving across the bar, arrows/Return/Escape, a click outside cancels; the
  delegate fills a menu in as it opens (`menuNeedsUpdate:`, `numberOfItemsInMenu:`...),
  `menuWillOpen:`/`menuDidClose:`, the tracking notifications, the Windows menu lists the
  windows. Context menus (`+popUpContextMenu:...`, `NSView`'s right click) and
  `-popUpMenuPositioningItem:atLocation:inView:` use the same windows. `NSMenuItemCell`,
  `NSPopUpButtonCell` and `NSPopUpButton` (pop-up and pull-down, selection and state,
  titles, nib keys `NSMenu`, `NSMenuItem`, `NSPullDown`, `NSPreferredEdge`,
  `NSAltersState`, `NSArrowPosition`...) on the controls' `NSButtonCell`.
  `finch-appkit-menu-test` (building, notifications, validation along the chain, key
  equivalents, delegates, archiving, a main-menu nib with pop-up buttons) prints the same
  against Apple's AppKit and Finch's on the host, and in the VM;
  `finch-appkit-menu-window-test` (the bar draws, clicking a title opens its menu, clicks,
  drags, keys and submenus choose, Command keys fire, right click, positioned menus, a
  pop-up button) matches `appkit-menu-window-test.expected` on the host and in the VM.
  Not yet: Services, the Help menu's search field, menu item views drawn in menus (they
  take their height only), badges, palette menus, scrolling long menus, tear-offs,
  `NSStatusBar`, Apple's automatic Edit and Window menu items (dictation, emoji, tabs).
- 2026-10-09: alerts, open and save panels, the workspace. `NSAlert` (`NSAlert.m`) has
  Apple's state as measured on macOS 26: the implicit "OK" (tag 0) until a button is added,
  tags from `NSAlertFirstButtonReturn`, key equivalents by title (Return for the first button,
  Escape for "Cancel", Command-D for "Don't Save"), the suppression checkbox's placeholder title
  until layout and its shorter title beside two or more buttons, `+alertWithError:` (critical,
  recovery options as buttons, help anchor), the legacy `+alertWithMessageText:...` (Apple's
  button order and old return codes), nil texts raising; it is laid out as macOS's classic alert
  in Finch's own look (icon, bold message, informative text, accessory, checkbox, buttons from
  the right, help button at the left; a caution sign badged with the app icon when critical) and
  runs app-modally or as a sheet. Sheets (`FinchSheet.m`, NSWindow's sheet API) have no animation:
  the sheet is a child window without a title bar (as on macOS, where it also gets
  `NSWindowStyleMaskDocModalWindow`), placed over its parent, centred under the title bar, and an event
  monitor sends clicks and keys meant for the parent to the sheet. `NSApplication`'s
  `presentError:` family now shows an alert and calls the error's recovery attempter.
  `NSSavePanel`/`NSOpenPanel` (`NSSavePanel.m`) are Finch's own browser: message, "Save As:"
  field, back button, path pop-up and New Folder, a list of the folder (Finch-drawn icons; hidden
  files, packages, `allowedContentTypes` through UniformTypeIdentifiers, files/directories
  choosability and the delegate's `panel:shouldEnableURL:` decide what is enabled; double click,
  Command-Up/Down, arrows and type-to-select), the accessory view, Cancel and the prompt, "Hide
  extension". Choosing appends the first allowed type's extension, asks before replacing, and
  asks the delegate (`validateURL`, `userEnteredFilename`, `didChangeToDirectoryURL`,
  `panelSelectionDidChange`); `runModal`, `beginWithCompletionHandler:` and sheets. Their defaults
  and setters are Apple's (titles, prompts, `~/Documents`, URL as directory plus name until
  chosen, `allowedFileTypes` and `allowedContentTypes` mirroring each other, an open panel
  ignoring the name, `tagNames` only with the tag field, a non-file directory URL reading back
  nil). `NSWorkspace`, `NSWorkspaceOpenConfiguration` and `NSRunningApplication` (`NSWorkspace.m`)
  work without LaunchServices: apps are found in the application folders by their Info.plist
  (bundle identifiers, document types ranked as LaunchServices ranks them, URL schemes), launched
  by spawning the bundle's executable (arguments, environment, what to open in Apple events (CORESERVICES.md), the
  launch and terminate notifications on the workspace's own centre), `recycleURLs:` moves to
  `~/.Trash`, `duplicateURLs:` names copies as Finder does, types and icons (Finch's generic app,
  folder, document and volume icons drawn in code), Apple's constants; running applications are
  this process and processes inside app bundles (`proc_pidpath`), with Apple's answers for an
  unbundled tool. `finch-appkit-panels-test` prints the same against Apple's AppKit and Finch's on
  the host and in the VM; `finch-appkit-panels-window-test` answers alerts by click, Return,
  Escape and Command-D, runs a sheet, browses, chooses and saves with the panels and launches an
  app bundle on a headless server, matching `appkit-panels-window-test.expected`. Not yet: Apple
  events (opened files reach a launched app only as arguments), activating or hiding other apps,
  a file viewer (`activateFileViewerSelectingURLs:` uses an app that opens folders, if any), file
  tags, custom icons, column and icon views, sidebar and search in the panels, sheet animation,
  the Help Viewer and help-book search (`NSHelpManager` text storage is covered below).
- 2026-10-09: Cocoa bindings and controllers, the font manager. `NSKeyValueBinding.m`: every
  binding, option and info-key name with Apple's value; the markers (`NSBindingSelectionMarker`,
  `NSMultipleValuesMarker`...) and default placeholders by class and binding; NSObject's
  `bind:toObject:withKeyPath:options:` (a KVO observer of the key path, through to a collection
  in it; one-way, falling back to KVC as Apple's), `unbind:`, `infoForBinding:` (every option the
  binding understands, NSNull where unset), `exposedBindings` (Apple's per-class lists, plus
  `exposeBinding:` and what's bound), `valueClassForBinding:`; value transformers by name or object;
  NSEditor registration (a binding being edited tells the bound object `objectDidBeginEditing:`, and
  commits or discards when asked). The controls: text fields (value, with placeholders shown as the
  placeholder string and `NSConditionallySetsEditable`; textColor), checkboxes and radio buttons
  (state, multiple values as mixed), sliders (value, min/maxValue), `NSControl`'s enabled
  (`enabled2`... ANDed) and `NSView`'s hidden (`hidden2`... ORed) and toolTip, editable, font;
  pop-up buttons (content, contentValues, contentObjects, `NSInsertsNullPlaceholder`,
  selectedIndex/Object/Value/Tag, an extra item for a selection they don't list); text views
  (attributedString, pushed on their text notifications). Controls give their value before their
  action (`-[NSControl sendAction:to:]`, now also called by cells without an action), text fields
  when editing ends or, with `NSContinuouslyUpdatesValue`, as they change. `NSController.m`:
  `NSController` (editors, commit, discard), `NSObjectController` (content, the selection proxy
  `_NSControllerObjectProxy` whose keys can be observed, add/remove, objectClass, prepareContent,
  canAdd/canRemove, validation, contentObject binding), `NSArrayController` (arrangement by sort
  descriptors and filter, automatic rearranging, Apple's selection rules for setting content,
  rearranging, inserting and removing, add/insert/remove and selectNext/Previous with Apple's
  deferral, contentArray, selectionIndexes, sortDescriptors and filterPredicate bindings, an
  observable `arrangedObjects` proxy), `NSUserDefaultsController` (the shared one, a values proxy
  bindable as `values.key`, initial values, applying immediately or saving and reverting); nib keys
  for all of them, and `NSNibBindingConnector` (NSBinding, NSKeyPath, NSOptions,
  NSPreviousConnector); the nib decoder reads `NS.boolval` numbers. `NSFontManager.m`: the shared
  manager over CoreText (fonts, families, members as `[name, face, weight, traits]` with AppKit's
  0-15 weights and faces from the typographic subfamily, read from the font's own tables), picking
  a family member by traits and weight, converting to and from traits, sizes, families, faces and
  weights, the action and its target (`changeFont:`, `currentFontAction`, `addFontTrait:`,
  `modifyFont:` tags), the Font menu as Apple builds it; `NSFontPanel.m`: a Finch-look panel of
  family, face and size lists converting fonts as Apple's does. `finch-appkit-bindings-test`
  (names, NSObject and control bindings both ways, options, pop-ups, editing and commits, text
  views, both controllers, the defaults controller on a private suite, a nib of bound controls,
  NSFontManager on Liberation Sans and Inter) prints the same against Apple's AppKit and Finch's on
  the host; the October 9 follow-up below records the VM result. Table and column bindings
  are covered in the tables entry below; `NSTreeController` and outline view bindings in the
  October 12 entry. Tree controllers in full, browsers and Core Data in the December 26 entry. Not yet: collection view bindings, validation alerts, display patterns,
  font bindings beyond `font` (fontBold, fontSize...), the font panel's collections and effects,
  font collections kept on disk; Apple's `convertWeight:` quirks with italics and light faces are
  not copied.
- 2026-10-09: Auto Layout and storyboards. As on macOS, constraints live in a private
  `CoreAutoLayout.framework` (`userland/CoreAutoLayout`; current version 34) that Foundation
  weak-links and re-exports symbol by symbol (`userland/Foundation/CoreAutoLayout.reexports`, the
  classes and functions Apple's Foundation re-exports that Finch has), so apps binding
  `NSLayoutConstraint` from Foundation find it; it links Foundation upward and builds before it
  (against the SDK's Foundation stub, same install name). It holds `NSLayoutConstraint`
  (validation and exceptions with Apple's messages, priorities, identifiers, activation on the
  nearest common ancestor, nib coding with Apple's keys including `NSSymbolicConstant` NSSpace,
  and Apple's descriptions: spacing as visual format, `(LTR)`, `NSSpace(20)`,
  `NSLayoutAnchorConstraintSpace(8)`, names lists), `NSAutoresizingMaskLayoutConstraint`
  (Apple's per-mask recipe, `h=-&- v=&--` prefixes, private minX/minY attributes),
  `NSContentSizeLayoutConstraint`, the visual format parser (the whole language, alignment and
  direction options, Apple's error messages and caret positions), `NSLayoutAnchor` and its
  x/y/dimension kinds (all `constraint*` methods, system spacing, `_NSDistanceLayoutDimension`
  offsets), `_NSDictionaryOfVariableBindings`, and Finch's solver: the Cassowary incremental
  simplex written from the paper (`FinchLayoutSolver.c`), with a lexicographic objective (one row
  per priority, so 251 beats any number of 250s, and equal priorities settle on the L1 optimum, as
  Apple's), incremental add/remove, constant changes by the dual simplex (edit variables), and an
  ambiguity test. AppKit (`NSViewLayout.m`) runs it: one engine per layout root (a window's
  content view, or the top of a detached tree), variables per view and guide for its alignment
  rect, measured downward from its superview's top-left; autoresizing masks become constraints
  only once something under the root uses constraints, kept in step with frames (the classic
  autoresizing still runs first, as Apple's); intrinsic sizes become hugging/compression
  constraints with Apple's default priorities (250/750; controls hug 750 vertically, labels 251
  across); a root would keep its size just under 500, and a window grows or shrinks to what its
  constraints need, top left fixed; frames go out in `-layout`, top down, each edge rounded to the
  backing pixels (points outside a window), negative sizes shown empty; unsatisfiable required
  constraints are left out with Apple's "Unable to simultaneously satisfy constraints" log. Views:
  the constraint API, anchors, `NSLayoutGuide`, `fittingSize` (a separate solve at priority 50),
  alignment rects and baselines, content-size priorities and `*ContentSizeConstraintActive`,
  `updateConstraints`/`layoutSubtreeIfNeeded` passes, `hasAmbiguousLayout` (in windows, as Apple's),
  constraints dropped when a subtree leaves; `NSWindow`'s `layoutIfNeeded` and
  `updateConstraintsIfNeeded`. `NSStackView` (`NSStackView.m`) makes Apple's constraints (identifiers
  and priorities as measured: alignment at 260, gravity packing at 750 and 749.99..., edges at the
  stack's 249.99998 hugging, the fill, fill-equally, fill-proportionally, equal-spacing and
  equal-centering distributions through a shared dimension), gravity areas, custom spacing, hidden
  views detaching, and its nib keys. Storyboards (`NSStoryboard.m`): `.storyboardc` bundles
  (Info.plist's entry point, main menu and controller nibs; a scene owner with `sceneController`;
  `NSNibExternalObjectPlaceholder`s for the storyboard and, in a view's own nib, the segue
  templates), `NSStoryboardSegue` and the show/modal/sheet/popover/custom templates,
  `performSegueWithIdentifier:sender:` with `shouldPerform...`/`prepareForSegue:`, window
  controllers from window templates with their content controllers (through
  `NSIBUserDefinedRuntimeAttributesConnector`), `NSMainStoryboardFile` in `NSApplicationMain`. Hooks
  in the core, each a line or two: `NSView.m` (an `_finchLayout` ivar; frame, hidden, translates,
  superview and dealloc notifications; nib constraint keys; `needsLayout`/`needsUpdateConstraints`
  start YES, as Apple's; the old layout stubs moved out), `NSNib.m` (external placeholders),
  `NSWindowController.m` (storyboard keys, a storyboard controller's `loadView`),
  `NSApplication.m` (`NSMainStoryboardFile`). `finch-appkit-layout-test` (descriptions, validation,
  the visual format language and its errors, anchors, priorities, inequalities, multipliers,
  rounding, intrinsic sizes, baselines, guides, autoresizing masks, fitting sizes, windows sized by
  content, stack views in every alignment and distribution, a constraint nib and a storyboard
  compiled by ibtool) prints the same against Apple's AppKit and Finch's on the host and in the VM.
  Not yet: `exerciseAmbiguityInLayout` (does nothing), `constraintsAffectingLayoutForOrientation:`
  is Finch's guess, Apple's integralization of ties (exact .5 edges) and its per-view standard
  spacing for nib `NSSpace` (Finch uses 20 to the superview, 8 between siblings), right-to-left
  user interfaces, baseline alignment across a vertical stack, stack views' visibility priorities
  and delegate, storyboard references and embed segues,
  the creator blocks of `instantiateController...`. `NSPopover` and real storyboard popover
  presentation were added later on October 9 (see the container entry below).
- 2026-10-09: TextKit 2, in UIFoundation where Apple has it: `NSTextRange` and
  `NSCountableTextLocation`, `NSTextElement`/`NSTextParagraph`, `NSTextContentManager` and
  `NSTextContentStorage` (paragraphs made lazily, asking the delegate, kept across edits that don't
  touch them; Apple's enumeration rules and return values; the storage observed through
  `textStorageObserver`; setting `attributedString` lets the storage go, as Apple's), `NSTextLayoutManager`
  (fragments per paragraph made through its delegate and kept with their elements, their states,
  `ensureLayoutFor...`, invalidation, usage bounds, fragments by position and location, text
  segments of all three types and their options, rendering attributes, `NSTextSelectionDataSource`),
  `NSTextLayoutFragment` (frames, rendering surface bounds from the fonts' bounding boxes, drawing
  y-down into any context), `NSTextLineFragment`, `NSTextViewportLayoutController` (Apple's delegate
  order), `NSTextSelection` and `NSTextSelectionNavigation` (moves by character, word, line, sentence,
  paragraph and document in every direction, extending, deletion ranges, clicks, granularities, as
  measured), and `NSTextContainer`'s `textLayoutManager`. The text layout manager lays text out with a
  private `NSLayoutManager` of its own over the same `UIFTextLayout.m`, so TextKit 1 and 2 place every
  line alike (`UIFTextKit2.h`). Shared layout fixes found on the way: line offsets are glyph positions
  (kerning moves the glyph, not half of it), centred and right-aligned lines are placed without their
  trailing whitespace, and a container archives its layout manager (and that its storage)
  unconditionally, as Apple's. `NSTextView` is on TextKit 2 as on macOS 26 (`-initWithFrame:`, nibs and
  archives, which hold TextKit 1 objects and are converted, `+scrollableTextView` and friends, the field
  editor), TextKit 1 with `+textViewUsingTextLayoutManager:NO` or a TextKit 1 container; asking it or its
  container for `layoutManager` switches it to TextKit 1 with Apple's notifications. Both systems edit,
  move and measure alike (the view asks TextKit 2's layout engine TextKit 1's questions); a TextKit 2 view
  draws through its viewport's layout fragments and mirrors its selection in `textSelections`.
  `finch-textkit2-test` (ranges, content storage, layout and line fragments, editing, segments, the
  viewport, navigation, TextKit 1 and 2 alike, drawing, text views, the switch, archives, a nib) prints the
  same as Apple's frameworks on the host. Not yet: text list elements and attachments' view providers,
  layout queues, estimated (non-contiguous) layout of long documents, vertical text, right-to-left
  navigation, `NSTextView`'s own use of `NSTextSelectionNavigation`, Apple's reported
  `selectionAffinity` (upstream after every selection change; Finch reports downstream, also in TextKit 1).
- 2026-10-09: nib support Image Capture's storyboard needed (`docs/design/IMAGECAPTURE.md`):
  `NSSplitViewItem -initWithCoder:` (Apple's keys: behavior, view controller, and holding priority,
  thicknesses and collapsing when not the behavior's defaults), `NSToolbarItem -initWithCoder:` (label,
  palette label, tool tip, title, image, view, target and action, tag, enabled, autovalidates, bordered,
  navigational, visibility priority, min and max sizes), and Apple's private `NSToolbarFlexibleSpaceItem`,
  `NSToolbarSpaceItem` and `NSToolbarSeparatorItem` that nibs archive for the standard items.
- 2026-10-09: copying an `NSCustomImageRep` now keeps its drawing handler alive for the
  copy, so freeing the original and copy no longer releases the same handler twice.
  `NSFontEffectsBox` lets nibs that name the font panel's effects bar, including Stickies',
  load it as a plain `NSBox`; it does not add the effects controls. The
  `finch-appkit-bindings-test` comparison also matched Apple's in the VM.
- 2026-10-09: tables, outlines and collections. `NSTableView` (`NSTableView.m`): columns, Apple's
  geometry (rows of `rowHeight` plus the intercell height, columns padded by half the intercell width with
  6 at the outer edges of full-width, inset and source-list tables, inset and source-list tables inset 10
  at the sides, 5 above and 10 below the rows; group rows 28, 19 or 25 tall), the frame fitting the
  columns and rows and at least the clip view less its insets, column autoresizing in all six styles when
  the clip view changes width (only if the columns filled the table or no longer fit, each column held to
  its limits), `sizeToFit`/`sizeLastColumnToFit`, hidden and moved columns; the selection as measured
  (programmatic selection ignores the delegate and the multiple-selection flag, a set past the last row is
  ignored, `selectAll:`/`deselectAll:` ask `selectionShouldChangeInTableView:`, the selected row is the last
  selected, row and column selection exclude each other, inserted rows move it silently, removed selected
  rows deselect with a notification, a view-based table's `reloadData` clears it); `beginUpdates`
  insertion, removal and moves (only inside it for cell-based tables, raising Apple's exception);
  `noteNumberOfRowsChanged`, `noteHeightOfRowsWithIndexesChanged:`; sort descriptors (the data source told
  of changes, a header click sorts by the column's prototype or reverses it), indicator images, the
  highlighted column; prepared cells; cell-based drawing (background, alternating rows, selection, grid,
  the columns' cells) and editing through the field editor (double click, Return, Tab to the next
  editable column); view-based tables: row views and cell views for the visible rows (every row outside a
  window), made in Apple's order (row view, then each column's view, then its object value, then
  `didAddRowView:`), a reuse queue, prototypes archived in nibs (`NSTableViewArchivedReusableViewsKey`, a
  nested nib each) and `registerNib:forIdentifier:`; clicks (Command and Shift), drags, arrow keys, the
  action and double action. `NSTableColumn` (`NSTableColumn.m`, with `NSTableHeaderCell`),
  `NSTableHeaderView` (`NSTableHeaderView.m`: titles, the sort indicator, sorting and column selection by
  click, resizing by the trailing edge), `_NSCornerView` (no corner with overlay scrollers, as Apple's),
  `NSTableRowView` and `NSTableCellView` (`NSTableRowView.m`). In a scroll view the header goes in a clip
  view of its own across the top, and the content clip view's top inset grows by its height (content at
  the top stays at the top): two hooks in `NSScrollView.m`'s `-tile` and `-reflectScrolledClipView:`.
  `NSScrollView` also adjusts its content insets as Apple's does under a full-size content window's title
  bar and toolbar: in the window's layout pass, after its frame or window changes or
  `automaticallyAdjustsContentInsets` is turned on, it takes a top inset of how far it runs above the
  window's `contentLayoutRect` (and no others); insets set by hand stand until the next such change, and
  the clip view's insets are the scroll view's plus a table's header.
  `NSOutlineView` (`NSOutlineView.m`): the rows of the expanded tree (children asked for as items expand
  and kept until reloaded), levels, parents and child indexes, 13 per level of indentation, the disclosure
  triangle 13 wide before the indented cell, the outline column growing and shrinking with the deepest
  visible level, expanding and collapsing with Apple's order of questions and notifications (collapsed
  children remembered and expanded again with their parent), selected items kept selected as rows move,
  hidden ones deselected with a notification, insertion, removal, moves and reloading of items.
  `NSCollectionView` (`NSCollectionView.m`): sections and items from the data source, items from
  registered classes and nibs for the visible elements (frames rounded to the backing pixels), a reuse
  queue, supplementary views, selection as measured (programmatic selection ignores `selectable` and tells
  the delegate nothing, `selectAll:`/`deselectAll:` tell it, reloading clears it), clicks; the older API
  (content, item prototype, a grid of the prototype's size, `selectionIndexes`). Layouts
  (`NSCollectionViewLayout.m`): attributes, `NSCollectionViewFlowLayout` (uniform items in a grid spread to
  the edges with the same spacing on every line, items of different sizes in lines spread to the edges but
  the last, centred across the line, headers and footers, insets, both directions, delegate metrics) and
  `NSCollectionViewGridLayout` (columns at the minimum width, items stretched to the maximum size and to the
  visible height, a fixed number of rows scrolling sideways). Bindings: a column's `value` to
  `arrangedObjects.key` binds the table's content, selection indexes and sort descriptors to the same
  controller and gives the column a sort prototype; the table's own content, selectionIndexes,
  sortDescriptors and rowHeight bindings; cell views show their row's object for `objectValue.key`
  bindings (`NSKeyValueBinding.m`'s machinery, no change to it). Nib keys for all of them (`NSTvFlags` bits
  worked out from ibtool's output). `finch-appkit-tables-test` (columns, geometry in every style, selection,
  edits, autoresizing, scroll views, view-based realization and reuse, outlines, flow and grid layouts in a
  window's layout pass, the older collection view, bindings, a nib with cell- and view-based tables, an
  outline, a collection view and bound columns, scroll views under full-size content windows' bars)
  prints the same against Apple's AppKit and Finch's on the
  host and in the VM; `finch-appkit-tables-window-test` clicks, Shift- and Command-clicks, arrows, sorts, resizes,
  edits, expands and selects through the window server and samples the drawing (compare with
  `appkit-tables-window-test.expected`). Drag and drop followed (`NSTableViewDragging.m`,
  `NSCollectionViewDragging.m`; December 27 below). Not yet: reordering columns by dragging, column autosave, floating group rows, automatic row heights,
  hidden rows, table animations, Apple's half-point
  rounding of uniformly autoresized columns and of grid items, the grid layout's switch to sideways
  scrolling when rows overflow, and section collapsing.
- 2026-10-09: full-size content windows (`NSWindowStyleMaskFullSizeContentView`, as Image Capture's):
  the content fills the frame and Finch's title bar and toolbar row are drawn over it by an overlay
  view (`FinchTitlebarView`), honouring `titlebarAppearsTransparent` and `titleVisibility`;
  `contentLayoutRect` leaves the title bar and toolbar out, as Apple's does. Window templates attach
  the toolbar archived under `NSViewClass`; a toolbar uses the nib's items for the identifiers its
  delegate names, and asks a delegate set after it was first shown. Image Capture now shows
  its title bar and toolbar; the toolbar is empty without a device, as on macOS. Scroll views'
  automatic space below these bars is covered in the tables entry above. Still missing:
  Apple's unified toolbar style (title and items in one 52-point row). This change also added
  `finch-app-test`'s `screenshot:PATH` step; the AppKit comparison tests and window-server
  tests still matched.

- 2026-10-09: the colour panel and column browser. `NSColorPanel` (`NSColorPanel.m`) has a
  shared panel, target/action and colour-change notifications, alpha and continuous changes,
  an accessory view, attached colour lists, and Finch-drawn wheel, RGB sliders and palette.
  Setting the same colour again does not send another change. Active `NSColorWell`s follow
  panel changes; opening another well without exclusive activation keeps the panel's colour,
  and closing the panel deactivates its wells. The list of active wells does not keep them
  alive. `NSColorPicker` provides the base picker API. Other colour-space modes use the RGB
  controls for now. Not yet: external picker plug-ins, an eyedropper, colour dragging, or a
  separate CMYK, grayscale and HSB slider interface.
  `NSBrowser` and `NSBrowserCell` (`NSBrowser.m`, `NSBrowserCell.m`) support item delegates
  and both older cell delegates: the browser makes rows for a passive delegate, or asks an
  active delegate to fill its `NSMatrix`. They load and reload columns, preserve selected
  items on reload, track leaf rows, support a custom root, string and index paths, multiple
  selection, column titles, width limits and saved widths, horizontal scrolling, arrow keys,
  basic type select, column resizing and variable row heights. Item delegates have no matrix,
  as on macOS. Nibs decode the browser and cell settings with Apple's keys. Finch draws the
  columns, selected rows and leaf indicators itself. Not yet: drag and drop, cell editing,
  preview and header view controllers, full type select, or exact Apple font and drawing sizes.
  The standalone `appkit-color-browser-test.m` comparison matched all 22 lines against Apple's
  AppKit and Finch's on the host, including an ibtool-compiled nib. Its reusable sections are
  also part of `finch-appkit-containers2-test`. Browser content-width conversion depends on
  the host's scrollbar preference; the combined test checks the sum of the two widths rather
  than one preference's split. `appkit-color-browser-render-test.m` uses view hit tests and
  mouse events to select `/Folder/B`, then writes browser, wheel, palette and RGB-panel PNGs.
  It passed on the host; the browser, wheel and palette images were visually checked.
- 2026-10-09: animation and Touch Bar state. `NSAnimationContext` (`NSAnimationContext.m`)
  keeps the same current-context object through nested groups, saves and restores the outer
  duration, timing, implicit-animation flag and completion handler, and queues completion
  callbacks after a group closes. A changes block that throws still closes its group. Views,
  windows and constraints have cached animator proxies and animation dictionaries; proxies
  hold weak targets. (Since 2026-12-27 they animate. As Apple's, windows, constraints, views'
  bounds and views new to their window take each value on the way; other views have their new
  frame, alpha or hiding at once and only show the way there, a new size by stretching the
  view's own drawing. Not yet: `frameRotation`, which Finch doesn't draw, and the fades of
  added and removed subviews.) `NSAnimation` has timed progress, curves,
  progress marks and delegate calls; `NSViewAnimation` changes frames and handles basic
  fade-in/fade-out visibility. Not yet: linked start/stop triggers, `NSAnimation` archives,
  full alpha fades, or separate-thread blocking behavior.
  `NSTouchBar` and its items (`NSTouchBar.m`) keep their identifiers, settings, templates and
  delegate-made items. Responders make a bar when first asked and keep it. Standard space
  items, custom views, groups, popovers, buttons, sliders, colour pickers and steppers expose
  their state. Bar archives keep the template set, identifiers and customization arrays;
  item archives keep the identifier and visibility priority, using keys checked against host
  archives. The bar delegate and action targets are weak. There is no Touch Bar hardware display,
  system customization palette or popover presentation; some item archives and the scrubber
  and candidate-list interfaces remain incomplete.
  `finch-appkit-misc2-test` matched all 26 lines against Apple's AppKit and Finch's on the
  host. It covers nested context identity and restored settings, deferred completion,
  zero-duration animator changes, four curve values, Touch Bar lookup, defaults and saved
  settings, plus the gesture, accessory, material and help checks below. This test does not
  establish timed animation drawing or Touch Bar presentation.
- 2026-10-09: gestures, help text, visual effects and slider accessories.
  `NSGestureRecognizer` (`NSGestureRecognizer.m`) attaches to a view, moves between views,
  and holds weak targets and delegates. Recognizers on the clicked view and its ancestors
  receive the event.
  Click, pan and press recognizers handle mouse events; magnification and rotation recognizers
  accept the corresponding events. Views expose their recognizer lists, and window event
  delivery forwards events to them. Recognition is basic: full conflict handling between
  recognizers, dependencies between them and trackpad gesture recognition are not complete.
  `NSHelpManager` attaches, returns and removes attributed help text and keeps the context-help
  mode flag. It does not open Help Viewer, search help books or register them.
  `NSVisualEffectView` keeps its material, blending mode, state, mask and emphasis settings,
  decodes and saves those settings, and draws a solid background. It has no background blur;
  its default `allowsVibrancy` is false, as measured on the host. `NSSliderAccessory` keeps its
  image, enabled state and behavior. Explicit handler and target/action behaviors work;
  automatic step/reset behavior has no link to a slider yet. The 26-line host comparison
  above checks gesture defaults and attachment/removal, an accessory handler call, visual
  effect defaults, and help text storage/removal. No VM result is recorded for these new
  colour/browser, animation, Touch Bar and gesture checks here.
- 2026-10-09: named assets. `NSAssetCatalog`, `NSImage` and `NSColor` use Finch's CoreUI
  reader for compiled `Assets.car` catalogs, bundle lookups, and the tested appearance and
  scale variants. `AssetsTest.app`, built from Finch's fixtures with `actool`, matched all
  486 result lines against Apple on the host after excluding the framework-path line.
  The comparison covers named lookups, sizes, colour values and decoded pixels. Reads of
  five installed apps' catalogs also matched `assetutil` for the names, properties and sizes
  of 70 colour and 141 image renditions. This does not establish every bitmap codec or
  private CoreUI drawing call; raw JPEG and HEIF pixel comparisons were not part of that
  installed-app check. See [Asset catalogs](ASSETS.md) for the reader, fixtures and limits.
- 2026-10-09: more controls and cells. `NSSearchField`, `NSSearchFieldCell` and
  `NSSearchToolbarItem` add search and cancel buttons, recents and search actions.
  `NSComboBox` and its cell hold an item list or ask a data source, keep the selection and
  provide completion. `NSTokenField` and its cell edit represented objects as tokens, ask
  delegates for display text and completions, and handle typing and deletion. `NSDatePicker`
  and its cell keep dates and ranges, expose the styles and elements, and provide field,
  calendar and clock editing. `NSPathControl`, its cell, component cells and path items keep
  URL components and clicked items in both styles. `NSSwitch`, `NSComboButton`, `NSMatrix`,
  `NSForm` and `NSFormCell` add switch actions, a button with a menu, cell grids and labelled
  fields. These controls draw in Finch's own style and support the tested editing, actions,
  delegate calls, bindings, archives, accessibility answers and nib settings.
  `finch-appkit-controls2-test` matched all 730 body lines against Apple's AppKit on the host,
  excluding the first line that names the loaded framework. It includes an ibtool-compiled
  nib; text widths that depend on the font are not compared. Apple's search button is as wide
  as its image rendered for the main screen (15 points on a 2x screen, 16 on a 1x one, which
  also moves small and mini fields' text); Finch follows its main screen's scale, and the test
  prints the geometry as on a 2x screen so the host's displays don't change it. The Finch-only
  `appkit-controls2-render-test.m` checks token typing and deletion, switch and combo actions,
  the lifetime of a clicked path item, date arrow keys, opening the calendar, changing months,
  choosing a date and clicking the clock. Its PNG was visually checked. These are actual
  input and drawing checks, not only stored-property tests.
  Not yet: an end-to-end path drag through the shared view drag-session code. Path source
  and drop delegate methods exist, but that complete flow is unverified. The combo dropdown
  uses `NSMenu`; visible-item and scroller settings are kept but do not provide a separate
  scrolling combo list. Token completion calls its delegate automatically, while the
  suggestion menu opens through the Complete command.
- 2026-10-09: more containers. `NSPopover` (`NSPopover.m`) presents a child window with a
  pointer to its anchor, supports all four edges and content-size changes, and asks its
  delegate about closing. Application-defined, transient and semitransient behaviors use
  event monitors for dismissal: transient popovers close on clicks outside them, semitransient
  ones only on clicks in their anchor's window (as `NSPopover.h` describes), both on Escape. A
  content view controller's `preferredContentSize`, when set, sizes the popover each time it is
  shown, as Apple's does. View controllers present and dismiss real popovers;
  storyboard popover segues preserve their anchor, edge and behavior. `NSDrawer` uses child
  windows with edge placement, size limits, delegate calls and nib settings. Both transitions
  happen at once; popover detachment and animated presentation are not implemented.
  `NSGridView`, `NSGridRow`, `NSGridColumn` and `NSGridCell` use layout guides and constraints
  for content sizing, placement, spacing, padding, merged cells, hidden rows and columns,
  custom placement constraints and row/column changes. They decode nibs, but do not try to
  reproduce Apple's private constraint objects. `NSPageController` keeps selected objects,
  asks its delegate for controllers, switches views and keeps navigation history. Page
  swipes and animated transitions are not implemented.
  `NSRuleEditor` supports rows and nested groups, selection, delegate choices, row controls
  and predicates. `NSPredicateEditor` and `NSPredicateEditorRowTemplate` add common typed
  comparisons and compound predicates, matching and copying templates, and row editing.
  The full Cocoa bindings row model and all specialized predicate templates are not covered.
  `finch-appkit-containers2-test --windows` matched all 78 body lines against Apple's AppKit
  on the host, excluding the framework-path line; neither run wrote to stderr. It covers
  grids, rule trees, predicates and templates, page selection and history, popover geometry,
  close veto and notification order, drawers, the colour/browser sections above, and two
  compiled nibs. The native popover comparison used macOS WindowServer access so its screen
  placement was real. The ordinary run without `--windows` has 64 body lines; it finds the
  nibs next to the executable or in `/usr/local/share/finch`.
  The Finch-only container render test ran a 1000-by-800 headless window server at scale 2,
  wrote grid, predicate-editor and popover PNGs, and clicked the row-add button. It also sent
  mouse events and Escape through `NSApplication` to test each popover behavior and dismissal
  after clicks in its parent or another window. The three images were opened and checked;
  grid text, predicate controls and the popover pointer were readable. In the VM,
  `finch-appkit-containers2-test` (with its two nibs from `/usr/local/share/finch`) prints the
  same 64 body lines as Apple's AppKit on the host (checksum 652695619).
- 2026-10-09: remaining planned work from this AppKit pass. The earlier plan also named
  `NSSharingService`, `NSSharingServicePicker` and `NSSound`. They have no implementation
  here yet. The inherited work included a host sound-defaults probe and a class/import
  survey, but no sound or sharing-service source. `NSSharingServicePickerTouchBarItem`
  only keeps its item settings; it does not supply a working share sheet or sharing service.
  Sound loading and playback, sharing-service discovery and execution, and their UI still
  need separate work. The completed controls, containers and support classes above do not
  mean that every item in that earlier plan, or AppKit as a whole, is finished.
- 2026-10-10: `NSSharingService` and `NSSharingServicePicker` (`NSSharingService.m`). Finch's
  services are those it can perform itself: Copy (the items onto the general pasteboard),
  Open (URL items, each through NSWorkspace) and Email (a `mailto:` URL with the
  recipients, subject and the items' text as the body, offered when an app handles
  `mailto:`). `+sharingServiceNamed:` answers nil for services with no Finch counterpart
  (AirDrop, Messages, the photo apps). The picker shows its services as a menu at the rect,
  asks its delegate for the list and for each service's delegate, reports the choice
  (or nil when the menu closes without one), and gives `standardShareMenuItem` the same
  menu as a submenu. SwiftUI's ShareLink drives it; the copy round trip was checked through
  the pasteboard. (NSSound came later: `NSSound.m`.)
- 2026-10-09: AppKit's Swift overlay. Apple compiles AppKit's Swift half
  (module AppKit) into AppKit.framework, and Swift apps import it from there
  (TextEdit imports `CGRect.fill(using:)` and `CGRect.frame(withWidth:using:)`).
  `AppKitOverlay.swift` is Swift's historical open overlay
  (`stdlib/public/Darwin/AppKit` at `swift-5.2.5-RELEASE`, Apache 2.0 with the
  Runtime Library Exception): `NSApplicationMain(_:_:)`, the rect fill, frame and
  clip extensions, `NSEvent.SpecialKey`, `IndexPath(item:section:)`, the colour
  and image literals, `NSSound.beep()`, `_AppKitKitNumericRawRepresentable`
  (window levels, layout priorities) and the AppKit error codes. `build.sh`
  compiles it like Apple's overlays: resilient, `-import-underlying-module`,
  linking only the Swift libraries it uses (`swiftCore`, `swiftCoreFoundation`,
  `swiftObjectiveC`), so it never pulls Metal's or Core Image's overlays in.
  TextEdit's imports now all resolve against `build/root`
  (`tools/check-imports.py`). Apple's overlay has 4,660 Swift exports; Finch's
  has 293 (`tools/check-swift-parity.sh`). Apps also import diffable data
  sources, `NSView.Invalidating`, text suggestions, `NSMenuItem.sectionHeader`,
  `NSCursor.frameResize` and the AppKit attribute scope
  (`AttributeScopes.AppKitAttributes`), which come later.
- 2026-10-09: the find bar. `NSTextFinder` (`NSTextFinder.m`) runs every
  `NSTextFinderAction` against its client: show and hide the bar, next and previous
  (case-insensitive, wrapping), set the search string from the selection, replace,
  replace all (in the selection too) and select all. The search string lives on the find
  pasteboard, as on macOS. The bar is `NSTextFinderBarView`, Apple's class name, 32 points
  tall, with a replace row when asked for. `NSScrollView` tiles it above or below the
  content (`findBarPosition`). `NSTextView` answers `performTextFinderAction:` and the
  older `performFindPanelAction:` through a finder of its own, so TextEdit's Find menu
  works. `finch-textfinder-test` matches Apple's run.
- 2026-10-09: rulers. `NSRulerView` and `NSRulerMarker` (`NSRulerView.m`) match Apple's
  defaults and thicknesses: a 17-point rule, 15 points for a horizontal ruler's markers,
  the baseline where the rule meets the markers, and an exception when markers are added
  before a client view. Units are registered by name (Inches, Centimeters, Points, Picas,
  and `registerUnitWithName:`), and the default follows the locale. Hash marks and labels
  are drawn in client coordinates from `originOffset`. Markers drag through the client
  methods, and a removable marker pulled off the ruler goes. As on macOS, `NSScrollView`
  floats its rulers over the content's top and leading edges and insets the clip view by
  their thickness, with the scrollers below. `NSTextView`'s ruler shows the selected
  paragraph's head, tail and first-line indents and its tab stops over a 30-point format
  bar (alignment, line spacing). Dragging changes the paragraphs, and a click adds a tab.
  A text view in a clip view now takes the visible size as its minimum and fills it, as
  Apple's does. `finch-ruler-test` matches Apple's run, except for the inset that Apple's
  scroll pockets add, which Finch doesn't have.
- 2026-10-09: text blocks and tables, in UIFoundation. `NSTextBlock`, `NSTextTable` and
  `NSTextTableBlock` (`NSTextBlock.m`) keep Apple's values and their types. They archive
  with Apple's keys (`NSParam<n>`, `NSValueTypes` with the vertical alignment in its top
  bits, `NSNumCols`, `NSTableFlags`, `NSRowNum`...), and blocks are equal only to
  themselves. Layout (`UIFTextLayout.m`) puts paragraphs inside their blocks' margins,
  borders and padding. A table's cells share its columns and stand side by side, and a
  row is as tall as its tallest cell. `NSLayoutManager` answers the block rect queries and
  draws block backgrounds and borders. `NSAttributedString` finds the ranges of blocks,
  tables and lists, and item numbers. `NSTextStorage` fixes attributes as Apple's does:
  text with no font gets Helvetica 12, characters the font can't show get CoreText's
  fallback, and a paragraph takes its first character's style. The fixes are done
  quietly, so they don't widen the edits that delegates see. `finch-textblock-test`
  matches Apple's run. Next: RTF tables.
- 2026-10-09: RTF tables. The reader builds `NSTextTable` and `NSTextTableBlock`s from
  `\trowd` row definitions (cells' padding, borders, backgrounds, vertical alignment; the
  table's borders, spread over its rows) and `\intbl`, `\cell` and `\row`. The writer lays
  tables out as Apple's does, row definitions included, and `\colortbl` now holds Generic
  RGB values, as Apple's does. Both match Apple's byte for byte in `finch-rtf-test`.
  `NSTextView` switches to TextKit 1 for text with blocks, as Apple's does, so TextEdit draws
  tables with their backgrounds and borders.
- 2026-10-12: outline views bound to a tree controller and type select. A column's value
  binding to a tree controller's `arrangedObjects.key` binds the outline view's content,
  selection index paths and sort descriptors, as Apple's does (the content alone can be
  bound too). The items are then the controller's nodes, expandable unless leaves, and a
  row's object is its node's represented object: what bound columns show and edit, and
  what a view-based row's cell views hold. Selecting rows sets the controller's index paths;
  the controller's selection selects the rows, expanding the items above them, and
  survives inserts, removals and sorting. Unbinding keeps the rows until a reload. Clearing
  a tree controller's sort descriptors now leaves the arrangement as it is, as Apple's does.
  Type select (`NSTableViewTypeSelect.m`) in tables and outlines: keys typed within about
  1.2 seconds of each other (wall-clock) grow the search, every visible column's string
  counts (the delegate's, the cell's, or a cell view's text field's), matches ignore case
  and diacritics, a new search starts after the selected row and wraps, and the delegate
  can refuse a key, give the strings or do the search. `finch-outline-bindings-test` and
  `finch-typeselect-test` match Apple's on the host and in the VM.
- 2026-10-12: what Apple's Digital Color Meter needed of AppKit. Windows post
  `NSWindowDidChangeOcclusionStateNotification` a moment after they come on or go off
  screen, and `occlusionState` follows it (the app samples only while visible). As
  Apple's, a view updates its layer instead of drawing unless its class overrides
  `drawRect:` (Finch's own controls draw, so they answer NO), and `layer.contents` may
  be an NSImage. The standard colours (`blackColor` and the rest) are one immortal
  object each, as apps keep them unretained and release them later. Setting a control's
  value invalidates its intrinsic size; a text field has no intrinsic width only when
  editable (a scrolling label keeps its own); `setBordered:` and `setBezeled:` clear
  each other on cells, but not on button cells. A custom-class view from a nib is
  decoded in full first, then the app's class takes its subviews, constraints and
  settings (its internal constraints were lost). `finch-appkit-compat-test` matches
  Apple's on the host and in the VM.
- 2026-10-15: first AppKit API gap pass. Added local text import and edit helpers, glyph,
  text-alternative and list values, collection updates and a table diffable source,
  plus print settings and panel state and pasteboard file-wrapper, URL and color
  support. The API audit moved from 35 missing classes and 94 missing methods on
  existing classes to 30 and 49. All six requested host comparisons pass. Printer
  discovery, spell suggestions and panels, dictionary bindings, image-rep drawing, Core Data documents,
  Core Image images, touch, OpenGL, movie and speech support, Writing Tools and calls
  backed by closed Apple services remain out because Finch lacks the service or
  drawing and storage work needed to match Apple's behavior.
- 2026-10-15: second AppKit API gap pass. `NSPrinter` answers the legacy table and
  paper queries with Apple's no-printer values; Finch does not discover printers or
  read PPDs. `NSSpellChecker` can forget a learned word and applies Apple's tested
  autospace rule for closing punctuation. Its suggestions, candidate requests,
  correction panels and inline predictions still need a spell service. `NSAttributedString`
  adds word-boundary line breaks, calls CoreFoundation for hyphenation (Finch has no
  hyphenation dictionaries yet), and adds the old `NSMutableAttributedString` data and
  URL readers. `NSFileWrapper.icon` keeps a copied image. The AppKit-only
  `NSItemProvider` source geometry and preferred-size properties return zero; Finch does
  not connect them to a drag source or derive sizes from image representations yet.
  `NSDictionaryController` turns a mutable
  dictionary into key-value pairs, supports included and excluded keys and localized
  labels, applies its initial key and value on insertion, and writes pair edits back to
  the dictionary. The audit is now 28 missing classes and 20 missing methods, down from
  30 and 49 before this pass. `finch-appkit-gaps-test`, `finch-appkit-core-test`,
  `finch-appkit-values-test`, `finch-appkit-text-test`, `finch-appkit-panels-test`,
  `finch-pasteboard-test` and `finch-appkit-bindings-test` all match Apple's host output.
  QuickLookUI still misses three classes and one method; Finch does not build PDFKit.
  The attachment path updater, full typesetter APIs, the system-managed insertion
  indicator, and cached, EPS and PICT image reps remain out because Finch lacks their
  attachment lifecycle, layout callbacks, rendering integration or image decoders.
- 2026-10-16: toolbar badges and view layout regions. `NSItemBadge` formats counts with
  the current locale, keeps text and indicator badges, and attaches to `NSToolbarItem`.
  Finch draws a small red badge over the item's image or custom view. `NSViewLayoutRegion`
  measures the safe area and the 20-point content margins within it; Finch's rectangular
  views have no corner insets for the corner-adaptation axis to adjust. The AppKit
  Swift overlay exposes Apple's `NSItemBadge` and `NSView.LayoutRegion` values over
  those Objective-C implementations. `NSSharingCollaborationModeRestriction` stores
  the disabled mode and its alert and recovery details, and supports secure coding and
  copying without needing the share service itself. The comparison tests cover badge
  values, mutable text, toolbar-item copies, region insets and guides, and secure sharing
  restriction archives.
  The API inventory now finds 14,714 of 18,585 items present; the Objective-C audit still
  has 24 missing classes and 20 missing methods.
  Full typesetter callbacks, window-backed cached images, EPS and PICT decoders, Core Data
  documents and OpenGL pixel buffers still need missing layout, image, storage or driver
  support. Spell suggestions and correction panels, font downloads, speech recognition,
  input servers, media library browsing, file authorization and account-backed sharing
  need Apple services Finch does not have. Writing Tools, Touch Bar interaction and touch
  tracking also need missing services or hardware.
- 2026-10-17: another API gap pass. The public API inventory now finds 15,937 of 18,585
  items present, down from 3,448 missing to 2,648: 800 more items available. AppKit now
  registers the public protocols used by clients, gives accessibility elements Apple's
  self-returning hit test, and adds a real `NSTextInsertionIndicator` view. Its default
  display mode follows Apple's automatic value until an app sets a mode; hidden and visible
  modes then track the view in a window. `NSMenuItemBadge` now encodes and decodes Apple's
  four JSON fields. The Swift overlay adds the 4-to-10-value `NSView.Invalidating`
  initializers, horizontal and vertical direction sets, column and row resize cursors, and
  the text attribute keys for underline, strikethrough, text effects, and related values.
  The new tests check those values against Apple's AppKit. They also keep protocol
  references in the test program, since those two protocols appear in Apple's runtime when
  a client uses them. The API coverage tool then reports 800 more items present.

  The full AppKit host run passed 29 tests. Two existing display-rounding cases remain
  listed as known differences. `appkit-containers2-test` still differs in the default
  thickness reported by `NSDrawer` (2 in Finch, 0 in Apple's run); this pass did not change
  drawer code. The AppKit behavior comparison checked 789 cases: 678 matched, 91 differed,
  and none crashed. The verified count stayed at 678 from the earlier run. Broad defaults
  on plain `NSObject` were left out because Apple does not give those methods to every
  object; they also changed menu validation and editing behavior in Finch.

- 2026-10-27: pop-up button cells' state is their selected item's, with their numbers
  and string following it (the object value is the index) and natural alignment; tab
  views keep their tabs' position and border and derive their type from them; button
  cells' object values are booleans when on or off; cells refuse to compare with
  non-cells, `takeStringValueFrom:` refuses nil, text cells' sizes don't exceed the
  bounds given, the old floating-point formats pad with "_", and TIFF compression
  types have Apple's names, all as Apple's. `finch-appkit-edges-test` matches Apple's;
  the generated AppKit comparison went from 7457 to 7526 verified items (89.1%).
- 2026-10-27: combo-box cells aren't editable until a combo box makes them so;
  segmented controls scale images "none" by default, tag out-of-range segments -1
  and range-check selection with Apple's message; menus' insertion assertion and
  `menuZone` are Apple's. Pasteboards filter files and data (no filter services
  yet) and detect web URLs, searches, numbers, links, emails and phone numbers in
  their text; a PNG is offered under its legacy name and as TIFF, converted when
  read, as Apple's is. The generated AppKit comparison is at 7546 verified items
  (89.4%); `finch-appkit-edges-test` is 98 lines.
- 2026-10-27: text fields' text rectangles follow Apple's rule: a bezel insets 4
  points across and centres one line of text with 2 to 4 points above and below, a
  border insets 2 across, 3 above and 2 below, and a rounded field's title spans the
  field. The field editor sits on that rectangle with Apple's 2-point line padding, so
  text no longer moves right by 5 points when editing starts. Focus rings show only in
  the key window, and an empty search field says "Search" when it has no placeholder of
  its own, as Apple's do.
- 2026-10-27: the missing public classes. `NSTypesetter` and `NSATSTypesetter` (the
  shared system typesetter, as Apple's) keep the typesetter's settings and paragraph
  state and answer its questions from the text's attributes, while Finch's layout
  manager lays out the text; layout managers default to the 10.4 typesetter behaviour,
  as Apple's do. `NSPersistentDocument` keeps its document in a Core Data store (XML by
  default, Core Data reached at run time), saving, saving as (by migrating the store),
  saving to and reverting. `NSTouch`, `NSCachedImageRep`, `NSEPSImageRep` (no rep from
  EPS data, as on current macOS), `NSPICTImageRep` (measured only), Writing Tools'
  coordinator, context, preview and animation parameters (Writing Tools reported
  unavailable), `NSWorkspaceAuthorization` (through Finch's authorization service),
  `NSAlignmentFeedbackFilter`, `NSBackgroundExtensionView`, `NSFontAssetRequest`,
  `NSMediaLibraryBrowserController`, `NSMovie` (nil, as since 10.15),
  `NSSpeechRecognizer` (hears nothing), `NSTextCheckingController`, `NSInputServer` and
  `NSOpenGLPixelBuffer` are present (`finch-appkit-classes-test`). `NSOpenGLLayer`
  draws through QuartzCore's `CAOpenGLLayer`.
- 2026-10-27: rich text and images on the pasteboard. A rich text view copies RTF (and
  RTFD when its selection holds attachments) with plain text, and pastes RTF, RTFD,
  HTML and plain text, keeping fonts and colours; a plain view pastes their characters.
  Its readable and writable types are Apple's lists under the old names, and nothing is
  writable without a selection. `NSImage` writes TIFF and reads any image type or an
  image file named on the pasteboard (`initWithPasteboard:`, `readObjectsForClasses:`),
  and image reps answer `canInitWithPasteboard:`/`imageRepsWithPasteboard:` with their
  old pasteboard names, `NSPICTImageRep` registered as Apple's is
  (`finch-pasteboard-rich-test`). Also from the generated comparison: a cell's image
  is kept apart from its value (setting one leaves the other, as Apple's), cells show
  numbers and dates in the user's locale (∞, grouping, full dates), controls without a
  cell keep their alignment, continuity and action mask, tab views and segmented
  controls refuse items and indexes they don't have, rulers need a client view for
  markers, `propertiesToUpdate` answers only inside `menuNeedsUpdate:`, a separator box
  has no content view, views' default focus ring is exterior, a column's maximum width
  lowers its width, empty selection-range arrays raise, layout managers refuse
  containers they don't hold, a drawer's edge before it opens is its axis's maximum,
  and a menu representation is told its menu. CoreText reports a system font face's
  weight and bold trait (semibold and heavier are bold, as Apple's) and fonts' family
  class, so bold survives an RTF copy.
- 2026-12-26: the controllers in full. `NSTreeController` (`NSTreeController.m`) arranges
  its content in proxy nodes by its children, count and leaf key paths, sorts, selects by
  index path, inserts, removes and moves nodes, observes its model, and is decoded from
  nibs (`finch-tree-controller-test`). The object, array and tree controllers fetch from
  a managed object context: entity name, predicate, sort descriptors, lazy fetching,
  objects made and deleted in the context (`finch-controllers-coredata-test`). Outline
  views (view- and cell-based) and browsers are bound to a tree controller by content,
  selection index paths and sort descriptors, and follow it as it changes
  (`finch-outline-tree-test`, `finch-browser-bindings-test`). `NSPersistentDocument` saves
  under another name or type with any store, reverts, undoes and closes as Apple's; Core
  Data contexts undo, and stores migrate between types (`finch-persistent-document-test`).
  Known differences: how often `arrangedObjects` and selection notifications repeat; an
  outline keeps its row selection when sort descriptors are cleared (Apple's view-based
  one loses it); a browser shows a selected branch's column after its content changes;
  things that raise or abort in Apple's (ordered-set content, a lazily fetching object
  controller) work.
- 2026-12-26: another API gap pass. Menus select items by `selectionMode` within a group of
  the same target and action, and palettes are made as Apple's, though Finch lists them as
  rows with colour dots rather than side by side. The Swift overlay has the typed messages
  for `NSWorkspace`'s and `NSApplication`'s notifications, `@ViewLoading`, `@WindowLoading`,
  resize cursors' positions, asset symbols' images and colours, and `Transferable` images,
  colours and sounds, so AppKit now links CoreTransferable and DeveloperToolsSupport (built
  first). The old C functions (window lists, `NSDrawBitmap`, OpenGL's options, alerts over
  a window) are there, and pasteboard items detect what their text looks like. Tests:
  `finch-appkit-swift3-test`, `finch-appkit-small4-test`. Not yet, of what is public: symbol
  effects, detected values and the rest (all below).
- 2026-12-26: symbol effects on image views (`NSImageViewSymbolEffects.m`, over Symbols).
  Bounce, pulse, breathe, scale, appear, disappear, wiggle, rotate and the replace
  transitions animate, with speed (half to double), repeat counts, delays and continuous
  motion. Durations, sizes and curves follow measurements of Apple's; the arriving half of
  a replacement grows from half its size, solid from the start. State behaves as Apple's:
  an effect put on without animation only leaves its scale or hides the symbol, removing a
  type stops its motion but keeps that state, removing all clears it, and images that aren't
  symbols have no effects. The view redraws at 60 Hz only while something moves and can be
  seen. macOS has no completion handlers or contexts for these methods; those are UIKit's.
  Since 2026-12-27 effects move a symbol's layers one after another, as Apple's do unless
  asked for by whole symbol: a mark, badge or slash before what it is on, the front before the
  back. `NSSystemImages.m` marks the layers of its glyphs and draws them apart; variable colour
  runs through a signal's or a speaker's waves and the dots of an ellipsis, filling up or one
  at a time, and back. When each layer starts, how far it goes and how long it takes are
  measurements of Apple's. These still differ: draw on and draw off fade as appear and
  disappear do (what Apple's does for symbols without drawing data); magic replace always uses
  its fallback; one run of variable colour fades back to full, where Apple's jumps. Tests:
  `finch-appkit-symbol-effects-test`, `finch-appkit-symbol-effects-swift-test` (both against
  Apple's) and `finch-appkit-symbol-motion-test` (Finch's window server).
- 2026-12-27: lines are as tall as on macOS in the system's fonts. Cells round a system font's
  descent up to 21 points (an 11 pt label is 14 tall, not 13), which other string drawing
  doesn't; text styles' lines aren't rounded, their leading goes between lines when it isn't
  asked for, and a tight style's draws the lines after the first up. A label's cell size keeps
  its fractions, its frame is rounded up to pixels, and its intrinsic size is its text's,
  without the two points on each side (it was four points too wide in Auto Layout). Views
  don't clip what they draw to their bounds in programs linked with the macOS 14 SDK or later,
  but for clip views and table rows. Test: `finch-text-metrics-test`, against Apple's.
  Differences: `drawRect:` is asked only for the part inside the bounds, where Apple's passes
  the larger rectangle; an empty bezelled field is a point off at 9, 16.5 and 19 to 21 points.
- 2026-12-27: buttons are as large as on macOS. A push button's height is its control size's,
  whatever its font; the flexible, circular and badge bezels go around their text; each bezel
  has its own room beside the title and between it and an image, tall images are made smaller
  to fit, and a title without a border has two points on each side. Baselines for layout, the
  old toolbar styles' alignment insets and pop-up buttons' heights are Apple's too. Test:
  `finch-appkit-button-metrics-test`, against Apple's. A title with a line break in a push
  button is measured on two lines cut to one; Apple's joins them at the smaller sizes.
- 2026-12-27: text fields' suggestions (`NSTextSuggestions.m`: the list under the field, its
  keys and clicks, the completion after what was typed), the spell checker's correction
  indicator, `decodeNXColor`, a layout manager's older `showCGGlyphs:`, CloudKit shares in item
  providers (in Finch's own format), `#Preview` (kept, not shown; traits have no effect), and
  the AppKit attribute scope's last keys. Tests: `finch-appkit-suggestions-test`,
  `finch-appkit-small5-test`, against Apple's. Open: inline predictions and Writing Tools; a
  layout manager's own drawing doesn't go through an overridden `showCGGlyphs:`.
- 2026-12-27: the keyboard's way through a window. A window that shows for the first time finds
  its key view loop (top down, then from the left) and focuses the first text field, text view,
  date picker or table with columns, unless it was given an initial first responder; other
  controls are key views only with full keyboard access. A field says that its editing ended
  whether anything was typed or not, with the text movement, and keeps its text selected after
  Return, and after Tab with nowhere to go; a value set meanwhile shows in the editor, which stays.
  Difference: `setEditable:NO` ends the editing. Test: `finch-appkit-focus-test`, against Apple's.
- Left out for now, without stubs: Quartz Composer (deprecated since macOS 10.15; of the
  system's apps only Photo Booth imports it) and QuickLookUI's old generator calls.
- 2026-12-26: detected pasteboard values, over DataDetection: `detectedPatterns`,
  `detectedValues` and `detectedMetadata` in Swift on `NSPasteboard` and `NSPasteboardItem`,
  and the Objective-C methods now give `DDMatch` objects as Apple's do. Only the first item
  is looked at, and only its plain text (its file, for the content type); anything else gives
  Apple's error, an empty pasteboard gives nothing, and a number is whatever the text starts
  with. Every pattern is detected (since 2026-12-27; how is in SMALL-FRAMEWORKS.md). Test: `finch-pasteboard-detection-test`, against Apple's.
- 2026-12-27: what a file manager needs of AppKit (Files, [FIELDWORK.md](FIELDWORK.md)). A press on one of
  several selected rows or items leaves them selected, so that they can be dragged together, and
  selects that one alone if they aren't. Collection views have the arrow keys (extending with Shift) and
  the rubber band. In a drag Option, Control and Command narrow what the source allows, unless it
  says otherwise. A menu item's Backspace is the typed Delete key, and Shift tells apart items
  whose key has no upper case. Template images take the colour of the text beside them, and labels
  and templates in a selected row that of the selection. A unified toolbar holds the window controls
  and the title in its band. `NSWorkspace` reveals files through Launch Services. The icons are
  Fieldwork's (`IconServices/FinchIconArt.h`). View-based tables no longer draw for ever: they
  tile before drawing only when a size has changed (`appkit-tables-window-test` counts). Tests:
  `finch-filemanager-test` through Files on the window server.
- 2026-12-28: segmented controls, date pickers and colour wells have macOS's sizes at each control
  size, extra large included (`swiftui-forms-test` compares them inside SwiftUI's). `NSView` and
  `NSWindow` answer the dragging destination's methods themselves, as on macOS (no operation,
  prepared, not performed); a drag session only goes to a destination that has an implementation of
  its own.
- 2026-12-28: windows with tabs show them: a row under the title bar (`FinchTabBar` in `NSWindowTabbing.m`) with
  a close button on the tab under the pointer, a plus when something answers `newWindowForTab:`, a menu, and
  accessibility; `toggleTabBar:` shows it for one window. Not yet: dragging tabs, and the tab commands
  macOS adds to an app's Window menu. Key equivalents with Control and no Command work (Control-Tab). A letter typed in
  an open menu goes to the item whose title begins so. A field chosen again while it is edited keeps editing, and
  Return in a field without an action presses the window's default button. A table or collection that
  outlives its clip view stops watching it (it could crash). `NSWorkspace` answers for Finder with the file viewer, puts a chosen
  default app first and sets one (`setDefaultApplicationAtURL:…`); every app answers Apple's `activate` event.
  Tests: `finch-filemanager-test`.

- 2026-12-28: `NSWorkspace`'s centre tells of volumes that mount, unmount, will unmount and are renamed, and
  `unmountAndEjectDeviceAtPath:` / `AtURL:error:` work, with macOS's notes and errors (compared on a disk image).
  Quick Look's panel has its keys (Space, Escape, arrows) also when its preview could take the keyboard.
- 2026-12-28: tabs are dragged: along their row, out into a window, into another window's row; Escape puts one back.
  A window that prefers tabs, or any when `AppleWindowTabbingMode` is "always" (in full screen by default), opens
  as a tab of the main window's kind. `NSWindowsMenu.m` puts into an app's menus what macOS does: the windows, by title, in the
  Window menu; the tabs' commands there and Show Tab Bar in View, once a window can have tabs; Close Tab, Close Window
  and Close Other Tabs while the key window has some. It leaves out what the app has itself. `addWindowsItem:title:filename:` and
  the calls beside it work. Choosing a tab no longer gives the keyboard to another window. Open: Show
  All Tabs and the overview; tabs' accessory views; the marks for edited and minimized windows in the list; Minimize
  All, Zoom All and the window placement items macOS adds. Unlike macOS, the tabs' commands are always before the list of windows.
  Tests: `finch-appkit-tabs-window-test`.

## 2026-12-28: the title bar

A titled window has, as Apple's, a container over the content's top with the title bar's view
in it, and the close, minimise and zoom buttons in that, so an app can hide, disable, move or
retarget them (`standardWindowButton:`) or go up from one to the bar. Buttons side by side are
drawn as Fieldwork's one cluster. What the app moved goes back when the window's size changes.
`performClose:`, `performMiniaturize:` and `performZoom:` click the button. A window whose style
has none of the three has no buttons. A represented URL puts its icon before the title, which
can be dragged. Accessories at the sides are as tall as the title bar; those at the bottom start
four points taller than it, whatever their view's height was, and then follow the view's; the
window's frame stays and the content gives way. `contentLayoutGuide` says it belongs to the
frame view, and is solved with the content view. All measured on macOS 26
(`appkit-titlebar-test`, compared). Open: the path menu of a click on the title with Command,
`fullScreenMinHeight`, the icon's appearing only under the pointer.

## 2026-12-28: tool tips

`FinchToolTips.m`. As Apple's, each tip is a tracking area with options 0x1081 owned by
`NSToolTipManager`: a view's `toolTip` covers its bounds, `addToolTipRect:` its rect. It shows
1.5 seconds after the pointer comes in (`NSInitialToolTipDelay`, in milliseconds), 18 points
below the pointer, for ten seconds, or until the pointer leaves, a button or a key goes down, or
the app is left; within 0.4 seconds of one going, the next shows at once. Segments, tab view
items, table headers, matrix cells and toolbar items have tips of their own; so have links and
`NSToolTipAttributeName` in a text view, and menu items while they are highlighted. The look is
the theme's, and no line is wider than 300 points (Finch's own choice). Open: a cell-based
table's `tableView:toolTipForCell:…`, and expansion tool tips.

## 2026-12-28: print operations

A print operation asks its view for the number of pages once, then for each page's rectangle as it prints it; it prints
the chosen pages only, and knows its `pageRange`. With `canSpawnSeparateThread` it prints on a thread of its
own and tells its delegate there, as on macOS: each thread has its own current operation and context. WebKit prints that
way. `print-operation-test` compares it with macOS's, saving to a file. There are still no printers: the panel saves a PDF.
