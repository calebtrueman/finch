/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The Metal Shading Language's compiler, on Clang: docs/design/METAL.md. */
#ifndef FINCH_METAL_COMPILER_H
#define FINCH_METAL_COMPILER_H
#include <cstdint>
#include <string>
#include <utility>
#include <vector>

namespace msl {

struct Options {
    unsigned language = 0;                       // MTLLanguageVersion: 0x30001 is 3.1
    unsigned math = 2;                           // MTLMathMode: safe, relaxed, fast
    bool precise = false;                        // MTLMathFloatingPointFunctionsPrecise
    std::vector<std::string> macros;             // NAME=VALUE
    bool dynamic = false;                        // a library that others are linked with
    std::string installName;                     // what they find it by
    std::vector<std::string> uses, symbols;      // the install names of libraries this one is linked with, and what they have
};
struct Function { std::string name; unsigned type; };   // as libraries have it: vertex, fragment, kernel, one others may call by its name, [[visible]]
struct Output {
    bool compiled = false;
    std::string messages;
    std::vector<Function> functions;
    std::string undefined;                       // what's called and isn't anywhere, as the linker says it
    std::string bitcode;                         // one module with all the functions
    std::string text;                            // it as text, when asked for
};
// The files programs may include (a name and what's in it), and no others.
using Headers = std::vector<std::pair<std::string, std::string>>;
Output compile(const std::string &source, const Options &options, const Headers &headers, bool wantsText);
// A .metallib of what came out.
std::string library(const Output &output, const Options &options);

}
#endif
