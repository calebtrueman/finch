# PDFKit

Finch's PDFKit is an Objective-C framework built on Finch CoreGraphics, CoreText and
AppKit. It uses manual retain and release, like the nearby frameworks. The build uses
the macOS 26.4 SDK headers for declarations, then installs only Finch's implementation;
it does not copy SDK headers, module maps or API notes into the source tree or Finch
image. No Apple framework binary or closed implementation code is included.

`PDFDocument` reads PDFs from data or a file URL. It exposes pages, metadata, page
permissions, outlines, search results and selections. `PDFPage` reads page boxes,
rotation and annotations, draws through CoreGraphics and makes thumbnails. The
asynchronous find calls scan a page at a time and post the document and page
notifications as they go.

## Views

`PDFView` holds a scroll view whose document view is in the pages' points; the scale factor
is the scroll view's magnification. `_layout:` gives every page its place for the mode,
direction, box, margins, book and right-to-left settings, with macOS's numbers, and all
conversions, scrolling and drawing use those places. Changes to the document's pages lay it
out again. Going somewhere puts the page's top, or the destination's point, at the top of the
view and keeps the place left for `goBack:`. The view takes the mouse and keys itself, so
subclasses can too: it selects text by characters, words and lines, follows links, presses
buttons, edits text fields and choices, and opens notes. Overlay views are asked for when
their page comes into view. Printing puts one page on each sheet.

`PDFThumbnailView` shows thumbnails in columns that scroll, follows and leads its PDF view,
selects several pages, and moves, takes and gives pages by dragging.

Where Finch differs on purpose:

- Facing pages read from the right are mirrored. Apple's swaps their places, so pages of
  unequal widths overlap. In a book's last row Apple's left page is a margin too low.
- `goBack:` returns to the very place left. Apple's loses the margin above a page.
- Changing to a horizontal layout stays at the current page. Apple's goes to the first.
- `rowSizeForPage:` in the continuous modes is the row's own height.
- `PDFActionResetForm` gives text fields their default values.
- `drawPage:toContext:` is called on the main thread, once for each page drawn.

## Text

`PDFText.m` follows a page's text operators with their matrices, spacing, fonts and
colours, into forms too, so each character knows its place. Characters come from the
font's Unicode map, or its encoding and glyph names. Glyphs on one baseline make a line;
a gap of half the font's space is a space, and spaces are never doubled. A line drawn
later goes before one it stands above. A line that reads from the right is turned round,
with the left-to-right words in it kept. Selections are ranges of that text, with one box
for each line: they are found from points (the nearest line, then the middles of its
characters), from rectangles, by words and by lines.

Where Finch differs on purpose:

- Character indices count line breaks, as the page's string does. Apple's skip them, so
  they are off by one more on each line.
- A backwards search ends. Apple's (26.4) goes on for ever.
- An empty selection has no pages, and a selection's string and ranges are never stale
  after it is extended.
- The ff, ffi and ffl ligatures are spelled out like fi and fl, so words with them are found.
- Numbers between a right-to-left and a left-to-right word stay with the latter.
- A selection is drawn where the page is, also on a turned page.
- Columns drawn out of order stay in the order they were drawn in. Apple's sometimes puts
  the left one first.

## Annotations and forms

`PDFAnnotation` keeps its dictionary's values under their keys and answers every public
accessor from them, as macOS does: the types' own properties, form fields and their
states, borders, actions, destinations, appearance characteristics and popups. An
annotation is drawn from its appearance stream when the file has one, and otherwise by
`PDFAnnotationDrawing.m`. A page's `drawWithBox:toContext:` puts the box's corner at the
origin and turns the page, as `transformForBox:` says.

## Saving

`PDFWriter.m` copies the original objects and writes only what changed anew, with the
public CGPDF calls, zlib and CommonCrypto. It writes added, moved, removed and turned
pages, pages drawn by a subclass, page labels, outlines, attributes, annotations with
their appearance, form fields, burnt-in annotations, and AES-128 encryption with
passwords and permissions. An unchanged document is given back byte for byte.

Where Finch differs on purpose:

- An annotation nobody changed keeps its original dictionary; Apple's rewrites them all.
- Apple's loses a push button's caption, `/NM`, the page labels and a remote go-to
  action's file when it saves. Finch's keeps them.
- `exchangePageAtIndex:withPageAtIndex:` works for a page that was just inserted, where
  Apple's raises.
- An image page whose media box is offset has its picture in the middle of the box.

## Tests

`pdfkit-test` compares search, links, an outline, saving and navigation with Apple's
framework. `pdfkit-annotations-test` compares every annotation type's values, drawing,
actions, saving and reading back, another program's file, page changes, drawing by
subclasses, burning in and passwords. Text that is drawn is compared only by its rough
place, because the fonts are not the same. `pdfkit-text-test` compares the text, lines and places
of pages written by hand with every text operator and kind of font, and every way to
select and find. `pdfkit-view-test` compares PDFView's defaults, nib keys, every mode's
layout, scale, navigation, points, actions, drawing hooks, overlays and clicks, in windows
that are never shown.

## Open

- `PDFView`'s menu has no Look Up, Translate or Search; `enableDataDetectors`,
  `inMarkupMode` and `greekingThreshold` are kept but change nothing.
- Notes open as plain text, and signature fields can't be signed.
- The write options `SaveImagesAsJPEG`, `OptimizeImagesForScreen` and
  `SaveTextFromOCR`, and `PDFPageImage`'s compression quality, have no effect.
- `selectionForRange:` gives nil where Apple's gives an empty selection.

Quartz's umbrella framework re-exports the top-level PDFKit binary, as the SDK does.
The build order places PDFKit after AppKit and before Quartz.
