# SceneKit

Finch's SceneKit will be its own, in Objective-C and C++ (`userland/SceneKit`), with the whole public API of the SDK baseline: 1,271 items, 27 more in the Swift overlay. **Status: parts 1 to 3 are built, and of part 4 the actions, the animations and the constraints, which run on a renderer's clock (`updateAtTime:`), and the sounds. Of part 5 scenes are written to and read from `.scn`, `.scnz` and COLLADA (`.dae`) files. Nothing is drawn yet.** 832 of the 1,271 items are there. Four of the apps that were checked need it: Preview, Photo Booth, Books and Audio MIDI Setup.

## Parts, in order

Each part ends with tests that run on Apple's framework and on Finch's and are compared.

1. **Scene graph.** Nodes, transforms (matrix, position, Euler angles, quaternion, pivot and which of them wins), hierarchy, categories, cloning, bounding boxes and spheres, conversions, scenes and their attributes, constraints as objects, transactions, archives of all of these.
2. **Geometry.** Sources and elements, the parametric shapes with macOS's vertices in macOS's order, extruded paths, text, levels of detail, subdivision, morphers and skinners.
3. **Materials, lights and cameras** as objects: every property, its default, its animation keys, and the camera's projection.
4. **Animation.** Actions (the SpriteKit ones' machinery, `SKAction`, serves), Core Animation's animations on key paths, `SCNAnimation` and its players, implicit animation in transactions, constraints when they act.
5. **Files, own formats.** `.scn` (a keyed archive, so parts 1 to 4 give it), `.scnp`, scene catalogs, and `.dae`, read with libxml2.
6. **Renderer** (below): `SCNRenderer`, `SCNView`, `SCNLayer`, snapshots, hit tests, `SCNProgram`, shader modifiers, techniques, shadows, particles, post effects.
7. **Physics** (below): bodies, shapes, joints, vehicles, fields, contacts, ray and sweep tests.
8. **ModelIO bridge** and the Swift overlay. macOS's SceneKit reads `.usdz`, `.obj`, `.stl`, `.ply` and `.abc` through ModelIO, which Finch doesn't have (688 items). It's a framework of its own; until it's there SceneKit says that it can't read those files.

Sounds (`SCNAudioSource`, `SCNAudioPlayer`, with part 4) play through one `AVAudioEngine` for all renderers, as on macOS, and an environment node for each; they start with the first frame that has their node.

## How animations play

Each frame collects the objects that a renderer shows. Every animation works out its value and writes it into a copy of the object that its key path leads to; the copies are what presentation nodes give out, and the app's objects keep their own values. A node's copy is only its transform, pivot, opacity and visibility. An object that a frame has seen moves when a transaction with a duration changes it, from what shows to the new value; one that hasn't been shown yet (it was made in the same transaction, say) is where it was put at once. A transaction's completion waits for the last of these and for the animations added in it.

After the animations the constraints change what shows of their nodes, in the order in which the nodes were given them. An incremental constraint (all are, by default) starts the next frame where it left the node, and what it did stays until the app moves that part of the node; the others start again each time from where the node was. The numbers of the inverse kinematics (joints from the end, up to ten rounds, near enough under 0.9) and of the acceleration were measured on macOS.

An animation without a place to go (a key path that isn't there) never plays and never ends, as on macOS.

## Rendering: Metal, not a second rasterizer

The API is made of Metal. Apps give SceneKit fragments of Metal source (`shaderModifiers`), whole Metal functions (`SCNProgram`, `SCNTechnique`), and draw into its passes (`currentRenderCommandEncoder`, `renderWithViewport:commandBuffer:passDescriptor:`). A renderer without Metal could do none of that, and would have to be thrown away when Finch drives the GPU.

Finch's software Metal device is fast enough for it. Measured on the M4 while other work was running, one triangle over all of 1280×800, a texture and two lights, per frame:

| Fragment function | CPU time | Until done |
|---|---|---|
| Blinn, one sample | 76 ms | 13 ms |
| Blinn, four samples | 124 ms | 27 ms |
| Physically based with an environment map, one sample | 194 ms | 51 ms |
| The same, four samples | 243 ms | 54 ms |

A rasterizer of SceneKit's own would beat the interpreter in the plain cases only. Compiling the interpreter's programs (see [METAL.md](METAL.md)) would speed up every app that uses Metal, so that's where time should go.

- **The device.** `MTLCreateSystemDefaultDevice` still answers nil unless the program asks for the software device. SceneKit makes the software device itself, so that scenes show, and its `device` property says so. When the software device becomes the default, that goes.
- **Shaders.** One Metal source file of Finch's own, for all lighting models. Function constants choose the lighting model, the maps and the lights. It is compiled into a `.metallib` when SceneKit is built, by Finch's own compiler service, so a scene without shader modifiers compiles nothing at run time. With modifiers the source is put together and compiled through `newLibraryWithSource:`, as on macOS.
- **Quality.** Views start with four samples, as on macOS.
- **What's compared.** Pixels of small pictures, with a tolerance: macOS's lighting is measured from its pictures, not taken from its shaders. Finch's environment maps are its own, never macOS's.
- **OpenGL.** `SCNOpenGLShadable` and the OpenGL contexts are deprecated API; the calls are there and draw through Metal, and GLSL modifiers aren't run.

## Physics: Bullet

Bullet 3.25 (zlib licence), of which only `LinearMath`, `BulletCollision` and `BulletDynamics` are built, statically and with its symbols hidden, as Box2D is for SpriteKit. macOS's SceneKit has Bullet's data structures in it (`btRigidBodyFloatData` and others), and the API follows Bullet's: a raycast vehicle, cone and twist joints, collision margins, compound and concave shapes. So the same engine should come closest to the same motion. Jolt (MIT) is newer and faster, but its solver and its vehicle would move differently.

## Rules

- Files are untrusted. Archives are read with secure coding and a fixed list of classes. Counts, offsets and strides of a geometry are checked against its data before anything uses them, and a `.dae` that defines entities is refused. A picture that a file names is only a reference until something draws it, and pictures are only loaded from files, never from the network.
- `javaScriptContext` export is there as JavaScriptCore allows.
- What isn't there yet is left out and listed, not stubbed.

## Where Finch differs from macOS on purpose

- An element's point size is still there after an archive is read; macOS loses it.
- A flattened clone puts nested nodes where they were; macOS forgets the transform of the nodes between.
- An archive with an `SCNIKConstraint` can be read; on macOS that never returns.
- A node told to look exactly backwards makes half a turn; macOS gives it a quaternion of zeros.
- Chamfered text has no triangle folded over where an outline is narrow; macOS makes one now and then.

- An animation of `transform.rotation.y` or `rotation` on a node that has Euler angles goes by the node's real axis; macOS mixes the axis's parts up.
- An animation from one `CGColor` to another shows colors; on macOS it shows clear black. `spotOuterAngle` and `yFov` can be animated too.
- An animation of a material's or a material property's leaves its keys when it has ended, as those of nodes do.
- `isAnimationForKeyPaused:` and the player's `speed` say what was set; macOS keeps answering no, and 1.
- A joint's largest angle in an `SCNIKConstraint` is that joint's; set while the constraint is at work, macOS takes it for all joints.
- `presentationNode.light` (and `camera`, `geometry`, `morpher`) is the node's own object while nothing in it moves; on macOS it's always another one.

- An animation in an archive comes back with its last value and its way of calculating; macOS reads a boolean YES as NO and discrete steps as linear.
- A damaged `.scnz` gives an error; macOS never returns from some, and gives no error for others. A `.scnz` may not grow past 1 GB.
- A file that refers to itself through an `SCNReferenceNode` is loaded once. A reference in a file is only followed to another file, never to the network.

- Something below a node with a light or a camera keeps its place when a `.dae` file is turned upright (`SCNSceneSourceConvertToYUpKey`); macOS turns it twice.
- A `.dae` file's colors given as parameters (`<param ref>`) are read; on macOS they are black. An infinite or missing number is 0.
- A `.dae` that Finch writes is one XML document whatever lights are in it (macOS closes elements too soon with area and IES lights), keeps geometries' names, polygons, and all animations of nodes' places as matrices, and names its bones and skeleton. Transparent colors come back as they were. macOS reads these files as Finch does.

As on macOS, `startDelay` is a time on the clock that `CACurrentMediaTime` reads, not a delay, an `animationDidStart` block isn't called, and `animationDidStop` gets no receiver.

What macOS forgets when it copies a light (temperature, shadow map's size, mode and bias, and a few more), a camera (its own projection, the color grading) or a geometry (its program) is forgotten here too.

## Open in parts 1 to 5

- Nodes: hit tests and particle systems. They come with their parts.
- Actions with a script, and `SCNExportJavaScriptModule`: a script sees all of SceneKit's classes, so they come last.
- Sounds: AVFAudio's environment places a source by equal power only; the reverb is Finch's, not macOS's.
- Animations: a `CAKeyframeAnimation` with a path, and `valueFunction`, aren't followed.
- `SCNSliderConstraint` needs the physics to act, and `SCNAvoidOccluderConstraint` the hit tests.
- Scenes have no physics world. An animation of colors isn't kept in an archive (macOS throws an exception there).
- A `.dae` file: bump maps come from `<extra>` only, animated lights, cameras and morph weights aren't read, and Bezier curves are read as straight lines (all as on macOS). `SCNSceneSourceCheckConsistencyKey` and `SCNSceneSourceStrictConformanceKey` do nothing. Points, metalness and roughness have no place in what is written.
- `SCNText` truncated in the middle keeps a little less text than on macOS (`CTLineCreateTruncatedLine`).
- An ambient light probe has no `sphericalHarmonicsCoefficients` until there's a renderer to light it.
