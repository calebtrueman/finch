/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What the framework (../MTLSource.m) and the compiler (main.cpp) tell each other: pairs of a name
 * and a value, each a length (32 bits) and that many bytes.
 *
 * Asked: "source", "language" (MTLLanguageVersion's number, in digits), "math" (MTLMathMode's),
 * "functions" (MTLMathFloatingPointFunctions'), "macro" (NAME=VALUE, any number of them) and
 * "invariance" (1). Answered: "library" (a .metallib, when it worked) and "messages" (what's said
 * of the source, as Metal words it).
 */
#ifndef FINCH_METAL_WIRE_H
#define FINCH_METAL_WIRE_H
#define FINCH_METAL_COMPILER_SERVICE "com.apple.MTLCompilerService"
/* Of the messages over XPC: the pairs, as data. */
#define FINCH_METAL_REQUEST "finch.request"
#define FINCH_METAL_REPLY "finch.reply"
#endif
