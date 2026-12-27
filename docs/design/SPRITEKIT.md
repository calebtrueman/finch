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

## A frame

`SKView` makes frames by a timer while it has a scene and a window. A frame runs `update:`,
the actions, (later) the physics, the constraints and `didFinishUpdate`, as macOS does. A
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

## Compared with macOS

Four tests run on Apple's framework and on Finch's, and their output is the same:
`spritekit-node-test` (tree, search, geometry, hits,
labels' frames), `spritekit-action-test` (where 70
or so actions take a node, step by step), `spritekit-render-test` (pixels of textures made
from nodes, all blend modes) and `spritekit-scene-test` (callbacks, events, constraints,
archives). `spritekit-view-test` checks frames in a window with Finch's only. Archives use
macOS's keys: a scene archived by either framework was read by the other with equal values.

Differences on purpose:

- A followed curve ends at its end. Apple's stops a little short.
- `lineLength` is right at once. Apple's is 0 until the shape has been drawn.
- `didChangeSize:` is called once when the view changes a scene's size, not twice.
- Changing `speed` or `paused` shifts Apple's running actions by the real clock, even if
  `SKRenderer` is given other times. Finch's go by the times given.

Not compared: how transitions and `SKSceneScaleModeAspectFit`'s bars look in a window, and
the pixels of labels (their place was compared by hand).

Known difference: Finch's text layout gives Helvetica, Courier and Times lines about a sixth
lower than macOS's (32 points, not 38, for Helvetica at 32), in AppKit as well, so labels of
several lines in those fonts are lower too. With a preferred width, macOS has one line more
than `numberOfLines`, and so has Finch; at one size of one font macOS had exactly as many,
and why isn't known.

## Not there yet

These are left out, not stubbed, so an app that links their classes doesn't start:

- physics: bodies, joints, the world, contacts, fields, and the actions on them. The plan is
  Box2D (MIT) pinned to a tag, after a check of its licence
- particles (`SKEmitterNode`), tile maps, `SKTransformNode`, lights and normal maps, warps
- custom shaders, uniforms and attributes
- sound and video nodes, `playSoundFileNamed:`, the scene's audio engine and listener
- 3D nodes, which need SceneKit
- reaching (inverse kinematics) and actions by name from `.sks` files; `.sks` scenes load
  only if they use what is here
- packed atlases (`.atlasc`), atlases made at run time, and pixel formats of mutable textures
  other than 8-bit RGBA
- `SKRenderer`'s drawing into a Metal pass
- accessibility of nodes, `SKReferenceNode`, `SKRegion`, `SKKeyframeSequence`, and the Swift
  overlay

Properties of what is missing (`physicsBody`, `physicsWorld`, `shader`, `normalTexture` and
so on) have no accessors, so an app that uses one stops there with an unrecognized selector.
