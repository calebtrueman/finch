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
   (LLVM 20.1.8) 37-38, 25-26, 23-25 and 18 ms. The design is below. The commonest sampling and blending (one level, four bytes a texel, one sample) have ways of
   their own, `sampleWave` and `outputPlain`, which must give the general way's numbers exactly.

### How long ordinary frames take

`finch-metal-bench` on the same M4 with other work going on (2026-12-28; that work differs from run to run, so the processors' time says more than the clock's). First, threads that use
the same texture were given their texels 32 at once (`texels.cpp`, `sampleWave` and `spots` in `sample.cpp`); then blending, depth tests and resolves of the commonest kinds got vectors,
flat inputs went into registers a quad at a time, and what a kernel asks about its threads was looked up once a dispatch and not once a wave.

| Frame | At first | Texels | Now | All processors at first | Now |
| --- | --- | --- | --- | --- | --- |
| A window with blurred panels | 30 ms | 19-20 | 14-15 | 138-140 ms | 88-93 |
| 800x600, a few thousand triangles, 4 samples | 25-29 ms | 11-12 | 9-10 | 119-125 ms | 52 |
| The same with 1 sample | 15-17 ms | 6 | 5-6 | 71-77 ms | 34-35 |
| A chain of image filters in kernels | 394-537 ms | 97-107 | 103-110 | 1,923-1,937 ms | 641-652 |
| MetalPerformanceShaders' filters | 906-1,016 ms | 337-338 | 274-300 | 4,275-4,361 ms | 1,760-1,818 |

Then the small draws of a pass were put together, and what WebGL asks for with four samples got quicker ways: a depth with a stencil beside it that isn't used, tests after functions
that say which samples they're for (what's hidden already isn't run at all), and reads of single samples. ANGLE's 100 cubes of about 60 pixels at 800x600 took 49 ms, or 111 with four
samples; now 12 and 27, on the same busy Mac. `sin`, `cos`, `exp`, `log` and `pow` work on a wave at once (`quick.h`); a noise shader over the picture takes half as long.

Compressed, 1D, 3D and cube textures, anisotropic filters, border colours and comparisons still go thread by thread, and targets other than RGBA8 and BGRA8 pixel by pixel.
In the kernels most of what's left is the interpreter itself: many small instructions, each a call.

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
5. Compressed textures: **done**. MSL source: **works**, but for what's listed below. Indirect command buffers and tessellation: **done**. Whether the device becomes the default is a question of its own (below).

## Shader source

`newLibraryWithSource:` sends the source, the options and the macros to `com.apple.MTLCompilerService`, an XPC service in
`Metal.framework/XPCServices`. macOS's has the same name, so the sandbox profiles of apps (Chromium's GPU process, for one) already let
programs reach it. A program that crashes Clang ends the service and not the app; one that takes over 60 seconds or 3 GB gets an error, and
the service starts anew. What comes back is a metallib with one module, or Clang's messages.

One process compiles all that an app asks for, so its end interrupts programs that did nothing, and some are sent to it while it's already dying. Each one
that was interrupted is sent once more, alone, and only after the service has answered an empty message; what ends the service then too was at fault
itself and is refused. `metal-limits-test` has two such programs among 24 at once.

- **The language.** `Compiler/clang.patch` adds a `Metal` language to Clang's C++: the address spaces and function kinds as keywords, the attributes
  (kept as annotations), vectors of `bool` with a byte an element, conversions between vectors, structures that are copied between
  address spaces, literals that are `float`, function constants, and errors in macOS's words for what Metal leaves out.
- **The library.** `Compiler/headers.py` writes `metal_stdlib` when the service is built, from the public Metal Shading Language
  Specification and the names of the AIR functions that compiled shaders call. Nothing in it is from Apple's headers. As on macOS a program has it without including it.
- **AIR.** Clang's code generator runs for the `spir64` target, whose address spaces are numbered as AIR's. `Compiler/air.cpp` checks what a pipeline can
  run (types, attributes, places that are taken twice), then wraps each vertex, fragment and kernel function in one that takes
  its arguments as AIR does, optimizes, and writes the metadata that says what each one is.
- **Dynamic libraries.** Compiled with `libraryType` dynamic, functions that aren't `static` stay visible, by the names Apple's compiler gives them: so libraries
  of Metal's tools and ones compiled on Finch can call each other's. For that a structure's members are arguments of their own and structures come back as values, as in AIR
  (`clang.patch`). The library keeps its code as AIR. When a pipeline is made, what its function calls is looked for in the library itself, in `preloadedLibraries`, then in those
  its own list names, in order and through all that they name, and is put into the program: a call into another library costs nothing extra.
