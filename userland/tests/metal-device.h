/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The device for a metal-* or mps-* test: Finch's, or this Mac's own GPU only for the tests listed here. Every such program that uses a device
 * gets it from TEST_DEVICE, before it compiles or runs anything.
 *
 * On the list are programs that are compared with Apple's and are harmless to the Mac someone works on: no shader without an end, none that may
 * index past an array, texture or buffer, no patch function that never reads its control points, no source made to end or fill the compiler.
 * Look at that again when you add a shader to one of them. What isn't harmless goes into a mode of its own, which isn't listed.
 */
#pragma once
#import <Metal/Metal.h>

static inline id<MTLDevice>
testDevice(const char *file, const char *mode)
{
    static const char *const harmless[] = {
        "corevideo-metal-test.m", "metal-claims-test.m", "metal-common-test.m", "metal-common3-test.m",      "metal-compressed-test.m", "metal-compute-test.m", "metal-conversions-test.m", "metal-device-test.m", "metal-dynamic-test.m", "metal-files-test.m", "metal-functions-test.m",
        "metal-indirect-test.m", "metal-layer-test.m", "metal-mac2-test.m",         "metal-render-test.m",     "metal-source-test.m",  "metal-start-test.m",   "metal-tessellation-test.m",
        "mps-conversion-test.m", "mps-core-test.m",    "mps-image-test.m",          "mps-image2-test.m",       "mps-matrix-test.m",    "mps-ndarray-test.m",
    };
    setvbuf(stdout, NULL, _IOLBF, 0);       /* (a test that is stopped shows how far it got) */
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device || [device.name isEqual:@"Finch Software Renderer"]) return device;
    /* (Who sets the path, be it to nothing, wants Finch's.) */
    bool listed = false;
    for (unsigned i = 0; !mode && !getenv("DYLD_FRAMEWORK_PATH") && i < sizeof harmless / sizeof *harmless; i++) listed |= !strcmp(file, harmless[i]);
    if (listed) return device;
    fprintf(stderr, "%s%s%s: not on \"%s\", only on Finch's device (userland/tests/metal-device.h)\n", file, mode ? " " : "", mode ?: "", device.name.UTF8String);
    exit(3);
}
#define TEST_DEVICE() (setenv("FINCH_METAL_SOFTWARE", "1", 1), testDevice(__FILE_NAME__, NULL))
/* A mode that is for Finch's device alone. */
#define TEST_DEVICE_FOR(mode) (setenv("FINCH_METAL_SOFTWARE", "1", 1), testDevice(__FILE_NAME__, mode))
