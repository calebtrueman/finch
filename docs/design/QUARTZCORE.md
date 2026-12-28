# QuartzCore (Core Animation)

Updated 2026-12-27.

Finch builds its own `QuartzCore.framework` from `userland/QuartzCore`. It uses
manual retain and release, like Finch's Foundation and AppKit. It does not use
Apple's QuartzCore binary or copy Apple's closed code.

## How it works

`CALayer` keeps a layer tree in the app process. It handles layer geometry,
contents, drawing, layout, actions and animation objects. Finch's AppKit tells
the view that owns a layer when its contents need a redraw. `renderInContext:`
draws a layer tree into a CoreGraphics bitmap. Shape, gradient and text layers
draw through CoreGraphics and CoreText. Replicator layers draw their copies.

### Animations

Finch has no render server: the process that owns a layer tree also animates and draws it.

- `CAPlay.m` is the clock. A commit, at the end of the outermost transaction or of the main
  run loop's turn, starts the animations added to trees that show (in a visible window, or
  a `CARenderer`'s). A 60 Hz timer, which runs only while something plays, has the views
  that show them draw again, and ends what is over: delegates, then keys, are as Core
  Animation's, and a transaction's completion block waits for its animations.
- `CAValues.m` works out the values: timing (begin, speed, offset, repeats, reversing, fill
  modes), from/to/by, keyframes in every calculation mode, along paths and with rotation,
  springs, groups, additive and cumulative animations, value functions, and key paths into
  points, sizes, rectangles and transforms. Transforms are taken apart to mix them.
- `presentationLayer` is a copy of the layer (`initWithLayer:`) with those values, as of the
  last commit. Windows draw animated layers as their presentation; an app's own
  `renderInContext:` draws the model, as Core Animation's.
- Changing an animatable property of a layer that shows adds the same implicit animation as
  Core Animation. A view's own layer changes at once unless an `NSAnimationContext` group
  allows implicit animation. Groups are transactions, so their handlers wait too.
- Layers have their own timing (`speed`, `timeOffset`, `beginTime`), and time converts
  between layers.

- A `CATransition` starts from a copy of the layer and its sublayers as they showed before the
  commit that adds it, kept as layers, not as a picture. Fade, move in, push and reveal go as
  Core Animation's: by the layer's size along its superlayer's axes, past its bounds, the new
  state fading in during the first half and the old one out during the second.
  `quartzcore-scene-test` draws each type on its way, in flipped layers too, with Core Animation's own
  renderer; the lines of `appkit-animation-window-test.expected` (a Finch window) say the same.
- One on a view's own layer takes what the view and its subviews draw with it. Windows draw
  views, not a tree of their layers, so what they were is a picture, made when the transition
  is added (`FinchCALayerPicture`), and AppKit draws them as they are now where
  `FinchCADrawTransition` says. The view draws the picture itself if nothing has changed since
  the window was drawn. If something has, the picture is out of the window, without the pixels
  that are the same with the view left out: what is behind it stays, as Core Animation's does,
  but for a trace in the view's translucent parts and smooth edges. A view's `-animator` does this for `replaceSubview:with:`
  and `removeFromSuperview` when the view has an animation for `subviews`, as macOS does (its
  headers promise more: adding a subview shows no transition there either).
- A replicator's copies are in space with each other, and in the space around it with
  `preservesDepth`: turned about its anchor point, sorted by depth, later ones above, and
  multiplied by its colour and offsets.
- `-renderInContext:` has no space, as on macOS: sublayers in their order, whatever their
  `zPosition`, and a replicator's copies without colours. A superlayer's `geometryFlipped`
  turns over what its `sublayerTransform` gives, not what goes into it.
