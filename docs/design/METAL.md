# Metal

Finch drives no GPU yet, so its first Metal device is a software one: it does its work on
the CPU. This says where shaders come from and what can run them, which way Finch goes,
and what works so far.

**Status.** The device isn't the system default: `MTLCreateSystemDefaultDevice` answers nil,
as on a Mac without a Metal GPU, unless the program was started with
`FINCH_METAL_SOFTWARE=1`. With it, compute and drawing work and reach the window, with shaders that were compiled
before and with shader source. It becomes the default when stage 5 is done.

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
| Mesa's texture decoders (BPTC, ETC2 and EAC, ASTC) | MIT | Compressed textures | Used: trimmed copies in `Soft/mesa` |
| LLVM 20.1.8, which `userland/OpenGL/llvm.sh` builds for llvmpipe | Apache-2.0 with LLVM exception | A bitcode reader, an optimizer, a JIT | Not needed to run AIR. If the interpreter ever has to be faster, this is the one to use. |
| Clang, same tag | same | The C++ front end MSL needs; upstream has no MSL | Used for MSL source, with Finch's own `metal_stdlib` and what the language adds to C++ (`Compiler/clang.patch`) |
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
2. **MSL source: Clang**, from the same commit as the LLVM that OpenGL's llvmpipe uses (20.1.8). It runs as a
   service that turns source into AIR, so nothing else depends on it.
3. **Speed**: with LLVM there, the interpreter's program can be compiled instead. Measured on a busy 10-core M4 at 2560x1600, in CPU time a
   frame: a textured page 80-84 ms, ten blended layers of 512x512 64-66 ms, 200 rounded rectangles 62-66 ms, a gradient 48-51 ms; llvmpipe's
   (LLVM 20.1.8) 37-38, 25-26, 23-25 and 18 ms. The commonest sampling and blending (one level, four bytes a texel, one sample) have ways of
   their own, `samplePlain` and `outputPlain`, which must give the general way's numbers exactly.

## Stages

1. The device with its real limits: buffers, textures and views, heaps, samplers, queues, command
   buffers, blits, mipmaps, events and fences. **Done.**
2. Libraries and compute: metallibs, the AIR reader and interpreter, compute pipelines and
   encoders, argument buffers, function constants, reflection. **Done**, but for what's listed below.
3. Render pipelines: vertex and fragment stages, rasterization, depth, stencil, blending, multisampling,
   layers, several viewports, framebuffer fetch, visibility results. **Done**, but for what's listed below.
4. `CAMetalLayer` drawables that reach the window, then MetalKit's view and texture loader. **Done.** Core Image's Metal
   side isn't begun: `imageWithMTLTexture:` and `render:toMTLTexture:` are missing, a texture `CIRenderDestination`
   can't be made, and a context made with a device draws on the CPU.
5. Compressed textures: **done**. MSL source: **works**, but for what's listed below. Indirect command buffers; then the device becomes the default.

## Shader source

`newLibraryWithSource:` sends the source, the options and the macros to `com.apple.MTLCompilerService`, an XPC service in
`Metal.framework/XPCServices`. macOS's has the same name, so the sandbox profiles of apps (Chromium's GPU process, for one) already let
programs reach it. A program that crashes Clang ends the service and not the app; one that takes over 60 seconds or 3 GB gets an error, and
the service starts anew. What comes back is a metallib with one module, or Clang's messages.

- **The language.** `Compiler/clang.patch` adds a `Metal` language to Clang's C++: the address spaces and function kinds as keywords, the attributes
  (kept as annotations), vectors of `bool` with a byte an element, conversions between vectors, structures that are copied between
  address spaces, literals that are `float`, function constants, and errors in macOS's words for what Metal leaves out.
- **The library.** `Compiler/headers.py` writes `metal_stdlib` when the service is built, from the public Metal Shading Language
  Specification and the names of the AIR functions that compiled shaders call. Nothing in it is from Apple's headers. As on macOS a program has it without including it.
- **AIR.** Clang's code generator runs for the `spir64` target, whose address spaces are numbered as AIR's. `Compiler/air.cpp` checks what a pipeline can
  run (types, attributes, places that are taken twice), then wraps each vertex, fragment and kernel function in one that takes
  its arguments as AIR does, optimizes, and writes the metadata that says what each one is.
- **Settings.** Language versions 1.0 to 4.0 (C++14, and C++17 from 4.0), the maths modes, precise or fast functions, and macros, which macOS's service reads as
  a command line: a space ends one.
- **Building it.** `userland/Metal/clang.sh` builds the parts of Clang it needs, about an hour the first time. Without them
  `userland/Metal/build.sh` leaves the service out, and compiling source fails with an error. The service is 53 MB.
