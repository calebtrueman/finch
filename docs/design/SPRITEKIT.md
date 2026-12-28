# SpriteKit.framework

Date: 2026-12-27

## What this covers

Finch's SpriteKit lives in `userland/SpriteKit`: Objective-C, written for Finch. It is being
built in parts. The first part has what a game needs to show and move things:

- **Nodes** (`SKNode.m`, `SKNodes.m`): the tree, coordinates, search patterns, hit testing,
  copies and archives; sprites (with nine-part stretching), shapes, labels, effect and crop
  nodes, cameras.
- **Actions** (`SKAction.m`): moving, rotating, scaling, resizing, fading, hiding,
  colouring, textures, paths, speed, waiting, blocks, custom ones, and sequences, groups
  and repeats of them, with their easing and their ways back.
- **Scenes** (`SKScene.m`): the frame's steps and the delegate, scale modes, `SKView` with
  mouse and key events, `textureFromNode:`, and `SKRenderer`'s `updateAtTime:`.
- **Constraints and transitions** (`SKConstraint.m`), **textures** and mutable ones
  (`SKTexture.m`), **atlases** (`SKAtlas.m`) and
  **warps** (`SKWarp.m`).
- **Physics** (`SKPhysics.mm`, `SKField.m`, `SKOutline.cpp`): bodies, joints, contacts, the
  world and asking it what is where, fields, regions, and the actions on them.
- **Particles** (`SKParticles.m`): `SKKeyframeSequence` and `SKEmitterNode`.

## A frame

`SKView` makes frames by a timer while it has a scene and a window. A frame runs `update:`,
the actions, the physics, the constraints and `didFinishUpdate`, as macOS does. A
scene has its own clock, which stands still while it's paused or its view shows nothing, so
actions go on from where they were.

An action that runs is a copy that keeps its own state. Each step gets the time since the
action began and answers when it ended, so a sequence hands what is left of a frame to its
next action, and positions don't depend on the frame rate.

## Drawing

Drawing has two halves, so that it runs without a GPU now and can use Metal later:

1. The tree becomes a list (`SKDrawing`): quads with a texture, colour, blend mode and
   depth; pictures that a node draws itself with Core Graphics (shapes and labels); and
   groups drawn on their own first (effects, crops). The list is sorted by depth, then by
   order in the tree.
2. `SKRaster.m` draws the list on the CPU, in premultiplied 8-bit RGBA without colour
   management, with macOS's blend formulas and rounding. Runs of quads are split between
   threads by rows. The finished picture becomes the contents of the view's layer.

A Metal backend would take the same list once Finch's software device is the default.
A picture of 1600 by 1200 with 1,000 turned 64-point sprites took 26 ms on the build Mac
while it was busy. Shapes and labels are drawn again in each frame; a cache can come later.

## Physics

Box2D 2.3.0 does the work (`physics.sh`; zlib licence), linked statically with its symbols
hidden. Apple's is of the same line: 2.4 made edge chains one-sided and dropped the rope
joint, which `SKPhysicsJointLimit` is. `patches/box2d.patch` has what macOS's does otherwise:

- a tolerance of 0.0045 m, not 0.005, polygons of up to 64 corners, and 32-bit categories
- a body is moved by a contact only if its own mask has the other's category
- the speed below which nothing bounces is the world's: 0.1 m/s in a scene that was made
  with a size, 1 m/s in one from an archive
- the forces of a step come from SpriteKit (`b2BodyForces`), so that a field can replace them
- two polygons collide as in versions before 2.3: which one's edge counts, and how it's found
- only two times of impact are solved in a step of the whole world. So where much is fast at
  once, something can go through a thin wall, as on macOS
- contacts are made in the order of a hash set of numbers, not sorted, since the order in
  which they're solved shows in the result
- a place is moved by its speed with one rounding, not two