- Tests: `finch-quartzcore-scene-test` (29 replicators against macOS's own pictures),
  `finch-calayer-test`, `finch-appkit-animation-window-test`.
- Layers show in perspective (`CAPerspective.m`). A transform or `sublayerTransform` with `m34`
  puts a layer's plane into its superlayer's by a homography, which CoreGraphics can't draw, so
  the layer is drawn into a bitmap and looked up from it, nine samples a pixel. Sublayers share
  a space, a `CATransformLayer`'s with those around it: the nearer cover the farther whatever
  moved them (`zPosition` or a transform), and layers that cross are cut where they meet.
  `doubleSided` counts.
  An app's own `renderInContext:` flattens 3D to its affine part, as Core Animation's does.

Not there, or different: `CADisplayLink` and the clock are run-loop timers, not tied to the
screen's refresh, and stop while the main thread is busy; a transition's Core Image `filter` has no effect.

### Showing another process's layers

A browser's GPU process puts its layer tree in a `CAContext` and sends the context's ID to
the app, which shows it in a `CALayerHost`. `CARemote.m` has both classes, `CASurface.m`
draws IOSurfaces, and the broker between them is a thread of the window server
(`userland/WindowServer/contexts.cpp`).

- **Finding a context.** IDs are random 32-bit numbers that the broker makes, unique in the
  system. As on macOS, any process of the session that knows an ID can show it, and an ID is
  still a context's after `invalidate`. An ID nobody has shows nothing, and the host isn't
  told that it doesn't exist. A process can subscribe to 4096 IDs at a time, which makes
  guessing slow but not impossible: treat an ID as a name, not a secret, as on macOS.
- **The way there** is Mach, not the window server's socket: IOSurfaces cross as Mach ports,
  and the sandboxes of Chromium's and WebKit's GPU processes allow looking up
  `com.apple.CARenderServer` but not a socket. The broker checks in under that name, and a
  server on another socket (a test's) under a name made from the socket's path.
  `FinchRSProtocol.h` has the messages.
- **A commit** describes the whole tree as it shows at that moment, a few hundred bytes a
  layer, and carries its surfaces. Animations are worked out in the context's process, whose
  60 Hz clock commits each step only while somebody shows the context. A layer in a transition
  goes with what it was and how far it is, and the depth of layers, transform layers and
  replicators goes too, so the host draws both as in the process itself. Contents that are
  IOSurfaces, or pixel buffers with one, go as they are and are never copied; an image is
  copied into a surface once. Shapes, gradients and replicators go as properties, so the host
  draws them at its own scale. Text, OpenGL and other layers that draw themselves are drawn
  into a surface at their `contentsScale`, again only when they change.
- **All or nothing.** A commit is sent when the outermost transaction ends (if several
  threads are changing the tree, the last one's). The host's process makes a new tree from
  it and swaps it in on its main thread, between two drawings. Contexts that changed together
  arrive together.
- **Pace.** The broker sends a process its next batch when it has taken the last one, and only
  the newest commit of each context, so a slow host skips frames rather than queue them.
  A host whose main thread is busy shows the old content. macOS's render server would go on.
- **Surfaces in use.** The context's process holds a use count on a commit's surfaces until
  the broker says it isn't the newest and nobody shows it. A host's process holds its own. So
  `IOSurfaceIsInUse` tells an app which buffer it may draw in, and counts go with a process
  that dies.
- **Drawing.** The host draws the tree as a sublayer below its own: the root's position, the
  host's bounds origin, transform, opacity and mask all count. Without `preservesFlip` the
  context has y up whatever is around the host; with it, the flip goes on inside. Several hosts
  can show one context, and a context can have hosts in it. One in itself isn't drawn twice.
- **Fences.** `createFencePort` makes a port of the broker's. A commit that carries a right to
  it, and the ones after it, wait until no other right is left, so commits of several contexts
  appear at once; after one second they appear anyway. `invalidateFences` passes the context's.
  A window's own layers don't wait for fences: they aren't in a `CAContext`.
- **Ends.** When a context is invalidated, or its process dies (its Mach port has no senders),
  hosts show nothing. When the last host goes, the surfaces go back to the app.
- **In one process** (`localContext`, or without a window server) the same description is made
  and read, without the broker.

What a host reads is another process's data, so every count, index and number is checked, and
a commit that doesn't parse shows nothing.

These parts are Finch's own reading, since macOS's couldn't be seen without capturing the
screen: what `preservesFlip` does, the fences' one second, and the context's `colorSpace`
(surfaces that name no colour space are taken to be in it). `secure`, `level` and
`inheritsSecurity` are kept but do nothing.

Not there: `CAMetalDisplayLink`, whose updates carry a drawable; SkyLight's
`SLSGetDisplayLink`; `addFence:`. What Finch's layers don't draw in a window either
(`contentsCenter`, shadow paths, filters) isn't sent.

`CAEmitterLayer` and `CAEmitterCell` keep their settings, but do not emit
particles. `CAMetalLayer` shows what Metal's software device draws; without a device
`nextDrawable` returns nil ([METAL.md](METAL.md)).

## OpenGL rendering

`CAOpenGLLayer` creates a CGL context and calls the subclass's drawing methods.
Finch's software CGL hook gives Mesa a memory-backed drawable. QuartzCore copies
those pixels into a CoreGraphics image and composites it with the other layer
contents. The hook is Finch's own; Apple's CGL has no such entry points.

`CARenderer` accepts a CGL context, draws its layer tree into a CoreGraphics
bitmap, then copies the bitmap into the context with OpenGL. It tracks the union
of requested update rectangles, but each render draws the full bounds. Its next
frame time is the current one while its layers animate, and infinite otherwise.

The renderer honors its CoreGraphics color-space option. The Metal texture and
Metal command-queue paths aren't there yet. The OpenGL
layer stores asynchronous and extended-range settings, but does not schedule
asynchronous drawing or produce extended-range pixels.

## Core Image's filters

Finch's Core Image renders on the CPU, in Apple's working space (linear sRGB, premultiplied, in floats). A
filter is a line of `CIFilterSpecs.inc` (its name, categories, inputs with their classes, defaults and ranges,
as the filter's published `attributes` give them) and a function that makes the output from the inputs.
The SDK's factory methods (`CIFilter.gaussianBlurFilter`) and typed properties go through the same registry
and the same input values as `valueForKey:`; the properties' types come from the SDK's protocols.

`CISampling.m` has what the kernels are written with: `ci_warp` (each output pixel says where in the input it
comes from), `ci_kernel` (samples of several images), `ci_combine` (the images' pixels at the same place) and
`ci_generate` (a function of the position). They follow a detail of macOS's: a warp samples a picture in the
picture's own encoding (it mixes sRGB values), a general kernel in linear light.

- `CIGeometryFilters.m`: distortions, tiles, perspective, bicubic and maximum scaling.
- `CIStylizeFilters.m`: halftones.
- `CITransitionFilters.m`, `CIGeneratorFilters.m`: transitions; shapes, gradients, suns, noise, text, distances.
- `CIBarcodeFilters.m`, `CIBarcodeCodes.c`: QR, Aztec, PDF417 and Code 128 codes from messages or from
  descriptors, written from the ISO standards. What the standards leave open (when to change character sets,
  which mask and which shape to take) is macOS's, found by reading its codes back.
- `CIColorFilters.m`: tone curves, white balance (Robertson's isotherms and Bradford's adaptation), vibrance,
  Lab, spot colours, heat and X-ray, photo effects, dither, light and vignettes.
- `CIReductionFilters.m`: areas made into a pixel, a row or a histogram; k-means, palettes and Otsu's threshold.
- `CIEdgeFilters.m`: bloom, disc, bokeh, motion, zoom and masked blurs, depth of field; gradients, Canny,
  outlines, sharpening, noise reduction, crystals and points, height fields and shading, morphology, guided
  and edge-preserving enlargement.
- `CIFilterTable.m`: compositing, blend modes, colour matrices and cubes, convolutions, gradients and the rest.

A picture moved, turned or scaled is sampled bilinearly with nothing around it, so its edges are soft unless
all four are edges of whole pixels; `highQualityDownsample` takes the mean of the pixels that become one.

`coreimage-filters-test` applies each filter to the same small pictures and holds extents and pixels against the
ones measured on macOS 26.4 (`coreimage-filters-test.inc`, made with `--record`), within 3 of 255 but where the
case says otherwise; `coreimage-test` compares the classes, contexts and typed properties. `coreimage-barcode-test` prints a checksum of every module of some 900 codes, and
the descriptors' behaviour, and is the same on both. Data Matrix descriptors are kept but not drawn, as on macOS.

Different from macOS: `CICircularWrap` uses an exact arctangent where macOS's is a polynomial (up to 15 of 255
along edges); text images have macOS's extents but Finch's glyphs; PDF417 codes never get more than the 928
codewords a symbol can count (macOS makes unreadable ones when many rows are asked for); a few Aztec messages
of nothing but punctuation and digits take another way through the character sets, of the same length to a bit;
and `attributes` has no `CIAttributeDescription`. The eight photo effects are polynomials fitted to what
macOS's do to a grid of colours, not its tables: up to 24 of 255 away at the worst colour, 1 to 5 for the
grey ones and Fade. `CIAreaAlphaWeightedHistogram` counts every pixel of an area away from the origin, where
macOS leaves rows out. `CIBokehBlur`'s extent is as far as the blur reaches; macOS's is larger for some radii.
A picture enlarged by a transform ends at its extent, where macOS's fades out one pixel beyond it when more
than the extent is drawn. `CILineOverlay` and `CIComicEffect` draw nothing beside the picture, where macOS has
lines in the row and column next to it.

Left out, because they need a trained model or a camera's calibration: `CICoreMLModelFilter`,
`CIDepthBlurEffect`, `CIDocumentEnhancer`, `CIPersonSegmentation`, `CISaliencyMapFilter` and
`CICameraCalibrationLensCorrection`. `filterWithName:` gives nil for them. Images can't be made from pixel
buffers, surfaces or RAW files yet, and bitmaps in float formats without a colour space are taken for sRGB.

## API coverage and app imports

On the macOS 26.4 SDK, the 2026-10-16 QuartzCore audit reported 1,607 of 3,413
items present before the CGL and Core Animation updates and 1,617 afterward.
The missing count moved from 1,806 to 1,796. That increase includes a fix to
the audit tool: it now reads Objective-C methods with unlabeled arguments
correctly. The work added software CGL rendering for `CAOpenGLLayer` and
`CARenderer`, the `NSValue` CATransform3D category, corner-curve expansion
lookup, the Metal renderer option key, and the automatic dynamic-range value.

The 2026-10-17 audit reports 2,276 of 3,413 QuartzCore items present, up 659
from 1,617, with 1,137 still missing. The direct CoreImage audit reports 1,399
of 1,899 present, up 600 from 799, with 500 still missing. QuartzCore's SDK
stub re-exports CoreImage, so Finch's QuartzCore build now re-exports Finch's
CoreImage framework too.

The audit follows QuartzCore's public re-exports, so its missing count also
includes CoreImage APIs. It still lists display controls and
Metal-only paths. Those need services or hardware Finch does not provide. The
SDK-only `CAEAGLLayer` entry is unavailable on macOS. `CALayerDelegate` is built
into a client when that client uses `@protocol(CALayerDelegate)`; the comparison
test checks its optional callback descriptions in that normal use.

The 2026-10-16 app scan on this Mac no longer reported missing `CAOpenGLLayer` or
`CARenderer` imports. Ten app bundles still have a QuartzCore import Finch does
not provide. Eight import private `CALayerHost`, which Finch has had since
2026-12-27. Music imports private `CAMeshTransform`, and Weather imports private
`CADisplay`. Finch leaves these two out because it has no matching private service.

## Checks

`ca-animation-test` compares 117 lines of animation behaviour with Core Animation, with the
layers' clock stopped and moved by hand. `appkit-animation-window-test` watches the headless
window server's screen while layers move, fade, stroke and draw themselves (Finch only).

`layerhost-window-test` (Finch only) starts processes that make contexts and shows them in a
window of a headless server: every kind of layer against the same tree in the window itself,
commits and buffers in flight, flips, several hosts, nesting, animation, fences, processes
killed on either side, a sandboxed process and nonsense from a hostile one. With `--rate` it
measures: on the M4, 60 frames a second at 3840 x 2160, with 8 to 9 ms of CPU a frame in the
host's process and no growth in memory (30 to 60 with the Mac busy building: 4K leaves little to
spare). `surface-sharing-test` compares surfaces shared
by two processes, and surfaces and `contentsRect` in layers, with Apple's.

`userland/tests/coreimage-test.m` compares typed filter properties and selected
filter output pixels with Apple's framework. `userland/tests/quartzcore-test.m`
also checks that a typed Gaussian blur filter works through QuartzCore's
CoreImage re-export, along with transforms, timing functions, corner curves,
delegate protocols, constants, OpenGL layer callbacks and the CGL renderer API.
The Finch-only
`quartzcore-renderer-test` checks the actual software-rendered pixel values.
`calayer-test` compares layer geometry, actions, animation objects and
CoreGraphics drawing with Apple.

The 2026-10-17 host run passed `coreimage-test`, `constants-test`,
`quartzcore-test` and `calayer-test`. The 2026-10-16 host run passed
`quartzcore-test`, `quartzcore-renderer-test`,
`calayer-test`, `appkit-core-test`, `appkit-draw-test`, `cg-test`, and all eleven
window-server expected-output tests. No VM test was run.
