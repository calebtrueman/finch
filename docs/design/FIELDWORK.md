# Fieldwork: Finch's design language

An interface inspired by precision instruments, printed materials and the physical
desktop. The computer is a tool, not a spectacle.

Someone sitting down at a Mac running Finch should see three things straight away:

1. This isn't macOS. It has its own visual identity.
2. This is a serious operating system: cohesive, efficient, carefully engineered.
3. It feels native to the hardware. Every interaction responds at once.

Fieldwork is not a copy of Aqua or Liquid Glass. Aqua was translucent liquid and
reflections, and recent macOS is layers of glass. Fieldwork is materials, structure,
typography and spatial relationships. Think Braun industrial design, vintage
scientific instruments, good printed paper, and a refined modern desktop. It isn't
retro, skeuomorphic, or aggressively minimal.

## Materials

| Material | Appearance | Used for |
|---|---|---|
| Canvas | warm, matte, faintly textured | the desktop, app backgrounds |
| Slate | solid, slightly raised, sharply defined | windows, panels, controls |
| Ink | high contrast, crisp type and geometry | text, icons, indicators |

Depth comes from very thin edge highlights, small differences in surface luminance,
and deliberate spacing. It doesn't come from heavy borders, big shadows, or gradients.
A window has a one-pixel outline, a faint highlight along its top edge, and a small
shadow that puts it about two millimetres above the desktop.

macOS 26's glass views (NSGlassEffectView and the private NSGlassView) draw as slate:
solid, with the outline and top-edge highlight, their corners no rounder than a
window's, and a tint as a light wash. Only the Classic theme draws a translucent
stand-in for Apple's glass.

## Colour

There are two appearances, each designed on its own rather than as an inversion of the
other. Neither uses pure black, pure white, or Apple's blue. The green nods to the
finch without making the system a green novelty. Colour is never the only sign of a
state.

| Token | Day | Night |
|---|---|---|
| Canvas (desktop, backgrounds) | chalk `#F0EFE9` | carbon `#181D1C` |
| Slate (window surfaces) | porcelain `#FAF9F5` | iron `#252C29` |
| Ink (primary text) | charcoal `#242925` | warm white `#EAEDE6` |
| Secondary text | graphite `#646C66` | silver grey `#9EA9A2` |
| Accent | botanical green `#3D7058` | fern `#8DD5A0` |
| Selection | pale sage `#D8E8DB` | evergreen `#344C3D` |

Contrast ratios (WCAG):

| Pairing | Day | Night |
|---|---|---|
| Ink on slate | 14.0 | 12.1 |
| Accent on slate | 5.5 | 8.3 |
| Ink on selection | 11.6 | 7.9 |

Day's graphite is a shade darker than the first draft (`#69716B`). That draft was 4.4:1
on chalk, just under the 4.5:1 that small text needs; the new value clears it. Slate is
only 1.09:1 against canvas in Day, which is deliberate: the outline and the top-edge
highlight carry the structure, not a tonal jump.

## Windows

- Top corners rounded 6 px, bottom corners 2 px.
- A 1 px structural outline and a faint top-edge highlight.
- A shallow shadow.
- The title bar merges with the app's toolbar.
- The key window has a thin accent-green edge mark.
- The window controls stay on the left, where Mac apps expect them: apps leave room
  for them and put their own items on the right. They are drawn as one compact
  Fieldwork cluster (close, minimise, zoom) in ink, not as coloured traffic lights.
  Their glyphs show at all times, so colour isn't needed to tell them apart.
- Behaviour is where Finch differs:
  - Windows dragged near each other show a thin magnetic alignment guide.
  - A modifier key shows layout zones.
  - Double-clicking the title bar fills the workbench.

  All of these are immediate, predictable and reversible.

Originality in design, familiarity in operation.

### Placing windows

`FinchWindowPlacement.m` decides where a dragged window goes; the window server draws
the marks over every window (`FWS_SET_GUIDES`), and drops them if the app goes away.