- **Pointers to functions** (`MTLSoftFunctions.m`). A pointer is a function's number among those linked with the pipeline. Where something is called through one, the bodies of all linked
  functions that take and give the same types are put into the program, and threads go to the one they call; so there is no call at run time, but a program grows with the number of functions,
  and with `maxCallStackDepth` as the exponent. More than 20,000 bodies are refused when the pipeline is made. A function with constants of its own gets its module read once more. A table is
  a number and the pointers after it, and its `gpuResourceID` its address.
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
| `MTLSoftArchive.m` | Binary archives: which functions of which pipelines were added, not their code |
| `MTLSoftFiles.m` | File queues: plain files and those of `MTLIOCompressor.m` into memory, buffers and textures; order, barriers, events, cancelling |
| `MTLSoftOptional.m` | What belongs to features the device says it hasn't |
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
| `MTLSoftIndirect.m`, `Soft/commands.cpp` | Indirect command buffers: as the CPU encodes them, and as shaders do |
| `Soft/draw.cpp` | Drawing: vertices, clipping, which pixels, tests, blending, resolves |
| `Soft/tessellate.cpp`, `Soft/mesa/tessellator.h` | Patches into triangles: Direct3D 11's reference tessellator (Microsoft's, from Mesa) |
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
- Patches become triangles by the reference that Direct3D 11's tessellators follow; the places are the M4's to the last bit (1,016 sets of factors).
  The scale is rounded to a half, its product with a factor isn't. Which corner each triangle begins with and the order they're drawn in aren't the reference's;
  they were worked out from the M4 (432 sets of factors, all the same). In patches of more than about a thousand triangles the M4 draws
  the inside in blocks; Finch doesn't, so there triangles of one patch that cover each other may be drawn in another order. Metal promises none.
- A draw runs its vertices 32 at a time, each index once a batch, then cuts, places and sorts primitives into tiles of
  64×64 pixels. Each CPU takes a tile and draws its primitives in order: quads of pixels, 8 to a wave,
  go through the fragment function, and what comes out is tested, blended and stored. Tests come before the function
  unless it discards, writes memory, or answers a depth, a stencil or a mask. When the function reads the targets, or
  has something in a raster order group, a quad waits until the ones before it at its place have left the function; which group doesn't matter.
- Small draws of a pass wait for each other: their vertices are run side by side, and each tile then has all their primitives, in the draws' order. What writes to memory,
  patches, and draws of 32,768 vertices and more run by themselves, after those before them. A barrier ends the waiting, as the pass does.
- Each queue shares its buffers' work out on threads of its own, so one with work that's slow or never ends doesn't take them from the others. They run at the default
  quality of service, below the window server and an app's main thread. A drawable is shown when the buffers that use its texture have run, whatever else there is.