- On macOS, tests name the compiler with `FINCH_METAL_COMPILER`: a path (a process of the framework's own), or the name of an XPC service in the test's bundle.

## How it's built

| Files (userland/Metal) | What they do |
|---|---|
| `MTLSoftDevice.m` | The device: what it says it can do, and what it refuses |
| `MTLSoftResources.m` | Memory, buffers, textures and views (also over IOSurfaces and buffers), heaps, samplers |
| `MTLSoftCommands.m` | Queues, command buffers, events, fences, the blit encoder |
| `Soft/formats.cpp` | Pixel formats (57 of them), texture layout, mipmaps |
| `Soft/compressed.cpp`, `Soft/mesa/` | 52 compressed formats: BC, ETC2, EAC, ASTC (LDR); Mesa's decoders for all but BC1 to BC5 |
| `MTLSoftLibrary.m` | Metallibs, functions and their constants, reflection, argument encoders |
| `MTLSoftSource.m` | Libraries from source: asks the service |
| `clang.sh`, `Compiler/clang.patch` | The pinned Clang, and Metal's language in it |
| `Compiler/headers.py` | Metal's library, `metal_stdlib` and `simd/simd.h` |
| `Compiler/compiler.cpp`, `air.cpp` | A program into AIR: options and macros, checks, arguments and metadata |
| `Compiler/main.cpp` | The service, and its limits on time and memory |
| `MTLSoftCompute.m` | Compute pipelines and the compute encoder |
| `MTLSoftRender.m` | Render pipelines, passes, the render encoder and the parallel one |
| `Soft/draw.cpp` | Drawing: vertices, clipping, which pixels, tests, blending, resolves |
| `Soft/bitcode.cpp` | The AIR reader: LLVM bitcode into types, values, blocks and metadata |
| `Soft/program.cpp` | A function into the interpreter's program: control flow, registers, `air.*` functions |
| `Soft/exec.cpp`, `Soft/sample.cpp` | The interpreter: numbers, memory, atomics, SIMD groups; sampling and texels |
| `Soft/dispatch.cpp` | Threadgroups shared out to the CPUs, and what C sees of the rest |
| `Soft/memory.cpp` | Handles for textures and samplers, and which memory shaders may reach |
| `../QuartzCore/CAMetalLayer.m` | The layer, its drawables and when they're shown |
| `../MetalKit/MTKView.m`, `MTKTextureLoader.m`, `MTKTextureFile.m` | The view that draws at its rate or by need; images as textures; KTX and PVR files |

- Encoding makes a list of blocks. A queue runs its command buffers one at a time, in the order they
  were enqueued, on its own thread; fences and residency sets therefore have nothing to wait for.
- A wave is 32 threads. Those that go different ways take turns, block by block, and meet again as
  soon as they can. At a threadgroup barrier a wave stops until the others in its group are there.
- A draw runs its vertices 32 at a time, each index once a batch, then cuts, places and sorts primitives into tiles of
  64×64 pixels. Each CPU takes a tile and draws its primitives in order: quads of pixels, 8 to a wave,
  go through the fragment function, and what comes out is tested, blended and stored. Tests come before the function
  unless it discards, writes memory, or answers a depth, a stencil or a mask.
- Every access to memory is checked against the buffers there are: outside them reads are 0 and writes do nothing.
- Metal leaves some results open; there the interpreter does what the M4 does, found by measuring it: weights of
  1/256 for filters, explicit levels in steps of 1/64, the lengths and the logarithm for levels from gradients (and
  that a quad's diagonals count when the gradients are its own), vertices at the nearest 1/256 of a pixel, lines by the diamond
  rule or, with samples, a pixel wide across their longer way, which
  texel counts twice at a cube's corner, and float texels of fewer bits cut, not rounded.
- Compressed textures keep their blocks, so copies move bytes. A thread that reads one decodes the whole block and keeps
  the last 64, each with the bytes it came from: when those have changed, it's decoded again.
- What the M4's texture units keep of a value was measured too: 12 bits of a linear value from sRGB and of an ASTC one, 11 of EAC's, weights in
  64ths between BC's two ends (rounded to 8 bits, but not in BC4 and BC5), and a half for what a filter makes of floats that are halves or shorter.
- Textures lie in memory row by row. All storage modes are the same memory, as on Apple silicon.
- A buffer's GPU address is its address. A texture's or sampler's resource ID is an index
  into a table, with a count that makes stale ones invalid.
- A drawable is a texture over an IOSurface from the layer's own pool. Presenting waits for the command buffer, then makes the
  surface the layer's contents on the main thread (or in the caller's transaction, if the layer presents with it), and the window server
  composites it. A surface is used again when neither the layer nor the server has it. If newer frames came first, only the newest is
  shown, and the others' handlers get no time.
- `MTKView` tells its layer the drawable size when it draws, not before, and an app's own size grows with the view, both as on macOS.
  AppKit redraws a layer-backed view when a frame arrives; the view doesn't take that for a wish for another frame.
- What the device can't do, it says: the `supports...` flags are off, and what makes such an object
  answers nil with an `MTLDeviceError`.

## Where it differs from the M4's device on purpose

- Its name, limits and allocation sizes are its own, and it claims no GPU family yet.
- ASTC's HDR formats, PVRTC and packed YUV aren't there: making such a texture answers nil. What macOS stops a program for (compressed 1D, multisample
  and linear textures, 3D ones of ETC2) answers nil, too.
- Purgeable memory is never taken away.
- A copy that reaches outside a texture or buffer is cut to what's inside; Apple's result is undefined.
- The depth of a triangle that's cut at the near or far end can differ in the fourth decimal, and with it which of two
  triangles that meet there is in front.
- In a quad of pixels that two triangles share, the level taken from the quad's own gradients can differ.
- A `CAMetalLayer` takes all of macOS's pixel formats, but in those with one or two components (10, 11, 30, 31, 65) and two undocumented ones
  (550, 551) it has no drawables, as Finch's compositor can't show them. Its `contents` is an IOSurface, macOS's an image queue.
- Off screen, macOS calls presented handlers up to seconds late; Finch calls them at once.
- The texture loader also reads images with a palette, which macOS's refuses. It doesn't take ModelIO's textures, or DDS files,
  which ImageIO reads on macOS.
- The M4's compiler joins equal SIMD-group sums on both sides of a branch. Finch counts only the threads that are there.

- Under fast maths Clang 20 may add in another order than macOS's compiler, so that a sum can differ in its last bit.
- On the M4 an atomic in a fragment function is done once for each sample the pixel covers, though the function runs once. Finch does it once.
- A constant that takes one of the library's functions (`constant float x = sin(2.0);`) is an error on macOS. Finch works it out when the
  pipeline is made. So are values taken out of a vector that has none yet in a `constexpr` function: Finch's are 0.
- Arrays in threadgroup memory with an initializer hold it on Finch, and zeros on the M4.
- A program that runs on is ended, and its command buffer fails with macOS's time-out error, after 10 seconds of a processor's time
  for one group of threads. The next buffer runs; macOS may refuse some of a queue's after such an error.
- Notes that show a line of the library show Finch's, whose lines and places are its own.

## What shaders can't use yet

In source, besides what's below: `bias()` in a `constexpr sampler`, raster order groups
(accepted and not kept to), and dynamic libraries. Of 1,784 programs from Skia's and SPIRV-Cross's own tests macOS's compiler
accepts 1,753 and Finch's 1,667 of those (2026-12-27); the other 86 are tessellation, mesh functions and ray tracing.
The first error is the same for all 29 that both refuse.
Of the programs both compile, and of every twentieth of Tint's 19,073 test shaders, each function's pipeline is made by both or by
neither.

A pipeline with one of these fails to be made, with an error that names it. Of the 6,232 kernels in this Mac's own
frameworks that need no function constants, 5,012 compile, and of the 1,729 vertex and fragment functions 1,476 (2026-12-27, macOS 26.4).

- Visible and intersection function tables, ray tracing, and mesh, object and tile functions; imageblocks
- Tessellation, vertex amplification, custom sample positions, and commands encoded ahead (indirect command buffers)
- `bfloat`; bicubic filtering; 64-bit texture atomics
- Commands encoded by shaders; log states (what shaders log is dropped, as on macOS without one)
- Compute passes with counters, and what `MTL4` adds

## Tests

- `metal-compute-test`: kernels compiled by Apple's compiler, for macOS 26 and for macOS 14 (which call some functions
  otherwise), run on both and compared: numbers, control flow, threadgroups, atomics, SIMD groups, function constants, argument
  buffers, textures, samplers, reflection, errors.