- **Guides.** Within 8 pt, a window's edges are held at another's edges, its centre at
  another's centre, and its edges at the workbench's from inside. A 1 px accent line
  runs along both windows. Windows more than 160 pt away to the side don't count.
- **Zones.** With Option down, the workbench shows its zones and the window takes the one
  under the pointer when it is dropped: the left and right thirds give halves, their top
  and bottom quarters give quarters, the middle gives the whole workbench. Zones have an
  8 pt gutter. The zone to be taken is outlined twice as thick as well as filled.
- **Reversible.** Escape during a drag puts the window back. A window dragged out of a
  zone, or zoomed again, has its own size again.
- **Double-clicking the title bar** fills the workbench, and again restores the window.
  The user's `AppleActionOnDoubleClick` (None, Minimize) is kept to.
- **Full screen** is everything below the Instrument Bar, which stays, as it holds the
  app's menus.

Classic drags windows plainly, as before.

## Controls

A control's body is a plate of slate: a thin ink outline, a highlight along its top
edge and a faint lip along its bottom one. Corners are 3 px; nothing is a pill, and
only things that turn or are chosen one at a time (dials, radio buttons, the help button)
are round. Sizes, baselines and tracking are what apps expect; only the drawing is
Fieldwork's.

| State | How it shows |
|---|---|
| Hover | the outline turns to graphite, and pointers and marks to ink; the fill stays |
| Pressed | the plate sits down: a darker fill, shade along the top, no lip |
| On, selected | a sage plate with a 2 px accent rule along its bottom, the text still ink |
| Default button | a plate of the accent with paper text |
| Focused | a 2 px accent ring with a 1 px gap inside it, so it shows on accent plates too |
| Disabled | everything at 45%, no highlight or lip |

- **Pop-ups** end in a ruled compartment: two solid pointers for a choice, one for a
  pull-down's menu. Steppers, combo boxes and combo buttons use the same pointers.
- **Segmented controls** are one plate ruled into segments. In mini ones the accent rule
  lies on the plate's outline, clear of the letters' tails.
- **Check boxes** fill with the accent and carry a square-cut tick, or a dash when mixed.
  **Radio buttons** are a ring around a dot.
- **Sliders** are faders: a narrow plate with an index line, over an ink groove whose
  part up to the knob is a thicker accent line. A round slider is a dial with a pointer.
- **Switches** are slots with a plate at one end; the plate's index line is lit when on.

Outlines of things with no words of their own (boxes, knobs, grooves) are at least 3:1
on slate and on canvas (`indicatorOutline`); a button's outline (`controlOutline`) may be
fainter, as its title identifies it. Hover shows only where a click would act: in the key
window, on an enabled control. A colour the app chose (`bezelColor`) is kept, with ink or
paper text, whichever reads better.

## The desktop: an L-shaped frame

- **The Instrument Bar** runs along the top. Its left side holds the active app's menus,
  as on macOS, so every Mac app's main menu works unchanged, including apps with no
  window open. The menus are set in Fieldwork type. Its right side holds the system:
  `FINCH`, the workbench (`01 / Development`), the clock, network and battery. Clicking
  the Finch mark opens the launcher and the system commands. Clicking the workbench
  shows a compact overview.

  - **Two owners.** A process of its own (`userland/shell/InstrumentBar`) draws the ends:
    the mark on the left; clock, network and battery on the right. The active app draws
    its menus in a window that is just the space between. When that process isn't there,
    apps take the whole bar and draw the mark and the clock themselves.
  - **Only what the system says.** The network is the primary interface's kind (`WI-FI`,
    `ETHERNET`, or its own name when it has no kind) with a lit lamp; with none it reads
    `OFFLINE` beside an empty ring. The battery is a cell and a percentage. A Mac without
    a battery shows none, and the time left is given only when the system has worked it
    out. Each opens a small menu with the rest: address and router, the charging state,
    the full date.
  - **The launcher** hangs at the corner of the frame, under both marks: a field, the
    apps by name, and the keys that work (arrows, Return, Escape). It takes the keyboard
    without taking the active app's place, and gives it back when it goes. Names that
    begin with what was typed come first, then those with a word that does.