- Every access to memory is checked against the buffers there are: outside them reads are 0 and writes do nothing.
- Metal leaves some results open; there the interpreter does what the M4 does, found by measuring it: weights of
  1/256 for filters, explicit levels in steps of 1/64, the lengths and the logarithm for levels from gradients (and
  that a quad's diagonals count when the gradients are its own), vertices at the nearest 1/256 of a pixel, lines by the diamond
  rule or, with samples, a pixel wide across their longer way, which
  texel counts twice at a cube's corner, and float texels of fewer bits cut, not rounded.
- Between the texels of a volume the M4 keeps 16 bits or so; the interpreter works it out in full, so results differ by up to 1.4e-5 (measured), and in
  volumes of halves sometimes by the last bit.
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
- An indirect command is a record of numbers, addresses and handles in memory shaders can't reach by a pointer. A shader names it by its buffer's
  handle and its index. The encoders read the records when the command buffer runs, so what a kernel wrote just before counts. Like macOS's,
  an indirect command buffer doesn't hold on to what its commands use; a pipeline that's gone by then isn't run.
- What the device can't do, it says: the `supports...` flags are off, and what makes such an object
  answers nil with an `MTLDeviceError`.

## Where it differs from the M4's device on purpose

- Its name, limits and allocation sizes are its own, and Common1, 2 and 3 are the only GPU families it claims, with one known gap: LZBitmap in file queues (below).
- A sample position from 31/32 on is taken as 15/16. The M4 rounds it to a whole pixel, which its position register can't hold: the sample lands at 0, and the next one's place changes too.
- What a linear filter makes of a texture between its texels can differ from the M4's by about 1/8000 for formats of 8 bits, 1/4000 at most.
  At the texels, and for formats of 32 bits, it's the same.
- A vector of `bool` can't be added to another; macOS's compiler takes `bv + bv`.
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
- With several samples, a raster order group holds on the M4 between fragments that share a sample. Finch orders all of a pixel's. The M4 also runs a function
  once for a pixel that two triangles of a strip share, or twice where it cuts a triangle at the picture's edge; Finch once for each triangle.
- In a pass of many layers the M4 resolves depth and stencil for the first only (colors for all). Finch resolves all.
- macOS's compiler gives a `half`'s bits as a number when `quad_shuffle_rotate_up` and its like turned it round and it's made a `float`. Finch gives its value.
- Arrays in threadgroup memory with an initializer hold it on Finch, and zeros on the M4.
- A program that never ends is ended, and its command buffer fails with macOS's time-out error. After a second of a processor's time for one group of threads the
  interpreter looks whether everything it works with is as it was some rounds before, with nothing written in between: then it can't end. What counts on without
  repeating, or waits for memory to change, is ended after 10 seconds. Work that's only long runs to its end. The next buffer runs; macOS may refuse some of a queue's
  after such an error.
- Who runs programs it doesn't know, as a browser does, can set how long a queue's buffers may take: `FinchMTLCommandQueueSetTimeLimit(queue, seconds)`, a private export
  beside `FinchMTLCreateSoftwareDevice`. It's time on the clock from the buffer's start, without what it waits for events, and ends in the same error.
- Where three faces of a cube meet a filter takes the texel of the face across x for the one that's missing, as the M4 does, and for formats of fixed point 3/8 of that and 5/16 of each other.
- `sin`, `cos`, `exp`, `log` and `pow` give the `float` nearest to the true value but for a few in millions. The M4's `sin` may be a bit or two off, so noise functions that multiply it by 43758 differ in a few pixels.
- `newFunctionWithName:` for a function of a dynamic library gives nil and an error, where macOS's ends the app, and so does loading a library of another kind as a dynamic one.
- Calling a null, a pointer to a function of another type or one from outside a table gives zeros. Calls through pointers from deeper than `maxCallStackDepth` end the command buffer with
  `MTLCommandBufferErrorStackOverflow`; a GPU may do anything there. What the M4's compiler refuses with an error of the driver's own domain is `MTLLibraryErrorCompileFailure` here, with the same words.
- Notes that show a line of the library show Finch's, whose lines and places are its own.

## What shaders can't use yet

In source, besides what's below: `bias()` in a `constexpr sampler`. Of 1,784 programs from Skia's and SPIRV-Cross's own tests macOS's compiler
accepts 1,753 and Finch's 1,667 of those (2026-12-27); the other 86 were tessellation (since done), mesh functions and ray tracing.
The first error is the same for all 29 that both refuse.
Of the programs both compile, and of every twentieth of Tint's 19,073 test shaders, each function's pipeline is made by both or by
neither.

Run, not only compiled: 5,022 kernels and fragment functions of those programs, one thread or pixel each on the same inputs (2026-12-27), gave the M4's result to the
last bit in 4,770 cases (479 of them write nothing that can be seen) and nearly it in 90. In 8 the M4's compiler finds that an argument isn't used and Finch's doesn't. The
other 154 differ. 124 of them ask for other threads' values in a SIMD group that has one thread; they were sorted out by the functions they call. The other 30 were gone through
one by one again (2026-12-28), from their source and inputs alone:

| Programs | Why they differ | |
|---|---|---|
| 7: `constant-array` (2), `constant-composites` (2), `defer-parens` (2), `complex-composite-constant-array` | The given index, 2, is past the end of an array or vector of two | Confirmed: undefined |
| 6: `unord-relational-op` (4), `spec-constant` (2) | They add two constants of 1.4e-45. macOS's compiler does it and keeps the denormal; Finch gives 0, as the M4 does while running | Confirmed: may be flushed |
| 6: `coherent-image-atomic` (2), `pixel-interlock-ordered` (2), `image-array-atomic`, `image-atomic-mismatch-sign` | Atomics on textures made without `MTLTextureUsageShaderAtomic`, in a format of four components; the last also uses slices that aren't there | Confirmed: not allowed |
| 6: `BlendColorDodge`, `BlendSoftLight`, `texture-sampling-fp16` (2), Tint's `acos` (2) | The last bit of a half or float. Worked out exactly, the blends give -2.52679 (M4 -2.52930, Finch -2.53125) and -15.8958 (-15.9063, -15.8984), `acos` 0.249999996 (0.24999998, 0.25) | Confirmed: rounding |
| 1: `InterpolantIn` | The M4 drops a conversion to half and back: 0.30625 where a half has 0.30615 | Confirmed: rounding |
| 2: `inverse` | Only what lies between a matrix's columns of three, which Finch copies | Confirmed: padding |
| 1: `implicit-integer-promotion` | All results are no number in both, with other bits | Confirmed |
| 1: `texture-access-function.swizzle` | `gather_compare` on a color's cube array. Metal has it for depth formats only. The M4 answers 0 here and the plain gather for 2D, which Finch gives for all | Open by the specification; the 0 isn't explained |

Programs that may index past an end are no longer given to a real GPU: two of them ended in GPU errors. Vertex functions'
own results and several threads at once aren't covered by this; the tests below do that for fewer programs.

A pipeline with one of these fails to be made, with an error that names it. Of the 6,232 kernels in this Mac's own
frameworks that need no function constants, 5,012 compile, and of the 1,729 vertex and fragment functions 1,476 (2026-12-27, macOS 26.4).

- Visible and intersection function tables, ray tracing, and mesh, object and tile functions; imageblocks
- Vertex amplification
- `bfloat`; bicubic filtering; 64-bit texture atomics
- In indirect commands, macOS 26's ways to say how to draw (`setCullMode:` and the like): they end in an exception, `APINotSupported`, as on the M4
- Files compressed with LZBitmap, a format Finch hasn't: `MTLIOCreateCompressionContext` refuses it, and loading a compressed chunk ends in an error status, never in other bytes.
  The other four methods work
- Log states (what shaders log is dropped, as on macOS without one)
- Compute passes with counters, and what `MTL4` adds

An app that uses one of these without asking gets no "unrecognized selector": every method of the protocols is there (`metal-missing-test`). Making the object fails, with
Metal's own error for a device without the feature where the call has one. Setting such objects does nothing, as there are none. Drawing with mesh or tile functions fails the
command buffer; macOS's encoders raise an exception there.

**Precompiled libraries of apps** (2026-12-28, the apps on this Mac, read only): of 172 functions in 18 .metallib files 165 become a program that runs, and all 351 of 17 libraries
that lie inside executables (Chromium's Skia and ANGLE, Flutter's Impeller, Zed, cmux, FFmpeg). The other seven aren't vertex, fragment or kernel functions. None of them were drawn with here.

## Whether it should be the default

Not yet. Until then Finch's own frameworks get the software device by naming it: `FinchMTLCreateSoftwareDevice` (`MTLRuntime.m`, a private export), which needs no variable
and leaves the default as it is.

Not yet. "No device" is a state programs know well; a device they can't use, or that's slower than what they do without one, is worse.
Read in the sources (2026-12-27: Chromium 84d92ed5b64a, ANGLE b96aa2130208, Dawn 799aeec2346f, Skia 0a22edf288f3, WebKit c64d0eecdb57), this is
what happens without a Metal device:

| Program | Without a device | What it asks of one |
|---|---|---|
| Chromium's pages | The GPU process falls back to the software compositor: Skia draws on the CPU. SwiftShader isn't used unless `--enable-unsafe-swiftshader` or `--use-angle=swiftshader` says so. | ANGLE's Metal back end; Graphite ends the process when the device claims none of Apple7-9 and Mac2 |
| Chromium's WebGL and WebGPU | None | ANGLE: may ask for Mac2 or Apple1. Dawn: takes a device without families for one of the oldest Macs |
| WebKit's WebGL | None | Mac2 |
| WebKit's WebGPU | None | Apple4 or Mac2 |

So what the software device has to beat for pages is Skia's (or CoreGraphics') drawing on the CPU, not llvmpipe and not SwiftShader. CoreGraphics, one thread,
took 0.4-0.6 ms for the textured page (a copy), 13-16 for the ten layers, 3.6-5.2 for the rounded rectangles and 9.1-9.8 for the gradient; the software
device with all ten cores 11-16, 9-10, 8.5-10 and 6.5-6.8. It uses many times the processor time for the same picture.
What it can give that they lack is WebGL, WebGPU and the programs that need Metal and have nothing else.

