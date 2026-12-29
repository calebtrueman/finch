# Swift Charts

`userland/Charts` is Finch's own Swift Charts, written to the public interface of the SDK's and
measured against macOS's. It is made of SwiftUI's public API only: a chart is a view of `Canvas`,
layouts and text. So the same binary runs on Apple's SwiftUI too, which is how it was measured: with
Apple's SwiftUI under both, what differs is Charts'.

## Parts

- `Plottable.swift`, `Marks.swift`, `Plots.swift`, `Builders.swift`, `Modifiers.swift`: what a program
  writes. A value becomes a `Datum` (a number, a date or a name), a mark a plain `Mark`.
- `Content.swift`: a chart's content is walked once, and leaves its marks and layers, each with its
  style, with a `MarkCollector`. `ForEach` has marks by SwiftUI's own `ForEach.create`.
- `Model.swift`, `Scales.swift`: from the marks to scales (positions, colours, symbols, sizes, line
  styles), stacks, places side by side and the angles of sectors.
- `Bins.swift`: `NumberBins`, `DateBins` and the round steps for them.
- `Axis.swift`: axis marks and their values, and how values are written.
- `Geometry.swift`, `PlotView.swift`, `Symbols.swift`: where marks are in a plot, and drawing them. A
  symbol that is a view is a symbol of the canvas.
- `AxisView.swift`, `Legend.swift`, `ChartView.swift`: the layout around the plot. Axes take the room
  their labels want, and the legend the room its rows want at the chart's width. It has as many columns
  as each row by itself has room for, each as wide as its widest item, so the columns together may go
  beyond the edge.
- `Accessibility.swift`: the elements that assistive technologies find in a plot.
- `Transition.swift`: a chart on its way from its last data to its new. Every mark has an identity, its
  place in the builder and its `ForEach` ids, and what is mixed is what is drawn, not the data.
- `Proxy.swift`: `ChartProxy`, and selection by pointer. `Scrolling.swift`: scrolled plots.

## Rules measured on macOS

- **Numbers.** An axis takes the step (1, 2, 2.5 or 5 times a power of ten; 2.5 only from 25) that
  divides the range into the number of parts nearest to the wanted one, three if nobody says. A domain
  found in the data grows to round values, a given one doesn't, and is divided by the values inside it.
  Bars, areas, lines and points include zero; colours don't.
- **Logarithms.** Domains and values are powers of ten, whatever count is wanted. A symmetric scale has
  zero when both signs are seen.
- **Dates.** An axis takes the step with the number of dates inside nearest to the wanted one, four if
  nobody says, and of two as near the finer. Quarters and halves are counted as the year's, but drawn
  from the domain's first month. Labels have the step's unit, with the day or the year where the
  values, but for the last, are of several.
- **Bars without a width** on a scale of numbers or dates have a fixed one, and Charts says so once.
- **Directions.** Numbers grow upwards; names and dates begin at the top. Bars with a value in one
  direction only are stacked in it. The first mark says whether an axis's numbers are whole.
- **Colours of a scale of numbers** are mixed perceptually between a light blue and the first colour.
- **Series.** Lines and areas take their style and effects from their first element. A clip or mask is
  of the mark, and its shadow is of what is left.
- **Labels** that don't fit are shortened, in the room up to the next one. One with no room at all is
  whole, and overlaps.
- **Scrolling.** A plot with no visible length is three times as long as what is seen. Axes have the
  wanted count for what is seen. A position is reported while a person scrolls, not when a program does.
- **Aligned scrolling** ends at the nearest value; with a major alignment, and faster than 500 points a
  second, at the next major value that way at least.
- **Selection.** Values follow the pointer and go when it leaves. A drag sets a range, and none is left
  when it ends.

- **Elements.** A chart is a group with an element for each name on its axis of names, or for each step
  that is a tenth or so of its horizontal domain (dates on the vertical axis count, numbers don't),
  as high as the plot and as wide as the band, step or bar. Rectangles, ranges, rules and sectors have
  their own frames. A mark alone gives the element its label, or else the name or step, the range
  and the names it is styled by. Up to nine marks are its custom content: what sets each apart as the
  label (names and the place together, then the other numbers), the rest as the value. Axes, legends made by the
  chart, annotations and symbols aren't elements.

- **Changes with an animation.** A kept mark goes in a straight line, in points, to its new picture:
  place, size, colour, opacity, line and corners, also where the scale is logarithmic. A symbol's shape
  and a function change at once; interpolation, gradients and the drawing order when the animation ends.
  A line has its new points at once and loses its old ones at the end. A mark that comes is seen with
  the animation's progress (bars and areas with its square); lines and rules widen, and the area of
  points grows. What goes does the same backwards. A name that a scale hasn't got has no width, where
  it would be. Axis values move from and to their places on the other scale, at most 100 points.
- **A layer's style** (`compositingLayer(style:)`) has the picture of its marks and their annotations in a
  view 10 points larger than the chart on each side, drawn from its top left corner, in the order of the
  content whatever its `zIndex`. Effects on the layer are the marks', inside what the style makes.
- **Marks without a style** have the chart's `foregroundStyle`, the accent colour if there is none.
  Annotations don't take it. SwiftUI has no public way to say either, or to give a placeholder its
  content: Finch's has two functions for it (`Finch/SwiftUI/PlaceholderContents.swift`), and on Apple's
  SwiftUI, where Charts is only measured, such marks have the accent colour and no layer's style.

## Tests

`charts-animation-test` takes pictures of 36 changes at whatever moments it gets, and compares places,
strengths and areas with the rules above at that moment, on macOS's Charts and on Finch's.

`charts-values-test` (bins, domains, axis values, conversions), `charts-layout-test` (plots, legends,
scrolled plots; within 2.5 points, 5 for scrolled ones, as the font isn't Apple's), `charts-marks-test`
(pictures without text, as the mean colours of cells), `charts-accessibility-test` (elements' words as
they are, their places within 3 points) and `charts-selection-test`. All run on macOS's
Charts and on Finch's. macOS takes no made-up wheel events, so where aligned scrolling ends on Finch is
compared in the selection test with the rule measured from macOS's behaviours, not with macOS itself.

## Differences that are meant

- Labels of an axis's own, wider than their place, are shortened. macOS lets some overlap.
- A value on an axis that doesn't fit an integer type is nil. macOS stops the program.
- A function's curve is sampled at other places, so its extent can differ by a thousandth.

- The elements of a vectorized plot each have their own step. macOS gives all of them the first one's.
- A bin beside zero on a logarithmic axis begins where the axis does.

## Open

- Charts in three dimensions: `Chart3D`, `SurfacePlot`, the z axis, scale, selection and marks. They
  need a scene drawn in three dimensions, which Finch's SceneKit doesn't do yet.
- `compositingLayer(style:)` on axes, whose grid lines and labels aren't one picture here. On marks, the
  layer's view is up to 7 points taller on macOS where an axis's top label sticks out of the chart.
- With a legend or an axis title a chart's group is as large as what is left, on macOS often the whole
  chart. `accessibilityElement(children: .combine)` on a chart doesn't join its marks' labels.
- Audio graphs and descriptions for VoiceOver that macOS makes from a chart's data by itself.
- What only the system's own apps use: the vectorized drawing flags, content modifiers.