A metre is 150 points. The world steps by 1/120 s, however long the frames are, at most a
second's worth in one; what is left over waits for the next frame. Before the steps, bodies
follow nodes that were moved, turned or resized; after them, nodes follow bodies, parents
first, and then the contacts of the frame are told. Impulses are in points (150 change the
speed of a kilogram by a metre a second); torques aren't.

A pinned body gets a joint of its own to its parent's body, or to a hidden body that every
world has first in its list; one that may not turn either gets a fixed joint.

Fields add forces in newtons, by a point's place in the field's own coordinates in metres
(d, its length r, f = max(r, least)^-falloff, strength S, body's mass m, charge q, speed v):

| Field | Force |
|---|---|
| linear | direction * m S f |
| radial | -d/r * m S f |
| spring | -d/r * S f |
| electric | d/r * q S f |
| magnetic | (vy, -vx) * S f, if there is a charge, whatever it is |
| vortex | (-dy, dx)/r * S f / m |
| drag | -v \|v\| * S f |
| noise | the slope of simplex noise times the noise, * S f |
| turbulence | noise * m \|v\|^2 |
| custom | what the block says |

A velocity field replaces the speed. The first exclusive field that reaches a body acts
alone, even without gravity. The noise is Stefan Gustavson's `srdnoise23.c` (public domain).

These look like mistakes, but are what macOS does, so Finch does it too:

- a velocity field with a texture looks its picture up by the body's speed, not its place
- `falloffTo:` and `falloffBy:` change nothing
- an impulse, force, charge or mass action that runs again first takes back its last run
- `reactionForce` is the last step's impulse in newton seconds
- `bodyAtPoint:` asks half a point to the lower left
- bodies that came to rest are woken in the next frame, so `resting` is true for one frame
  now and then, and a body that is told to rest in the air falls

## Particles

An emitter keeps its particles in an array, the oldest first, and each frame does three things:
it moves those there are, adds those that were due since the last frame, each moved on from its
own birth, and drops those that are over. What macOS does with them, and Finch too:

- The place of a particle is that of its birth in the emitter, or in `targetNode`; its way
  isn't turned with the emitter then. Those of one frame of an emitter that moved over
  its target are spread along the way.
- A sequence replaces the start, range and speed of the same thing, and is asked by the
  part of its life that a particle has had. Splines are Hermite curves, level at both ends.
- With a `fieldBitMask`, fields move particles of mass 1 and charge 1 instead of the emitter's
  own acceleration, even when none reaches them. Velocity fields do nothing.
- A particle that fades or shrinks to nothing is over, except with a `particleAction`. Those
  actions change nothing else, and `particleRenderOrder` doesn't either: the newest is on top.
- `advanceSimulationTime:` leaves the time of the next birth as it was, so that many small
  advances make no particles and one large one does.
- Random numbers are `rand()`'s in the same order, so the same seed makes the same particles.

## Tile maps

A map keeps one number per tile, as its archives do: the group's place in the set in the high
half and the definition's in the low half, rows from below. What macOS does, and Finch too:

- A tile that is set is fitted to its neighbours by its group's rules, then the neighbours are
  looked at, and so on. Beyond the edge a group goes on. On squares, a rule's edges must be as
  they are and its corners must be there, but others may be; on hexagons all six must be right.
- If no rule fits the tile that was set, its neighbours become its group's. Any other that no
  rule fits becomes the default group's, or empty.
- `fillWithTileGroup:` takes the first rule's tiles without looking at neighbours.
- Hexagons are regular: the longer side of `tileSize` says how large they are, and the other
  is changed. The `mapSize` of an odd number of columns (flat) or rows (pointy) is too
  small, and the anchor point goes by it.
- Lower tiles are over higher ones. In a row the first is on top on squares and the last on
  the others; the rows of an isometric map are its diagonals.

## Files

`.sks` files are archives of a node, of a list of tile sets, or of a dictionary of actions
(`SKFiles.m`). The 47 that come with Xcode and macOS were read with both frameworks: nodes and
actions were the same, except that a label's `fontColor` is in sRGB on macOS and in the device's
space here, with the same numbers.

- A node's class can be set in the editor. The archive still says `SKSpriteNode` and has the
  other name in `_info`; the node is then made as that class, if it is a subclass.
- `_paused` is there for older versions; `_skcPaused` is what counts.
- Actions are found by name in any of the app's files and kept. The editor also puts
  actions into others by name; those are looked for when they first run, and wait if there is none.

## Textures and atlases

Copies, parts and all the pictures of a sheet have one source (`_SKSource`), and `filteringMode`
is the source's. A part (`textureWithRect:inTexture:`) is always a part of the whole picture, also
when it is taken from another part.

- **`NAME.atlasc`** is what Xcode makes of a folder `NAME.atlas`: a list, `NAME.plist`, and
  sheets. The list has for each picture its place on the sheet from the top left, whether it was
  turned a quarter to the right, its size, and how much was cut off at the left and at the bottom.
  Pictures for `@2x` have their own sheets and names. The folder itself isn't read, as on macOS.
- **Sprite atlases of asset catalogs** come from CoreUI, which also puts back the clear edges
  (`ASSETS.md`). Their sheets are upside down to SpriteKit: a rect counts from the top, and a part
  of one is seen upside down. That is so on macOS and kept.
- A picture comes off its sheet when it is asked for, whole and upright, so drawing knows nothing
  of sheets. `textureRect` tells where it is on the sheet, and a part of it is a part of the sheet.
- A name alone means a picture in the app's catalog, then a file, then one in any `.atlasc`. Without
  `@2x`, the one for the screen is taken.
- What the list says is checked: an entry that reaches past its sheet or picture is left out, and
  sheets are only looked for in the atlas's own folder.

## Warps

A grid says for each corner of its cells where in the picture it is and where it goes, both in units of
the whole. A cell is cut into 2^`subdivisionLevels` parts each way, evenly between its four corners, and
each part into two triangles along the line from its lower left to its upper right. `SKRaster.m` draws
those, with corners rounded to 256ths of a pixel, so that a pixel on a common edge is drawn once. More
than six levels aren't used: the parts are smaller than pixels by then.

A warped sprite's frame is where its corners go, and `centerRect` doesn't count. An effect node draws
its children first and warps that picture, whose size is what the children cover; its own frame doesn't
change.

## Swift

`libswiftSpriteKit.dylib` is Swift's own overlay from 5.2.5 (`userland/swift/overlays.sh`), with all 16
of the symbols that macOS's has: `SKColor`, warps from arrays, quick looks.

## Compared with macOS

Thirteen tests run on Apple's framework and on Finch's, and their output is the same:
`spritekit-node-test` (tree, search, geometry, hits,
labels' frames), `spritekit-action-test` (where 70
or so actions take a node, step by step), `spritekit-render-test` (pixels of textures made
from nodes, all blend modes), `spritekit-scene-test` (callbacks, events, constraints,
archives), `spritekit-physics-test` (bodies, their paths over time, contacts, questions,
archives), `spritekit-joint-test` (each joint over a second), `spritekit-field-test` (each
field, regions, actions on bodies), `spritekit-emitter-test` (sequences, particles' places, sizes
and colours, targets, fields on them, archives), `spritekit-tilemap-test` (settings, where tiles
are, what the rules make of changes, pictures, archives), `spritekit-files-test` (nodes, custom
classes, actions and tile sets from an app's `.sks` files), `spritekit-atlas-test` (pictures from
both kinds of atlas, turned and cut ones, parts, filters, archives), `spritekit-warp-test` (grids, what
is seen where, actions, archives) and `spritekit-swift-test` (the overlay). Places and speeds are compared to a hundredth of a point,
joints to a tenth. `spritekit-view-test` checks frames in a window with Finch's only. Archives use
macOS's keys: a scene archived by either framework was read by the other with equal values.

Differences on purpose:

- A followed curve ends at its end. Apple's stops a little short.
- `lineLength` is right at once. Apple's is 0 until the shape has been drawn.
- `didChangeSize:` is called once when the view changes a scene's size, not twice.
- A scene from an archive begins its physics with a sixtieth of a second when a renderer
  shows it, like any other. Apple's begins with a whole second.
- An archived body made of several keeps its circles, and a region its path. Apple's reads
  them back as something else.
- Joining bodies that aren't in a world waits until they are. Apple's crashes.
- Changing `speed` or `paused` shifts Apple's running actions by the real clock, even if
  `SKRenderer` is given other times. Finch's go by the times given.
- Particles go by the scene's clock too, in doubles. Apple's are born by the seconds since the
  Mac started, as floats: after three weeks their ages come in eighths of a second, and with a
  renderer whose times are others there are none. A paused emitter stands still and goes on from
  there; Apple's catches up on part of it.
- A copied tile, group, set or map has all that the original has. Apple's lose names, turns and
  user data, and a copied set is empty.
- Animated tiles go by the scene's clock, each picture for `timePerFrame`. Apple's count from the
  last frame that was drawn, so they are late by a little more each time.
- `actionNamed:duration:` changes a copy, also for one from a URL and for an action that is another's
  name. Apple's changes the kept one from a URL, and shortens the other kind twice.
- `nodeWithFileNamed:` gives nil for a file of something else. Apple's gives the dictionary or list.
- A map that was drawn takes a new `colorBlendFactor` at once. Apple's went on with the old one.
- A copied node has its warp. Apple's has none.
- In Swift, replacing a grid's points by too few stops with a message. Apple's reads past the array's end.
- macOS keeps textures by name once an atlas was read, so what a name alone finds, and what it is then
  called, can change with what was asked for before. Here it is always the order above.
- The `frame` of an emitter whose particles are in another node is where they are. Apple's takes
  the target's coordinates for the emitter's.

Where tiles of several textures lie over each other, macOS's order changes from run to run; the
tests compare it with one texture. A point exactly on the border of two isometric tiles may
belong to the other one.

Not compared: how transitions and `SKSceneScaleModeAspectFit`'s bars look in a window, and
the pixels of labels (their place was compared by hand).

With a preferred width, macOS has one line more than `numberOfLines`, and so has Finch; at
one size of one font macOS had exactly as many, and why isn't known.

Known differences in the physics: one body, a stack and a joint follow macOS's to a hundredth
of a point or so, but the last bits of the solver's sums aren't all the same. A pile that
tumbles makes much of little: of 60 random ones of 2 to 8 bodies, 37 stayed within a hundredth
of a point for two seconds, 51 within one, and the worst ended 58 points away. Between two runs
of macOS's own, one started 0.00001 points to the side, it was 43 to 45, 57 or 58, and up to 58
points. A polygon from a rounded path has slightly different corners (0.03% of its area in one
example), and one from a texture is cut into other pieces (its area is within 2%).

## Not there yet

These are left out, not stubbed, so an app that links their classes doesn't start:

- drawing of bodies and fields for debugging (`showsPhysics`, `showsFields`)
- `SKTransformNode`, lights and normal maps
- custom shaders, uniforms and attributes
- sound and video nodes, `playSoundFileNamed:`, the scene's audio engine and listener
- 3D nodes, which need SceneKit
- reaching (inverse kinematics); `.sks` scenes load only if they use what is here
- sheets for atlases made at run time (`atlasWithDictionary:` keeps the pictures apart), and pixel
  formats of mutable textures other than 8-bit RGBA
- `SKRenderer`'s drawing into a Metal pass
- accessibility of nodes, and `SKReferenceNode`

Properties of what is missing (`shader`, `normalTexture` and so on) have no accessors, so an
app that uses one stops there with an unrecognized selector.
