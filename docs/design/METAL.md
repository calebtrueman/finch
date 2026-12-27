# Metal

Finch drives no GPU yet, so its first Metal device is a software one: it does its work on
the CPU. This says where shaders come from and what can run them, which way Finch goes,
and what works so far.

**Status.** The device isn't the system default: `MTLCreateSystemDefaultDevice` answers nil,
as on a Mac without a Metal GPU, unless the program was started with
`FINCH_METAL_SOFTWARE=1`. It becomes the default when render and compute pipelines do
what apps expect of them. Until then a device would send apps down a path that fails later.

## Shaders

Apps bring shaders in two forms:

- **AIR**, in a `.metallib` made when the app was built. A metallib is a small container
  around one LLVM bitcode module a function. The bitcode is ordinary LLVM IR (after
  LLVM's optimizer) which calls some hundreds of `air.*` functions for what Metal adds
  (maths, textures, atomics, barriers, SIMD groups), with metadata that says how a function's arguments
  are bound. Core Image, MetalPerformanceShaders and nearly every app that has Metal
  code of its own use this form.
- **Metal Shading Language source**, compiled at run time (`newLibraryWithSource:`). It's
  C++14 with address spaces, attributes and a large header library. Chromium, WebKit,
  Skia and game engines generate it.

### What there is to build on

| Piece | Licence | What it gives | Verdict |
|---|---|---|---|
| Mesa 25.0.7, as built here for OpenGL | MIT | softpipe, NIR, GLSL. `libGL.dylib` is 14 MB; the build folder is 122 MB. | Nothing in it reads AIR. Its CPU interpreter (TGSI) has no 64-bit pointers, which AIR is full of. NIR stays the way to the M4's GPU later. |
| Mesa's llvmpipe and lavapipe, SPIR-V and OpenCL paths | MIT | Fast CPU rendering, Vulkan | Need LLVM, and AIR would still have to become SPIR-V |
| Mesa's texture decoders (S3TC, RGTC, BPTC, ETC, ASTC) | MIT | Compressed textures | Use them; they stand alone |
| LLVM 22.1.8 (Finch's libc++ is from that tag) | Apache-2.0 with LLVM exception | A bitcode reader, an optimizer, a JIT | A dylib of 148 MB with every target, perhaps 40 MB with one. Not built here; see below. |
| Clang, same tag | same | The C++ front end MSL needs; upstream has no MSL | The way to MSL source. Needs Finch's own `metal_stdlib` and attribute support. |
| Iridium and Indium (Darling), metal2vulkan | Darling's need a per-file check; LGPL-3.0 | AIR to SPIR-V | Not used |
| libfloor's Clang | GPL-2.0 project around it | Clang that writes AIR | Not used |
| Apple's `metal` compiler and headers | proprietary | | Only on the build Mac, to make test shaders; never in the repo or the image |

### The choice

1. **AIR: Finch's own reader and interpreter**, no LLVM. The bitcode format is documented and stable, and
   only what the Metal compiler produces has to be read. The interpreter runs 32 threads (one SIMD
   group) through each instruction at once, so its overhead is shared between them and the inner loops are plain
   vector code. It costs under 2 MB in Metal.framework, no disk or build time to speak of, needs no
   memory that is both written and run (hardened apps don't allow that), and is an exact reference
   for the GPU driver that comes later. It's slower than compiled code.
2. **MSL source: Clang**, later, and only after the main session agrees to the build. The estimate, not a
   measurement: a sparse checkout of `llvm` and `clang` (about 1 GB), a release build with one target
   (3 to 4 GB, one to two hours with three jobs), and 60 to 80 MB in the image. It would run as a
   service that turns source into AIR, so nothing else depends on it. Until then
   `newLibraryWithSource:` fails with an error that says why.
3. **Speed**: with LLVM there, the interpreter's program can be compiled instead. Not planned until something needs it.

## Stages

1. The device with its real limits: buffers, textures and views, heaps, samplers, queues, command
   buffers, blits, mipmaps, events and fences. **Done.**
2. Libraries and compute: metallibs, the AIR reader and interpreter, compute pipelines and
   encoders, argument buffers, function constants, reflection. **Done**, but for what's listed below.
3. Render pipelines: vertex and fragment stages, rasterization, depth, stencil, blending, multisampling.
4. `CAMetalLayer` drawables that reach the window, then MetalKit's view and texture loader, and Core Image.
5. Compressed textures; indirect command buffers; MSL source; then the device becomes the default.

## How it's built

| Files (userland/Metal) | What they do |
|---|---|
| `MTLSoftDevice.m` | The device: what it says it can do, and what it refuses |
| `MTLSoftResources.m` | Memory, buffers, textures and views (also over IOSurfaces and buffers), heaps, samplers |
| `MTLSoftCommands.m` | Queues, command buffers, events, fences, the blit encoder |
| `Soft/formats.cpp` | Pixel formats (57 of them), texture layout, mipmaps |
| `MTLSoftLibrary.m` | Metallibs, functions and their constants, reflection, argument encoders |
| `MTLSoftCompute.m` | Compute pipelines and the compute encoder |
| `Soft/bitcode.cpp` | The AIR reader: LLVM bitcode into types, values, blocks and metadata |
| `Soft/program.cpp` | A function into the interpreter's program: control flow, registers, `air.*` functions |
| `Soft/exec.cpp`, `Soft/sample.cpp` | The interpreter: numbers, memory, atomics, SIMD groups; sampling and texels |
| `Soft/dispatch.cpp` | Threadgroups shared out to the CPUs, and what C sees of the rest |
| `Soft/memory.cpp` | Handles for textures and samplers, and which memory shaders may reach |

- Encoding makes a list of blocks. A queue runs its command buffers one at a time, in the order they
  were enqueued, on its own thread; fences and residency sets therefore have nothing to wait for.
- A wave is 32 threads. Those that go different ways take turns, block by block, and meet again as
  soon as they can. At a threadgroup barrier a wave stops until the others in its group are there.
- Every access to memory is checked against the buffers there are: outside them reads are 0 and writes do nothing.
- Metal leaves some results open; there the interpreter does what the M4 does, found by measuring it: weights of
  1/256 for filters, explicit levels in steps of 1/64, the logarithm for levels from gradients, which
  texel counts twice at a cube's corner, and float texels of fewer bits cut, not rounded.
- Textures lie in memory row by row. All storage modes are the same memory, as on Apple silicon.
- A buffer's GPU address is its address. A texture's or sampler's resource ID is an index
  into a table, with a count that makes stale ones invalid.
- What the device can't do, it says: the `supports...` flags are off, and what makes such an object
  answers nil with an `MTLDeviceError`.

## Where it differs from the M4's device on purpose

- Its name, limits and allocation sizes are its own, and it claims no GPU family yet.
- No BC, ETC or ASTC textures yet: making one answers nil.
- Purgeable memory is never taken away.
- A copy that reaches outside a texture or buffer is cut to what's inside; Apple's result is undefined.

- Two derivatives' lengths are exact. The M4's are up to 2% off when they go across both axes, so a level can
  differ by about 1/50 there.
- The M4's compiler joins equal SIMD-group sums on both sides of a branch. Finch counts only the threads that are there.

## What shaders can't use yet

A pipeline with one of these fails to be made, with an error that names it. Of the 6,232 kernels in this Mac's own
frameworks that need no function constants, 5,012 compile (2026-12-27, macOS 26.4).

- Visible and intersection function tables, ray tracing, and mesh, object and tile functions; imageblocks
- `bfloat`; bicubic filtering; 64-bit and compare-and-exchange texture atomics
- Stage-in for kernels; commands encoded by shaders; logging
- Compute passes with counters, and what `MTL4` adds

## Tests

- `metal-compute-test`: kernels compiled by Apple's compiler, for macOS 26 and for macOS 14 (which call some functions
  otherwise), run on both and compared: numbers, control flow, threadgroups, atomics, SIMD groups, function constants, argument
  buffers, textures, samplers, reflection, errors.
- `metal-device-test`: all of stage 1, run on this Mac's GPU and on the software device, and compared.
- `metal-devices-test`: no device unless asked for (Finch only).
- `metal-test`: descriptors.