- **The Rail** runs down the left edge, 48 px wide, and replaces the Dock. From the
  top, it holds:
  - the Finch mark;
  - pinned apps;
  - running apps (a slim line beside the icon, segmented for several windows);
  - the workbench switcher at the bottom.

  It doesn't magnify or float; it's part of the desktop's structure. It retracts for
  full-screen apps.

  - **Names** show at once beside the Rail, with the number of windows in the technical
    face. There is no delay to wait out and no fade.
  - **Pinning** is by place: above the rule is pinned, below it is only running. An app
    dragged above the rule is pinned where an accent rule shows; a pinned one dragged
    away is unpinned, and a label says so before it is let go. Escape gives up. Apps
    dropped from elsewhere are pinned too, and each app's menu has the same commands.
  - **Clicks** in the Rail don't make it the active app. A running app comes forward with
    its key window; one with no windows is asked to open one.
  - **Retracting** is by what is seen: when the active app's front window covers the
    Rail's place from side to side and down to the bottom. It slides out in 120 ms; the
    screen's left edge brings it back over the window until the pointer leaves.
  - It lists the window server's own clients, so apps of another login don't show.

Windows sit inside this frame like sheets on a drafting table. The wallpaper is free
to be beautiful, and the frame keeps Finch recognisable on any wallpaper.

## Logging in

On a system with a display (`WINDOWSERVER-DISPLAY.md`, "Which display") the first thing on the screen is
the login window, `userland/shell/LoginWindow`. The strip along the top has the mark and the
time, where the Instrument Bar will have them. In the middle is one sheet of slate:

- **The people** who can log in, by name, with the account's name in the technical face; the
  chosen one is a sage row. Accounts are the directory's: a uid from 501 on, with a shell.
  "Other User…", the last row, brings a field for the name of an account that isn't listed (root's isn't
  taken). It never says which of name and password was wrong.
- **The password**, a field that shows a dot for each character. The up and down arrows
  choose a person from it.
- **What was refused**, in words, in a place kept for it, so nothing moves or shakes. It doesn't
  say more than it should: a wrong password is a wrong password. From the fourth
  on, each takes a second longer to answer, up to ten.
- **Restart** and **Shut Down**.

The screen is in the chosen person's own appearance, Day or Night, and the desktop under it too. A
process that has become that person reads the setting, so root opens no file of theirs. For "Other User…"
it's the system's own.

What is typed isn't lost to a slow system. Keys pressed while a password is checked wait for the answer
(after a refusal they're typed in the emptied field, after a login they're forgotten), and those pressed
at a locked screen before the lock has a window wait in the window server for it. Both count as a password,
so no other app sees them.

Everything can be reached with Tab, whatever the keyboard settings say, and what has the
keyboard has an accent ring. A system with no account yet has the first account's form
instead: full name, account name, password twice, computer name. The account and the
computer are named after the person until someone names them otherwise. It's what
`finch-setup` does at the text console, by the same code, and whichever is finished first
makes the account.

The password goes to PAM's `loginwindow` stack, which is `login`'s but for what a text login
needs. Nobody is logged in without one unless `autoLoginUser` in
`/Library/Preferences/com.apple.loginwindow` names them, a file that only root may write; it counts
once each time the system starts, and leaves the login keychain locked.

**The keyboard's layout** is in the strip, left of the time, by its name: a password is typed blind, so the
window says what it's typed with. Its menu has every layout Finch has (U.S., British, French, German,
Spanish, Italian, Swedish, Dvorak), and Tab reaches it last. The one chosen here is the computer's
(`AppleCurrentKeyboardLayoutInputSourceID` of `com.apple.HIToolbox` in `/Library/Preferences`): the login window
starts with it, after a logout too, and so does everyone who hasn't chosen their own. In a session it's chosen in the
launcher's session menu, under Keyboard, and is the user's. At the lock it can be changed for
that once. Dead keys work in the password's field, which shows nothing of a waiting accent.