**Families.** Each stands for a list of things (Apple's feature tables, 2022, which still have the Common families) that must all work, with a test for each,
before the device claims it. **Common1, Common2 and Common3 are claimed** (all rows gone through again on 2026-12-28),
with one gap: file queues don't load what is compressed with LZBitmap. Common1:

| Common1 has | Test |
|---|---|
| MetalKit | `metalkit-test`, `metal-layer-test` |
| 10-bit wide color, 16-bit depth, stencil views, two colors blended from one function, copies between multisample textures | `metal-render-test`, `metal-device-test`, `metal-common-test` |
| Textures in buffers, heaps | `metal-device-test`, `metal-compute-test` |
| Anisotropic filters, coordinates of 16 bits, store actions said late, uniform values | `metal-common-test` |
| Limits on a sampler's levels, function constants, bits extracted, inserted and reversed | `metal-compute-test` |
| SIMD-group barriers | `metal-source-test` |
| Sample positions of the app's own | `metal-common-test` |
| Fast resource loading (file queues) | `metal-files-test`, `metal-missing-test`; LZBitmap is the gap. The table lists this row for every family. It was overlooked when Common1 was first claimed, and built on 2026-12-28 |

Common2:

| Common2 adds | Test |
|---|---|
| MetalPerformanceShaders | Not promised by a family on Finch (below) |
| Compressed volume textures | `metal-compressed-test` |
| Arrays of textures (read, written), arrays of samplers | `metal-common-test` |
| Cube arrays | `metal-common-test`, `metal-compute-test`, `metal-render-test` |
| Samplers that compare | `metal-common-test`, `metal-compute-test` |
| Counting samples, base vertex and instance, buffers written by vertex and fragment functions | `metal-common-test`, `metal-render-test` |
| Store and resolve at once | `metal-common-test` |
| Indirect draws and dispatches | `metal-render-test`, `metal-compute-test`, `metal-common-test` |
| Indirect command buffers | `metal-indirect-test` |
| Tessellation | `metal-tessellation-test` |

Common3:

| Common3 adds | Test |
|---|---|
| Raster order groups, on buffers, textures, colors and in argument buffers | `metal-common3-test` |
| Layered rendering, also to textures with samples; several viewports | `metal-render-test`, `metal-common3-test` |
| Depth resolved by filter, stencil resolved | `metal-common3-test` |
| Stencil values from fragment functions | `metal-common3-test` |
| Textures read and written by any function | `metal-common3-test`, `metal-claims-test` |
| Permuting values in a quad | `metal-common3-test`, `metal-compute-test` |
| Threadgroups of uneven sizes | `metal-common3-test`, `metal-compute-test` |

**Mac2 isn't claimed.** ANGLE, which is WebGL in Chromium and WebKit, starts only on a device that claims Mac2 or Apple1, so there is no WebGL until one is claimed.
What ANGLE uses of Mac2 works (2026-12-28):

| ANGLE uses | Test |
|---|---|
| Outputs that function constants choose, passes without targets, swizzled views, cubes, interpolants in templates | `metal-mac2-test` |
| Read-write textures with raster order groups (pixel local storage) | `metal-common3-test` |
| Store and resolve at once, depth and stencil resolved, stencil values from functions, base vertex and instance | `metal-common-test`, `metal-common3-test` |
| Threadgroups of uneven sizes | `metal-compute-test` |
| BC textures | `metal-compressed-test` |
| Barriers in render passes | None of their own: draws run one after another, so there is nothing to wait for |

ANGLE itself was run on it by hand: macOS's own copy (WebKit's), in a test program in which the device answered yes to Mac2, about 96 pictures from OpenGL ES 3,
each compared with the M4's. It isn't in the repository, as it needs Apple's library. Nearly all pictures are the same or 1/255 off. The others:
anisotropic filtering, up to 4/255; directions with x equal to y in cubes, up to 12/255 where rounding decides the texel; and pixels on the line where the M4 cuts
a triangle, whose function runs there twice with part of the samples each time (`gl_SampleMaskIn`). Chromium and WebKit themselves haven't been run on it.

