/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#ifndef FINCH_METAL_COMPILER_AIR_H
#define FINCH_METAL_COMPILER_AIR_H
#include "compiler.h"
namespace clang { class ASTContext; class CodeGenerator; class FunctionDecl; }
namespace msl {
// The vertex, fragment and kernel functions, in the source's order.
std::vector<const clang::FunctionDecl *> pipelineFunctions(clang::ASTContext &context);
// Says what's wrong with the parameters and results of vertex, fragment and kernel functions.
void checkFunctions(clang::ASTContext &context);
// Changes the module Clang has made into AIR, optimized; answers its vertex, fragment and kernel functions.
std::vector<Function> makeAIR(clang::ASTContext &context, clang::CodeGenerator &generator, const Options &options, std::string &undefined);
}
#endif
