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

Finch has no render server: the process that owns a layer tree also animates it.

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

Not there, or different: a `CATransition` takes its time and tells its delegate, but the new
state shows at once; `CADisplayLink` and the clock are run-loop timers, not tied to the
screen's refresh, and stop while the main thread is busy; view and window `animator` proxies
still set their values at once; `renderInContext:` flattens 3D to its affine part, so
perspective doesn't show.

`CAEmitterLayer` and `CAEmitterCell` keep their settings, but do not emit
particles. `CAMetalLayer` keeps its public settings, but there is no Metal
device and `nextDrawable` returns nil.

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
Metal command-queue paths are unavailable without a Metal device. The OpenGL
layer stores asynchronous and extended-range settings, but does not schedule
asynchronous drawing or produce extended-range pixels.

## CoreImage typed filters

Finch's CoreImage filters render pixels on the CPU. Its typed built-ins use the
SDK's filter protocols for filters Finch implements. The SDK factory methods
resolve to the same filter registry, and typed properties read and write the
same input values as `valueForKey:`. Property types come from the protocol
metadata, including properties inherited from parent protocols.
Factory methods still return only filters in Finch's registry. `CIBloom`,
`CIColorThresholdOtsu`, `CICannyEdgeDetector`, `CILineOverlay`, `CIXRay`,
`CIThermal` and the photo-effect presets stay unregistered because the current
pixel code did not match Apple's behavior.

The comparison tests cover scalar, point, rectangle, transform, object, vector
and color-space properties. They also compare output pixels for color
posterize, vibrance, rectangle morphology, an identity color cube and an
identity convolution. `CIContext.offlineGPUCount` returns zero because Finch's
CoreImage renderer cannot use an offline GPU.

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
includes CoreImage APIs. It still lists display controls, remote layers and
Metal-only paths. Those need services or hardware Finch does not provide. The
SDK-only `CAEAGLLayer` entry is unavailable on macOS. `CALayerDelegate` is built
into a client when that client uses `@protocol(CALayerDelegate)`; the comparison
test checks its optional callback descriptions in that normal use.

The 2026-10-16 app scan on this Mac no longer reported missing `CAOpenGLLayer` or
`CARenderer` imports. Ten app bundles still have a QuartzCore import Finch does
not provide: eight import private `CALayerHost` for remote layer content,
Music imports private `CAMeshTransform`, and Weather imports private
`CADisplay`. Finch leaves these out because it has no matching private service.

## Checks

`ca-animation-test` compares 117 lines of animation behaviour with Core Animation, with the
layers' clock stopped and moved by hand. `appkit-animation-window-test` watches the headless
window server's screen while layers move, fade, stroke and draw themselves (Finch only).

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