Of the rest of Mac2, float atomics and cubes that are read and written work too (`metal-mac2-test`). So do dynamic libraries (`metal-dynamic-test`) and pointers to functions (`metal-functions-test`). It still lacks mesh functions,
ray tracing in compute functions, and what MetalPerformanceShaders needs to be claimed. MetalFX and device notifications haven't been looked at. Apple7 and up need those too.

Of the single queries, those are answered with yes that `metal-claims-test` or another test shows to work: read-write textures of tier 2, argument buffers of tier 2,
levels asked for in shaders, interpolants, barycentric coordinates. dynamic libraries and function pointers, in kernels and in render pipelines. `supportsRaytracing` and the like say no.

It becomes the default when a family can be claimed honestly and one of these holds: the window server or an app that has no other way needs it, or it is faster
for pages than drawing without it.

## Compiling shaders with LLVM (a design; nothing of it is begun)

**What takes the time.** Shares of the processor time of each scene (samples, 2026-12-27):

| Scene | Sampling | Inputs, blending and storing | The function's own instructions | Coverage |
|---|---|---|---|---|
| A textured page | 57% | 32% | under 1% | 6% |
| Ten blended layers | 46% | 44% | 1% | 5% |
| Rounded rectangles | - | 62% | 20% | 12% |
| Gradient | - | 64% | 16% | 10% |

So compiling only the shader's instructions would gain next to nothing for a 2D program. What's compiled has to be the whole way of a quad: inputs, function, texture
and blending, for the formats and states at hand. That's what llvmpipe does, and with the same LLVM it's 2 to 3 times as fast as the interpreter here (CPU times above).
That's also what to expect: it would not reach CoreGraphics on a page that is a copy. Compute kernels and long fragment functions gain more; how much
has to be measured first (step 1).

**What's compiled.** `program.cpp` already turns AIR into blocks in an order that brings threads together again, with registers and constants placed. It gets a second
back end: where it now chooses a handler for an instruction, it also notes the operation and its types, and `jit.cpp` writes LLVM IR from that list. So both ways
share the reader, the checks and what's refused, and there's one place where AIR is understood. Compiling the bitcode itself with LLVM's reader was
the other choice: less to write for arithmetic, but masks, block order, memory checks and all `air.*` functions would exist twice.

