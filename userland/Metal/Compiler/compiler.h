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
};
struct Function { std::string name; unsigned type; };   // MTLFunctionType's order from 0
struct Output {
    bool compiled = false;
    std::string messages;
    std::vector<Function> functions;
    std::string bitcode;                         // one module with all the functions
    std::string text;                            // it as text, when asked for
};
// The files programs may include (a name and what's in it), and no others.
using Headers = std::vector<std::pair<std::string, std::string>>;
Output compile(const std::string &source, const Options &options, const Headers &headers, bool wantsText);
// A .metallib of what came out.
std::string library(const Output &output);

}
#endif