**The lock.** Lock Screen (⌃⌘Q, or in the launcher) covers the screen until the user's password is
given. The window server does the covering, at once and by itself (`WINDOWSERVER.md`, "The lock"); then the login
window's session process starts another, `loginwindow --lock`, which asks for the password on the same sheet,
with nobody to choose and no Restart. Only its exit with one status, after PAM's `screensaver` stack has said yes,
opens the screen. If it ends in any other way the screen stays covered and another one starts.

**Logging out.** The launcher's foot has the user's name, a button that opens a menu: Lock Screen, Log Out,
Restart, Shut Down (Tab goes to it from the field). Typing the beginning of one in the launcher finds
it too, after the apps. ⇧⌘Q asks to log out from anywhere, and with ⌥ it doesn't ask. The bar asks once; then the apps, frontmost first, get the quit
Apple event one after the other, and an app that takes over a second to answer comes
forward, as it's probably asking something. An app that says no, or hasn't answered in a minute, stops
it, and the bar says which; the apps behind it are left alone. When every app has quit, the bar asks
the login window for the rest: it ends `gui/<uid>` and what is left of the login's processes, and is
the login window again, or asks finch-init to restart or shut down. Without a login window behind it (a
window server started by hand), the launcher has none of this.

**Keeping the password in.** The field's bytes are in one buffer that is never paged out
and is cleared after each use. When the password is right, the process opens the user's session and
then replaces itself with a fresh one (`exec`) that never had it. It writes no core file, and
logs a refusal with the uid only. While any password field has the keyboard, secure event
input is on (`WINDOWSERVER.md`, "Secure input").

## Files

The file manager is **Files** (`userland/shell/Files`, `org.finch.Files`), an ordinary AppKit app that
uses only what any app could. It starts with the session (`org.finch.files`, a launchd agent), as it draws what is
on the desktop, and can't be quit; from the Rail, where it's first, it opens a window on the user's home.

```
+--------------------------------------------------------------+
| x - +  <  >   Projects                 [icons|list] (search) |
+-----------+--------------------------------------------------+
| PLACES    |  Name              Modified        Size   Kind   |
| Home      |  Drawings          Today, 14:02    --     Folder |
| Documents |  notes.txt         Yesterday       4 KB   Text   |
| Downloads |                                                  |
| VOLUMES   |                                                  |
| Finch     |                                                  |
| Trash     |                                                  |
+-----------+--------------------------------------------------+
| Home / Documents / Projects           12 ITEMS   41 GB FREE  |
+--------------------------------------------------------------+
```

- **One window, one folder.** Opening a folder goes into it; back, forward and up retrace the way.
  With Command down it opens in a window of its own.
- **The desktop** is the folder `~/Desktop`, shown below all windows without a frame. Its items stand in a grid of cells,
  from the top right down. One that is dragged elsewhere stays there, by its name; what is new takes the
  first free cell. Arrange By puts all in order once. All that can be done in a window can be done here, but folders open in a
  window. When the desktop has the keyboard, the accent line is on its upper edge, as on a window's.
  Volumes aren't on it: they are among the places.
- **Tabs** are a row under the title bar, in every app: cards of one width, the one that is shown joined to
  what is below it, with the accent on its top edge. A plus after them makes another. Command-T,
  Control-Tab and Command-W are as on macOS. A window with one folder has no row. A tab is dragged along the row, the
  others making way; pulled out of it, it's a window at once, under the pointer; over another window's row it's
  a tab there. Escape puts it back.
- **Go to Folder** (Shift-Command-G) takes a path from `/`, `~` or the folder shown. Tab completes it, and
  the folders it could go on to are listed as one types. A path to a file selects the file.
- **Places** are Home and the usual folders in it, Applications, the volumes, and the Trash. What is
  dropped on a place goes there. A tag is among them once it has been given; it shows what has it, below Home, and
  what is dropped on it gets it, and stays where it is. Its menu takes it away from there, not from the items.
- **Volumes** that can leave have an Eject button beside their name (also Command-E, and in the menu). Windows
  on one go Home when it's ejected. One that is in use stays, and Files says so; it never forces.
