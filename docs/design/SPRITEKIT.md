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
- **Constraints and transitions** (`SKConstraint.m`), **textures**, mutable ones and atlas
  folders (`SKTexture.m`).
- **Physics** (`SKPhysics.mm`, `SKField.m`, `SKOutline.cpp`): bodies, joints, contacts, the
  world and asking it what is where, fields, regions, and the actions on them.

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

## Compared with macOS

Seven tests run on Apple's framework and on Finch's, and their output is the same:
`spritekit-node-test` (tree, search, geometry, hits,
labels' frames), `spritekit-action-test` (where 70
or so actions take a node, step by step), `spritekit-render-test` (pixels of textures made
from nodes, all blend modes), `spritekit-scene-test` (callbacks, events, constraints,
archives), `spritekit-physics-test` (bodies, their paths over time, contacts, questions,
archives), `spritekit-joint-test` (each joint over a second) and `spritekit-field-test` (each
field, regions, actions on bodies). Places and speeds are compared to a hundredth of a point,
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
- particles (`SKEmitterNode`), tile maps, `SKTransformNode`, lights and normal maps, warps
- custom shaders, uniforms and attributes
- sound and video nodes, `playSoundFileNamed:`, the scene's audio engine and listener
- 3D nodes, which need SceneKit
- reaching (inverse kinematics) and actions by name from `.sks` files; `.sks` scenes load
  only if they use what is here
- packed atlases (`.atlasc`), atlases made at run time, and pixel formats of mutable textures
  other than 8-bit RGBA
- `SKRenderer`'s drawing into a Metal pass
- accessibility of nodes, `SKReferenceNode`, `SKKeyframeSequence`, and the Swift
  overlay

Properties of what is missing (`shader`, `normalTexture` and so on) have no accessors, so an
app that uses one stops there with an unrecognized selector.