- `metal-render-test`: drawing off screen, compared pixel by pixel where Metal fixes the result: coverage, culling, clipping, lines,
  points, depth, stencil, blending, formats, samples, resolves, attributes, instances, restarts, indirect draws, layers, views, sampled textures.
- `metal-source-test`: a vertex and fragment pair from source; options, versions and macros; function constants; names; the errors, word by word; parts of the language one by one (SIMD-group matrices, interpolants, array views...). On macOS it runs in an
  app with the compiler service inside, so that XPC is part of the test.
- `metal-limits-test` (Finch only): sources that end the compiler or fill its memory, and shaders that never end; what comes next works.
- `metal-compute-test source`, `metal-render-test source`: those two tests' shaders, compiled from source while they run.
- `metal-layer-test`: the layer's state, sizes, formats, spaces, drawables and presenting, the view's passes, sizes and when it draws,
  the loader's textures, and KTX and PVR files, without a window, on both.
- `metal-compressed-test`: thousands of blocks of each of the 52 formats, whose texels must be the M4's to the last bit; levels, filters, cubes, arrays, 3D,
  copies, views.
- `metal-window-test`: frames from a `CAMetalLayer` (another thread's, and in transactions) and from `MTKView` (at its rate, told to, by need) on
  a headless window server's screen (Finch only).
- `metal-device-test`: all of stage 1, run on this Mac's GPU and on the software device, and compared.
- `metal-devices-test`: no device unless asked for (Finch only).
- `metal-test`: descriptors.