- **One Trash.** Each volume keeps its own, where macOS has it (`.Trashes/UID`), so that throwing away is quick and
  what is on a disk stays on it. The Trash shows them together, and empties them together.
- **The foot** says where one is, each folder on the way a button and a place to drop things, and
  counts what is shown and what is selected, in the technical face.
- **Two views**: a list, sorted by any column, and icons, with previews of pictures and documents.
  Names are shown whole, with their extensions; an app's is without.
- **Nothing is lost.** Moving, copying, renaming, tagging, making a folder and putting in the Trash can all
  be undone. An item that is replaced goes to the Trash rather than away. Only emptying the Trash is
  final, and it asks. What is in the Trash remembers where it was (Put Back, or Command-Backspace there).
- **Dragging** moves within a volume and copies to another; Option copies, Command moves, as on macOS.
- **Work that takes time** (a copy, a move to another volume) is one line above the foot: what, how far, and
  a button that stops it. The window stays usable. A stopped copy leaves no half of a file behind; one that ended with
  the app is cleared away when Files next starts, or when its volume comes back (each is noted, and the note
  locked while someone works on it). A name that
  is taken is asked about: Replace, Keep Both, Skip or Stop, for this one or for all.
- **Searching** looks for names in the folder and all below it, as one types, and shows where
  each was found. From three letters on it then looks into the files, for words that begin with what is typed; those come after
  the names, and the list says "in its text" beside where they are. In a small window the kind makes room for that. Hidden files are searched by name only. Escape goes
  back to the folder.
- **Tags** are macOS's own, on the item itself, so both systems see the same. Seven names have a colour and are a
  dot after the name; others are a ring. A tooltip names them, as colour alone doesn't say enough. They
  are given from the menu or typed, and a search for a tag's whole name finds what has it.