- *Width.* The interpreter works on 32 threads. A component of 32 would fill 8 of NEON's 32 registers, so compiled code takes a quad (4 threads, one register)
  through as much as it can, eight times. Only where threads of a SIMD group see each other (`simd_*`, threadgroup barriers) do all eight meet: the function is cut there,
  and what lives across the cut goes to the register file. Quads that agree on a branch jump; others go on with a mask, in the interpreter's block order.
- *Anything rare stays a call.* Compiled code can store its operands in the register file and call the interpreter's handler for one instruction. The
  first version does that for everything but arithmetic, loads and stores, so it's complete from its first day and gets faster piece by piece.
- *Memory.* The check of every access stays: the smallest and largest address of a quad against the last range that fitted, inline; the handler otherwise.
- *Numbers.* The same bits as the interpreter's: no fast-math flags of our own, the same C++ functions for `sin`, `pow` and the rest, the same rounding in filters. The interpreter
  stays the reference, and any difference is a bug in the compiled code.
- *Textures and blending.* A pipeline's formats, blending and depth state are known when it's made, so its output code is compiled with it. Textures and
  samplers are known at the draw: a function has variants by format, filter and address modes, four at most and then the general way by a call.

**When.** A pipeline is usable at once, on the interpreter. After some thousand waves it's compiled on a background thread and swapped between two draws.
Short-lived programs never load LLVM, and no frame waits for the compiler.

**Where.** A library of its own (`Metal.framework/Versions/A/Libraries/libMetalJIT.dylib`), opened the first time something is to be compiled, with LLVM 20.1.8 inside and none of
its symbols visible, as `libGL.dylib` has it. `userland/OpenGL/llvm.sh` builds what's needed already (core, ORC or MCJIT, AArch64), so nothing new is imported; both could share one library later.

**Writable code.** As for llvmpipe (`userland/OpenGL/mesa-jit.py`): `MAP_JIT` memory, function addresses signed on the way out and stripped on the way in. A hardened program without the
`allow-jit` entitlement can't have it, and stays on the interpreter. That's the usual state of apps, so the interpreter's speed matters whatever is built here.
Compiling in the service instead doesn't help: its result would be unsigned code just the same. Which entitlements the browsers' GPU processes have must be checked before step 2.

**Steps, each of which can end it.**

1. By hand, in C++: the whole way of a quad for two scenes (layers, rounded rectangles) as compiled code would do it. If that isn't at least twice as fast, stop: LLVM won't do better.
   What it shows may go into `samplePlain` and `outputPlain`, which every program gets.
2. `jit.cpp` with arithmetic, control flow, loads and stores; handlers for the rest. `metal-compute-test`, `metal-render-test` and the shader corpus on both ways, bit for bit.
3. Inputs, depth and output code by pipeline state.
4. Sampling variants.
5. Compiling in the background, limits on memory and time (a pipeline that takes too long stays interpreted), and the tests of `metal-limits-test` again.

It costs a library of tens of megabytes, a second way to run each instruction to keep right, and memory that can be written and run in programs that allow it.

## MetalPerformanceShaders

`userland/MetalPerformanceShaders`, laid out as macOS's: the frameworks inside it hold the classes. What isn't there yet has no class at all, and
`MPSSupportsMTLDevice` says no as long as kernels that Apple's headers declare are missing, so that programs that ask do without.

This is a known difference from Apple's feature table, which lists MetalPerformanceShaders among what the GPU families bring. On Finch a family speaks for
Metal itself, and `MPSSupportsMTLDevice` alone for this framework: that is the job its header gives it. A program that takes a family as a promise
of MetalPerformanceShaders, without asking, may miss a class.

| Part | State |
|---|---|
| MPSCore | Kernels' base, images, matrices, vectors, states, command buffers, the unarchiver (`mps-core-test`); arrays, their views, copies and temporaries (`mps-ndarray-test`) |
| MPSImage | Bases for one and two sources, arithmetic, thresholds, area minimum and maximum, dilate and erode, convolution, Laplacian, box, tent, Gaussian, Sobel, median, transpose, integrals, statistics, reductions, bilinear and Lanczos scaling (`mps-image-test`); histograms, equalization and specification, pyramids, distance transform, keypoints, the guided filter, Canny's edges, lines, copies to and from matrices (`mps-image2-test`); conversions between colour spaces, kinds of alpha and formats (`mps-conversion-test`) |
| MPSMatrix | All: products with matrices and vectors, copies, LU and Cholesky decompositions, triangular, LU and Cholesky solutions, softmax, its logarithm and gradients, the largest values, Philox and MTGP32 random numbers (`mps-matrix-test`) |
| MPSNDArray (the kernels on arrays), MPSNeuralNetwork, MPSRayIntersector, MPSFunctions, MPSBenchmarkLoop | None |

