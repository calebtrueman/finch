# PDFKit

Finch's PDFKit is an Objective-C framework built on Finch CoreGraphics, CoreText and
AppKit. It uses manual retain and release, like the nearby frameworks. The build uses
the macOS 26.4 SDK headers for declarations, then installs only Finch's implementation;
it does not copy SDK headers, module maps or API notes into the source tree or Finch
image. No Apple framework binary or closed implementation code is included.

`PDFDocument` reads PDFs from data or a file URL. It exposes pages, metadata, page
permissions, outlines, search results and selections. `PDFPage` reads page boxes,
rotation and annotations, draws through CoreGraphics, makes thumbnails, and extracts
text. Text extraction reads each PDF font's Unicode map and uses CoreText for glyph
measurements. `findString:withOptions:` searches that extracted text. The asynchronous
find calls post the document and page notifications as they scan.

The current `PDFView` draws the selected page in an AppKit view. It supports page
navigation and history, display and scale settings, zoom, selection and printing.
`PDFThumbnailView` draws page thumbnails and marks the current page. These views do not
yet match every PDFKit layout mode, delegate callback or annotation interaction.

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
place, because the fonts are not the same.

## Open

- `PDFView` and `PDFThumbnailView`, as said above.
- The write options `SaveImagesAsJPEG`, `OptimizeImagesForScreen` and
  `SaveTextFromOCR`, and `PDFPageImage`'s compression quality, have no effect.
- `selectionForRange:` gives nil where Apple's gives an empty selection.

Quartz's umbrella framework re-exports the top-level PDFKit binary, as the SDK does.
The build order places PDFKit after AppKit and before Quartz.