- **Get Info** is a small window per item: kind, size (a folder's is counted), where, dates, owner,
  permissions, tags, and what opens it, which can be chosen there for this one or for all like it.
- **Quick Look** (Space) follows the selection.
- **The keyboard does everything**: Return renames and Command-Down opens, as on macOS, whose other
  shortcuts it keeps. Tab goes from the places to the items, and what has the keyboard has an accent ring.

Other apps reach it by what macOS has for that: `NSWorkspace`'s `openURL:` of a folder and
`selectFile:inFileViewerRootedAtPath:` / `activateFileViewerSelectingURLs:`, and `open -R`. Files is the
default app for folders, and hears of items to reveal by the Apple event Finder has for it
(`misc`/`mvis`; `misc`/`slct` too). The global default `NSFileViewer` names another file viewer, as on macOS.
Whichever it is, Launch Services, Apple events, `NSRunningApplication` and scripts find it as `com.apple.finder` and
as "Finder", since that is what apps ask for. A document that Files is sent to open is opened in its own app.

## Settings

Settings (`userland/shell/Settings`) is one window: the panes on the left, a pane's rows on the right, each a
name and its control.

- **A pane keeps nothing.** It shows what the service that owns a setting says, asks that service for the
  change, and shows changes made elsewhere. What nothing in Finch acts on has no control: there's no switch
  that does nothing.
- A change is made when its control is used, with no button to save. Network is the exception: an address, a mask and
  a router are only right together, and an administrator is asked once for all of them. Its changes wait for
  Apply, or are put back; both buttons stay in sight, and what is wrong is said beside them.
- What belongs to the computer is changed by the system's own tools, which authd runs for an administrator
  (`System.m`). Settings itself has no rights that other apps don't have.
- What needs a password is asked for on a sheet, which stays until the answer is taken or it's cancelled, and says what is
  wrong with it.
- The keyboard reaches every control here, whatever is set for other apps, and what has it is brought into sight. The panes are
  Command-1 and on.
- It opens where it was left. Apps' links to macOS's panes (`x-apple.systempreferences:`) open the one that
  answers to it; a link to one Finch doesn't have opens Settings as it was.

| Pane | What it sets | Who owns it |
|---|---|---|
| Appearance | Day or Night, at once in open apps; the style of apps opened from then on; Reduce Motion | SkyLight (`SLSSetAppearanceThemeLegacy`), AppKit's `FinchTheme`, HIServices |
| Keyboard | the layout in use and those to choose from, which come first in the session menu; Tab to every control | Text Input Sources and the window server; AppKit (`AppleKeyboardUIMode`) |
| Sound | the devices sound goes to and comes from, their volume and mute | the audio server |
| Network | the services in use; an address from the network or by hand; name servers and search domains; the computer's name | configd, through `networksetup` |
| Accounts | one's own full name and password; new accounts, administrators' or not | OpenDirectory, and `finch-account-update` (`SECURITY.md`) |
| Default Apps | what opens web pages, mail, text, PDF, pictures, music and films | Launch Services |

## Workbenches

Workbenches are virtual desktops treated as named, persistent environments:
`01 / Development`, `02 / Research`, `03 / Creative`.

- Each remembers its window arrangement and its preferred apps.
- The current one shows in the Instrument Bar.
- The launcher, notifications and the file manager know about workbenches.
- Definitions are plain text files that can be versioned and shared.

## Typography

There are two families:
- **Interface:** Inter, the system font already.
- **Technical:** Fragment Mono, used for workbench names, shortcuts, counts and small
  status labels.

The contrast between the two gives Fieldwork its instrument feel:

```
Files
Home / Documents / Projects
12 ITEMS                     MODIFIED TODAY
```

Weights are Regular, Medium and Semibold. The interface doesn't lean on big headings.

## Icons

Icons are illustrated again, with discipline:
- consistent perspective;
- a restrained palette;
- distinct silhouettes;
- subtle material texture;
- no mandatory rounded square.

For example:
- the file manager is an archival folder;
- the terminal is a small instrument display;
- Settings is a machined dial.

The lineage is classic Mac OS, BeOS and NeXTSTEP, drawn as modern vectors. The finch
mascot appears in onboarding, setup, empty states and About, and nowhere else.

## Motion

Movement says what happened; it doesn't celebrate that it happened:
- Windows open in 120 ms (opacity and a small scale).
- Workbenches change with a short lateral shift and a crossfade.
- Menus appear at once, with a brief fade.

There is no bouncing, no jelly, and no liquid. Durations follow the user's settings,
and Reduce Motion turns them off.

## How it reaches apps

There are two interfaces:
- **The Finch shell:** the Instrument Bar, the Rail, the launcher, workbenches, the
  file manager and Settings.
- **The app interface:** the controls AppKit draws.

Finch's AppKit is Finch's own code, so unmodified Mac apps that use standard controls
take on Fieldwork without any change to the app.

| Mode | What it does |
|---|---|
| Fieldwork | the default: system colours, controls, menus and window frames are drawn in Fieldwork |
| Classic | Aqua-compatible colours and metrics, per app (`defaults write <app> FinchTheme Classic`) or everywhere; for apps whose custom drawing assumes Aqua, and for the comparison tests against Apple's AppKit |
| Theme files | any other theme: a plist of tokens (below) |

Apps always see the appearance names they know. Fieldwork Day reports as
`NSAppearanceNameAqua` and Night as `NSAppearanceNameDarkAqua`, so apps that branch
on the appearance still choose the right assets.

### Themes: Finch UI

A theme is a property list in `AppKit.framework/Resources/Themes/<Name>.plist`, or in
`~/Library/Themes/`. It holds:
- `colors`: a system colour name mapped to `{day, night}` hex values;
- `metrics`: corner radii, outline widths, control heights;
- `fonts`: the interface and technical families;
- `motion`: durations.

Anything a theme leaves out falls back to Classic. Fieldwork is the first theme. The
theme layer is separate from the shell, so other desktops can be built on Finch
without touching the compatibility stack.

### Choosing the theme

1. The `FINCH_THEME` environment variable. `tools/host-tests.sh` sets it to Classic.
2. The app's `FinchTheme` default.
3. The global `FinchTheme` default.
4. Otherwise, Fieldwork.

## Order of work

1. Theme tokens and system colours (Day and Night), and the theme switch.
2. Controls: buttons, pop-ups, segmented controls, check boxes and radios, sliders,
   fields, scrollers, tabs, menus.
3. The window frame: corners, outline, highlight, the control cluster, the key-window
   mark.
4. The Instrument Bar (today's menu bar, rebuilt).
5. The Rail, a shell process.
6. Files, the file manager.
7. Workbenches.
8. Icons and the mascot.

## Status

- 2026-10-09: the design language. Decided with the user: app menus stay in the
  Instrument Bar (left), and window controls stay on the left as a restyled cluster.
- 2026-10-09: tokens and the first drawing:
  - Theme file and switch. System colours resolve to Day or Night values from it.
  - Window frame: the window server shapes windows (6/2 pt corners, outline, shallow
    shadow, chalk desktop). The title bar has slate, the top highlight, the key
    window's green mark and the left control cluster.
  - Controls: the shared control colours are themed, so buttons, check boxes, radios,
    segmented controls and sliders take the accent, slate fills, ink outlines and
    small machined corners.
  - Instrument Bar: the menu bar is now the Instrument Bar. On the left, FINCH in the
    technical face, then the app's menus. On the right, the workbench and the clock.
    An open title is a sage plate with an accent rule.
  - Menus: slate sheets, whose lit row is sage with an accent tick.
- 2026-10-09: Night and scrollers:
  - `AppleInterfaceStyle` Dark gives apps DarkAqua, unless they ask for Aqua with
    `NSRequiresAquaSystemAppearance`, and AppKit draws it in Night's values. Views draw
    in their effective appearance.
  - Text with no colour in a text view is textColor, as on macOS, so TextEdit's text
    reads on iron.
  - Control text and glyphs come from the theme.
  - The window server's desktop is carbon under `FINCH_APPEARANCE=Night`.
  - Scroller knobs are slim graphite bars.
- 2026-10-27: tabs, focus rings and table headers:
  - Tabs are folder tabs: the selected tab is a slate card joined to the slate panel,
    its outline open at the bottom and an accent rule on top; the others are labels in
    graphite.
  - The field being edited, and a focused control, carry an accent ring inside their
    frame, only in the key window (as macOS shows focus).
  - Table headers are a slate strip with outline rules between columns and below; a
    pressed or selected column is sage. Night draws them in iron.
- 2026-12-27: every control in every state (`FinchLook.m`): buttons, pop-ups, segmented
  controls, check boxes, radio buttons, sliders, steppers, switches and combo boxes, in
  their sizes, Day and Night. `appkit-fieldwork-controls-test` reaches each state as a user
  would, and checks that it shows and that colours meet their contrast. Open: a
  segmented control takes no keys yet; date pickers, colour wells and level indicators
  have the colours but no hover of their own.
- 2026-12-27: placing windows: guides, zones, filling the workbench, and a full screen
  that can be left again (`appkit-fieldwork-windows-test`). A window hears when the pointer
  leaves it for another app's, menus close on a click in another app, an app that isn't
  active has no key window, and one app can bring another forward. Open: full screen has
  no animation, no space of its own and ignores the delegate's custom sizes; zones are
  for the main screen's workbench only; no keyboard way to place a window yet.
- 2026-12-27: the Rail shows names, pins by dragging and retracts (`rail-test`). It hears
  of changes from the window server instead of looking every second. Open: badges
  (`NSDockTile`), documents dropped on an app, no keyboard way in. The workbench numbers only remember the choice until workbenches
  exist.
- 2026-12-27: the Instrument Bar's process, with the launcher, which has moved there from
  the Rail (`instrumentbar-test`). Both processes are launchd agents of the user's session
  (`userland/shell/desktop.h`): they start with it, exit without complaint where there is no window server, end with it, and there
  is only one of each per window server. Reduce Motion and the other display settings are
  the user's (`NSWorkspace`), so the Rail doesn't slide with Reduce Motion on. Open: the
  workbench isn't in the bar until workbenches exist; the bar and the Rail keep the size
  the screen had when they started.
- 2026-12-27: the lock also comes after 20 minutes without input (`com.apple.screensaver`'s
  `idleTime` in seconds, 0 for never; the session menu's Lock After sets it), unless an app keeps the
  display on, and before the computer sleeps. The session's shortcuts are where the keyboard layout has
  Q, and follow a change of layout. `instrumentbar-test` tells the bar that the system will sleep, with
  power messages of the test's own (`power-messages.c`): the screen is locked before the bar allows it. Open: a real sleep hasn't been
  seen, as nothing sleeps in the VM.
- 2026-12-28: keyboard layouts (`userland/KeyLayouts`; `WINDOWSERVER.md`, "The keyboard's layout"), chosen in the
  login window and in the session menu (`keylayouts-test`, against Apple's `UCKeyTranslate`;
  `appkit-keyboard-window-test`). A menu over a window above the menus' level opens over it, and has that window's
  appearance. Open: a layout can't be removed from the list or previewed, the first account's form has no
  step of its own for it, and there are no input methods.
- 2026-12-27: Files, first version (`filemanager-test`, in a home of the test's own): both views,
  places, opening, new folders, renaming, moving and copying by drag and by copy and paste, duplicating, the
  Trash, undo, searching by name, Get Info, Quick Look, and showing files for other apps. For it AppKit's icons of files are
  drawn in Fieldwork's colours (`IconServices/FinchIconArt.h`), a unified toolbar holds the window's
  controls and title in one band, and tables and collections select and drag several items as on
  macOS. Open: the icons are the same by day and night.
- 2026-12-28: Files has tabs, tags and Go to Folder, chooses the default app, answers to Finder's name and
  clears away what a killed copy left (`filemanager-test`). For it AppKit draws a window's tabs, in every app
  that has them; menus go to an item whose title is typed; key equivalents with Control and no Command work.
  Open: colours for tags of one's own; Finder's scripting
  dictionary beyond `activate`, `open` and `reveal`.
- 2026-12-28: Files shows the desktop's items, ejects volumes, has a Trash per volume, undoes tags and has them among
  the places (`files-desktop-test`, with a volume of the test's own). For it Foundation knows each volume's Trash and unmounts
  through the disk service, and `NSWorkspace` tells of volumes that come and go (`FOUNDATION.md`, `APPKIT.md`).
  Open: the desktop is on the main screen only; no stacks or widgets; no renaming, erasing or formatting of volumes;
  servers aren't among the places before they are mounted.
- 2026-12-28: Files searches inside files, over Finch's Metadata (`CORESERVICES.md`, `coreservices-query-test`, `filemanager-test`).
  Open: there is no index, so a large folder takes as long as reading it; the words found aren't shown.
- 2026-12-27: the login window (`loginwindow-test`, over accounts of the test's own), and with it
  a session of launchd's for the Rail and the bar, `gui/<uid>` (`SERVICES.md`). Open: pictures of
  people; a hint after wrong passwords;
  input methods in the password; opening the last session's apps
  again; no switching between users. Unlike macOS: the question has no countdown, so nobody is logged out for not answering;
  apps are asked one at a time; and `/dev/console` stays root's, since a text login may be using it (the
  console user is in SystemConfiguration's store). `tools/vm/test-graphical-login.sh` covers PAM, launchd's
  domain, the console user and restarting, which the host can't.
- 2026-12-28: Settings, with Appearance, Keyboard, Sound, Network, Accounts and Default Apps (`settings-test`: by what the services
  say afterwards, with a network and people of the test's own; `settings-system-test`, in the VM, for the real one;
  `appearance-change-test`). Day and Night change in apps that are open. Left out, as nothing is
  behind them yet: displays (there's one size and one scale), contrast and transparency (Finch's own drawing has
  no other), an automatic change of Day and Night, key repeat, and an alert sound to choose. Network has no Wi-Fi, no IPv6 by hand, no proxies and no new services or order. Accounts can't be deleted, made an administrator's later, or given
  another person's password there.