- Memory of temporary objects belongs to their command buffer (`FinchMPSPool`): what one gives back when its `readCount` reaches 0 serves the next that asks
  for the same kind of texture, or for a buffer that is no longer. Heaps aren't used, so the hints about them do nothing.
- Misuse ends the program with a message, as on macOS; the words are Finch's.
- `temporaryImageWithCommandBuffer:textureDescriptor:featureChannels:` gives the width and number of images the documentation says. macOS 26.4's divides the width by the
  slices of an image, and counts slices as images.
- The filters are kernels in Metal's language (`MPSImage/MPSImage.metal`), compiled when Finch is built by its own compiler and kept in the framework's
  `__TEXT,__metallib`; nothing compiles source while a program runs. `MPSCore/MPSKernels.h` is what they and the code that encodes them agree on. They say what the documentation does, plainly, and nothing is tuned.
- Where macOS 26.4's filters do something else than documented, Finch's keep to the documentation: a dilation's or erosion's middle column of values counts
  (macOS takes it for 0); medians and integrals take a negative offset (macOS looks at the last column); Lanczos leaves alone what's below its clip (macOS writes rows there too).
  Its offset counts for nothing on either.
- A Gaussian's weights are the function's own (over each pixel, or at its middle when sigma is below 1); macOS's are put together from smaller filters. The two agree within 0.01 in a picture of values from 0 to 1;
  `sourceRegionForDestinationSize:` says how far Finch's looks, 4 sigma.
- More of the same: `minPixelThresholdValue` counts (macOS counts all pixels); a normalized histogram's range is that of its clip (macOS's is that of the whole picture); equalization and
  specification work with any range and number of bins (macOS gives something else each time but for 0 to 1 and 256 bins), and a specification finds the first bin with as much below (macOS's is up to 16 of 256 off);
  the guided filter's weights work by channel too. `searchLimitRadius` and `useFastMode` allow less than Finch does: distances are always exact, edges always followed to their end.
- Matrices: `batchStart` and `batchSize` count for every kernel (macOS's product does the whole batch; its decompositions, solutions and gradients take one matrix; copies with a transposed side are wrong from
  the second on). Solving with a transposed LU works (macOS's answer isn't one). Any pivot of Cholesky's that isn't positive is told (macOS only tells of the last). A truncated normal distribution ends where
  it was asked to (macOS's at twice the distance from the mean). Copies of kernels and archives keep what the kernel was made with (macOS's archives leave out sizes, seeds and ranges).
- `MPSImageConversion` does on the device what CoreGraphics' `CGColorConversionInfo` does: it asks it for the conversion's curves and matrices through a private
  entry ([COREGRAPHICS.md](COREGRAPHICS.md)). A profile with tables has none, and the initializer gives nil. Generic CMYK has no press profile. HLG's tone map is up
  to 1% off macOS's in saturated blues. Archives with a conversion have a form of Finch's own; macOS's isn't read. A copy converts as its original does (macOS's
  copy gives wrong colours).
- `MPSNDArray`: a view is an order of the dimensions and a slice of each on the same memory; another shape is one too if there are no gaps, else a copy. Copies
  convert between 8, 16 and 32 bit integers, half, `bfloat` and `float`; 64 bit integers, normalized and complex numbers are only copied to their own type.
  As on macOS, a caller's strides begin with the first dimension's (the header leaves that one out), and without any the numbers are as far apart as the array's.
  Unlike there, a reshaped descriptor's `numberOfDimensions` and `getShape` are the new ones at once.
- `MPSImageEDLines` is written from its header and from Akinlar and Topal's paper, and its lines aren't macOS's pixel for pixel. Both find the plain lines of the test,
  with the same threshold (the Sobel gradient of the steepest colour, after the blur). macOS's ends are up to a few pixels off, it repeats some lines, loses others (all
  that's on some arcs, on a circle with a coarse grid, stretches after a bend), and leaves the clip's origin and three properties of an archive out. Here a
  `lineErrorThreshold` of 0.05 is one pixel, `mergeLocalityThreshold` is taken by the diagonal, as documented, and lines have the source's coordinates, clipped or not.
- `MPSMatrixRandomPhilox` gives macOS's numbers. `MPSMatrixRandomMTGP32` gives others of the same kind: macOS's 16 generators have parameters that aren't published, Finch's the first 16 of their author's table.
- A decomposition runs in one thread and a solution in one for each right hand side, so large ones are slow.
- Reading two channels of a part of an image into rows whose length isn't a multiple of a pixel's gives zeros for the second row on the M4; Finch gives the texels.

## Tests

- `metal-compute-test`: kernels compiled by Apple's compiler, for macOS 26 and for macOS 14 (which call some functions
  otherwise), run on both and compared: numbers, control flow, threadgroups, atomics, SIMD groups, function constants, argument
  buffers, textures, samplers, reflection, errors.
- `metal-render-test`: drawing off screen, compared pixel by pixel where Metal fixes the result: coverage, culling, clipping, lines,
  points, depth, stencil, blending, formats, samples, resolves, attributes, instances, restarts, indirect draws, layers, views, sampled textures.
- `metal-source-test`: a vertex and fragment pair from source; options, versions and macros; function constants; names; the errors, word by word; parts of the language one by one (SIMD-group matrices, interpolants, array views...); which types go with which operators; what programs rely on though Metal leaves it open (division by 0, coordinates that are no number, padding). On macOS it runs in an
  app with the compiler service inside, so that XPC is part of the test.
- `metal-texels-test` (Finch only): sampling, reading and writing a wave at once gives the bits that going thread by thread gives, for 23 formats, all ways of
  addressing and filtering, swizzles, levels, and coordinates that are far away or no number. Blending, depth
  tests and resolves are held against the general ways too.
- `metal-draws-test` (Finch only): 400 small draws of all kinds in a pass leave the same colors, depths, stencils, counts and memory as with a barrier after each.
- `metal-time-test` (Finch only): what never ends is stopped, what's long isn't, limits are kept, and other queues go on meanwhile.
- `finch-metal-bench` isn't a test: it says how long ordinary frames take.
- `metal-claims-test`: what the feature queries promise: read-write textures of 18 formats, a thousand textures through one argument buffer, levels, interpolants, barycentric coordinates.
- `metal-start-test`: what apps do beside drawing as they start: capture scopes, libraries that aren't there, binary archives, encoders for a binding, the stage-in region from a buffer.
- `metal-missing-test` (Finch only): the features the device says it hasn't, their errors, and that every method of the protocols is there.
- `metal-files-test`: file queues: plain and compressed files, parts across chunks and over the end, textures, the app's own scratch memory, status in buffers, events,
  cancelling, order, a load the GPU waits for; the errors for files that can't be used.
- `corevideo-metal-test`: textures over pixel buffers: formats, planes, live memory, how they count as uses of the surface, pools.
- `metal-common-test`: what the families Common1 and Common2 have and no other test looks at (tables above).
- `metal-common3-test`: the same for Common3.
- `metal-functions-test`: pointers to functions, from source and from Metal's tools: handles, tables as arguments, in argument buffers, by their id and passed on, functions that differ by thread,
  that call others, are specialized or added later; calls by name; both stages of a drawing; what's said when one is missing or there twice; constants in descriptors.
- `metal-pointers-test` (Finch only): nulls, wrong types and places, calls from too deep, too many functions, a sampler from the source as an argument.
- `metal-conversions-test`: what bools and numbers become as vectors, packed vectors and matrices, arithmetic with vectors of bools, and samplers made with nothing said.
- `metal-dynamic-test`: dynamic libraries from source and from Metal's tools, linked, preloaded, saved, loaded and found by their install names; what's called when several have a name;
  structures, matrices, textures, samplers and pointers as arguments across them; the errors when one isn't there.
- `metal-mac2-test`: what ANGLE uses of Mac2 and no other test looks at, float atomics, and cubes that are read and written.
- `userland/tests/metal-device.h` gives every test its device. This Mac's own GPU, and Apple's compiler, only get the programs listed there, which are compared
  and harmless; anything else, or any of them started with `DYLD_FRAMEWORK_PATH` set to a folder without Finch's Metal or to nothing, ends at once.
  `tools/host-tests.sh` doesn't begin without Finch's frameworks.
- `mps-core-test`: MetalPerformanceShaders' core: properties, bytes in both layouts, temporary objects, archives.
- `mps-image-test`: the image filters: properties, archives, source regions, and what each makes of small pictures with offsets, clips, edges, formats, slices and in place. Gaussians and Lanczos are held against the function itself, on both.
- `mps-image2-test`: histograms, pyramids and back, distances, keypoints, the guided filter, edges as pictures, lines known to be there, copies to and from matrices.
- `mps-conversion-test`: conversions between colour spaces, alpha and formats, archives and copies.
- `mps-ndarray-test`: arrays: descriptors, layouts, views, copies to and from buffers and images with conversions, temporary arrays.
- `mps-matrix-test`: the matrix kernels with origins, batches, both kinds of floats; answers are put into what they solve; random numbers one by one (Philox) or by their mean and spread; on Finch also copies and archives of kernels.
- `metal-indirect-test`: draws and dispatches encoded ahead by the CPU and by kernels, with pipelines and buffers set or inherited, run whole, in part and by a range in a buffer; reset and copied by the CPU, blits and kernels; reflection.
- `metal-tessellation-test`: patches of triangles and quads: places, factors by patch and instance, scales, control points with and without indices, all partition modes and windings as pictures, reflection, errors, indirect draws and patches encoded ahead.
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
