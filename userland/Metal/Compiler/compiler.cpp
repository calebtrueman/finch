// SPDX-License-Identifier: MIT OR Apache-2.0
// Runs Clang on a Metal program's source, all of it in memory: the programs' and the library's
// files, and what comes out. (compiler.h, docs/design/METAL.md)
#include "compiler.h"
#include "air.h"
#include "clang/AST/ASTConsumer.h"
#include "clang/AST/GlobalDecl.h"
#include "clang/AST/ASTContext.h"
#include "clang/Basic/Diagnostic.h"
#include "clang/Basic/FileManager.h"
#include "clang/CodeGen/ModuleBuilder.h"
#include "clang/Frontend/CompilerInstance.h"
#include "clang/Frontend/CompilerInvocation.h"
#include "clang/Frontend/FrontendAction.h"
#include "clang/Frontend/MultiplexConsumer.h"
#include "clang/Frontend/TextDiagnosticPrinter.h"
#include "clang/Lex/PreprocessorOptions.h"
#include "clang/Sema/Sema.h"
#include "clang/Sema/SemaConsumer.h"
#include "llvm/Bitcode/BitcodeWriter.h"
#include "llvm/IR/LLVMContext.h"
#include "llvm/IR/Module.h"
#include "llvm/Support/VirtualFileSystem.h"
#include "llvm/Support/raw_ostream.h"
#include <set>

using namespace clang;

namespace msl {
namespace {

class Consumer : public SemaConsumer {
public:
    Consumer(CodeGenerator &generator, const Options &options, Output &out, bool wantsText) : generator(generator), options(options), out(out), wantsText(wantsText) {}
    // Constants worked out from function constants are made even when only an attribute asks for them, which code generation doesn't see.
    bool HandleTopLevelDecl(DeclGroupRef group) override
    {
        for (const Decl *d : group) constants(d);
        return true;
    }
    void HandleTranslationUnit(ASTContext &context) override
    {
        for (const FunctionDecl *f : pipelineFunctions(context))
            for (const ParmVarDecl *p : f->parameters()) complete(p->getType(), p->getLocation());
        checkFunctions(context);
        if (context.getDiagnostics().hasErrorOccurred() || !generator.GetModule()) return;
        out.functions = makeAIR(context, generator, options, out.undefined);
        if (context.getDiagnostics().hasErrorOccurred() || !out.undefined.empty()) return;
        llvm::Module &m = *generator.GetModule();
        if (wantsText) {
            llvm::raw_string_ostream s(out.text);
            m.print(s, nullptr);
        }
        llvm::raw_string_ostream s(out.bitcode);
        llvm::WriteBitcodeToFile(m, s);
        s.flush();
        out.compiled = true;
    }
    void InitializeSema(Sema &s) override { sema = &s; }
    void ForgetSema() override { sema = nullptr; }
private:
    void constants(const Decl *d)
    {
        if (auto *s = dyn_cast<NamespaceDecl>(d))
            for (const Decl *inside : s->decls()) constants(inside);
        auto *v = dyn_cast<VarDecl>(d);
        if (!v || v->isInvalidDecl() || !v->hasInit() || !v->getType()->isIntegralOrEnumerationType() || v->getInit()->isValueDependent() || v->hasConstantInitialization()) return;
        if (generator.GetModule()) generator.GetAddrOfGlobal(GlobalDecl(v), false);
    }
    // What's only pointed to and never looked into is described too, but C++ makes no class of such a template by itself.
    void complete(QualType t, SourceLocation at)
    {
        while (t->isPointerType() || t->isReferenceType() || t->isArrayType())
            t = t->isArrayType() ? QualType(t->getArrayElementTypeNoTypeQual(), 0) : t->getPointeeType();
        const CXXRecordDecl *r = t->getAsCXXRecordDecl();
        if (!r || !sema || !seen.insert(t.getCanonicalType().getUnqualifiedType().getAsOpaquePtr()).second || !sema->isCompleteType(at, t)) return;
        for (const FieldDecl *f : t->getAsCXXRecordDecl()->fields()) complete(f->getType(), at);
    }
    Sema *sema = nullptr;
    std::set<void *> seen;
    CodeGenerator &generator;
    const Options &options;
    Output &out;
    bool wantsText;
};

class Action : public ASTFrontendAction {
public:
    Action(const Options &options, Output &out, bool wantsText) : options(options), out(out), wantsText(wantsText) {}
    std::unique_ptr<ASTConsumer> CreateASTConsumer(CompilerInstance &ci, StringRef name) override
    {
        auto *generator = CreateLLVMCodeGen(ci.getDiagnostics(), name, &ci.getVirtualFileSystem(), ci.getHeaderSearchOpts(), ci.getPreprocessorOpts(), ci.getCodeGenOpts(), context);
        std::vector<std::unique_ptr<ASTConsumer>> both;
        both.emplace_back(generator);
        both.emplace_back(new Consumer(*generator, options, out, wantsText));
        return std::make_unique<MultiplexConsumer>(std::move(both));
    }
private:
    llvm::LLVMContext context;
    const Options &options;
    Output &out;
    bool wantsText;
};

// What a shell takes for words.
std::vector<std::string>
words(const std::string &line)
{
    std::vector<std::string> all;
    std::string word;
    bool inside = false;
    char quote = 0;
    for (size_t i = 0; i < line.size(); i++) {
        char k = line[i];
        if (quote ? k == quote : k == '"' || k == '\'') quote = quote ? 0 : k, inside = true;
        else if (k == '\\' && quote != '\'' && i + 1 < line.size()) word += line[++i], inside = true;
        else if (!quote && isspace((unsigned char)k)) {
            if (inside) all.push_back(word);
            word.clear(), inside = false;
        } else word += k, inside = true;
    }
    if (inside) all.push_back(word);
    return all;
}

}  // namespace

Output
compile(const std::string &source, const Options &options, const Headers &headers, bool wantsText)
{
    Output out;
    llvm::raw_string_ostream messages(out.messages);
    llvm::IntrusiveRefCntPtr<llvm::vfs::InMemoryFileSystem> files(new llvm::vfs::InMemoryFileSystem);
    files->setCurrentWorkingDirectory("/");
    for (auto &[name, text] : headers) files->addFile("/metal/" + name, 0, llvm::MemoryBuffer::getMemBuffer(text, name));
    files->addFile("/program_source", 0, llvm::MemoryBuffer::getMemBuffer(source, "program_source"));

    llvm::IntrusiveRefCntPtr<DiagnosticOptions> how(new DiagnosticOptions);
    how->ShowColors = 0, how->ShowLineNumbers = 0, how->ShowOptionNames = 1;
    CompilerInstance ci;
    ci.setVerboseOutputStream(std::make_unique<llvm::raw_null_ostream>());
    ci.createFileManager(files);
    ci.createDiagnostics(*files, new TextDiagnosticPrinter(messages, how.get()), true);

    unsigned major = options.language >> 16, minor = options.language & 0xffff;
    if (!options.language) major = 4, minor = 0;
    const char *standard = major >= 4 ? "-std=c++17" : "-std=c++14";
    std::vector<const char *> arguments = {
        "-triple", "spir64-unknown-unknown", "-x", "c++", standard, "-emit-llvm-only", "-internal-isystem", "/metal", "-nobuiltininc", "-nostdsysteminc", "-fno-rtti",
        "-fnative-half-type", "-fnative-half-arguments-and-returns", "-cl-single-precision-constant", "-fno-threadsafe-statics", "-O2",
        "-fgnuc-version=4.2.1", "-Wno-unknown-attributes", "-Wno-unused-value", "-Wformat", "-Werror=format"};
    if (options.math == 2) arguments.insert(arguments.end(), {"-ffast-math", "-menable-no-infs", "-menable-no-nans", "-funsafe-math-optimizations", "-ffp-contract=fast"});
    else if (options.math == 1) arguments.insert(arguments.end(), {"-funsafe-math-optimizations", "-ffp-contract=fast"});
    else arguments.insert(arguments.end(), {"-ffp-contract=on"});
    arguments.push_back("program_source");
    if (!CompilerInvocation::CreateFromArgs(ci.getInvocation(), arguments, ci.getDiagnostics())) return out;
    ProcessWarningOptions(ci.getDiagnostics(), ci.getDiagnosticOpts(), *files);
    LangOptions &l = ci.getLangOpts();
    l.Metal = l.Half = l.NativeHalfType = l.NativeHalfArgsAndReturns = l.SinglePrecisionConstants = l.PreserveVec3Type = l.Bool = 1;
    l.setLaxVectorConversions(LangOptions::LaxVectorConversionKind::None);
    l.CharIsSigned = 1, l.Exceptions = 0, l.CXXExceptions = 1;     // (their words are refused where they're read)
    ci.getCodeGenOpts().OptimizationLevel = 2;
    ci.getCodeGenOpts().setDebugInfo(llvm::codegenoptions::NoDebugInfo);

    auto &p = ci.getPreprocessorOpts();
    for (const char *no : {"__SPIR__", "__SPIR64__", "__SPIRV__", "__SPIRV64__", "__DEPRECATED"}) p.addMacroUndef(no);
    for (const char *yes : {"__METAL__=1", "__AIR64__=1", "__MACH__=1", "__DYNAMIC__=1", "__MAX_BUFFERS__=31u", "__MAX_CONSTANT_BUFFERS__=31u", "__MAX_THREADGROUP_BUFFERS__=31u", "__MAX_TEXTURES__=128u",
                            "__MAX_READ_WRITE_TEXTURES__=8u", "__MAX_SAMPLERS__=16u", "__MAX_COLORS__=8u", "__MAX_CONSTANT_BUFFER_SIZE__=4294967295u", "__MAX_FUNCTION_CONSTANT_INDEX__=65535",
                            "__ENVIRONMENT_OS_VERSION_MIN_REQUIRED__=260000"}) p.addMacroDef(yes);
    p.addMacroDef("__METAL_VERSION__=" + std::to_string(major * 100 + minor * 10));
    p.addMacroDef("__ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__=260000");
    p.addMacroDef("__APPLE__=1"), p.addMacroDef("__APPLE_CC__=6000");
    if (options.math && !options.precise) p.addMacroDef("__METAL_FAST=1");
    p.Includes.push_back("metal_stdlib");            // (programs have the library's names without asking)
    // (macOS gives the compiler its macros as a command line, in which spaces and quotes mean what they do there)
    bool unread = false;
    for (auto &m : options.macros) {
        std::vector<std::string> all = words(m);
        if (!all.empty()) p.addMacroDef(all[0]);
        for (size_t i = 1; i < all.size(); i++) messages << "error: error reading '" << all[i] << "'\n", unread = true;
    }

    Action action(options, out, wantsText);
    if (!ci.ExecuteAction(action) || ci.getDiagnostics().hasErrorOccurred() || unread) out.compiled = false;
    messages << out.undefined;
    return out;
}

// The file's form is what MTLSoftLibrary.m reads: a header, a list of functions, and modules (here one for all).
std::string
library(const Output &output, const Options &options)
{
    std::string list, file(0x58, 0);
    auto put = [](std::string &s, uint64_t v, unsigned bytes) { for (unsigned i = 0; i < bytes; i++) s.push_back((char)(v >> (i * 8))); };
    put(list, output.functions.size(), 4);
    for (auto &f : output.functions) {
        std::string e;
        auto tag = [&](const char *name, size_t size) { e += name, put(e, size, 2); };
        tag("NAME", f.name.size() + 1), e += f.name, e.push_back(0);
        tag("TYPE", 1), put(e, f.type, 1);
        tag("MDSZ", 8), put(e, output.bitcode.size(), 8);
        tag("OFFT", 24), put(e, 0, 8), put(e, 0, 8), put(e, 0, 8);
        e += "ENDT";
        put(list, e.size() + 4, 4), list += e;
    }
    auto set = [&](size_t at, uint64_t v) { for (unsigned i = 0; i < 8; i++) file[at + i] = (char)(v >> (i * 8)); };
    file.replace(0, 4, "MTLB");
    // (after the list, where what's said of the whole library is: at the file's end)
    std::string whole;
    auto text = [&](const char *name, const std::string &s) { whole += name, put(whole, s.size() + 1, 2), whole += s, whole.push_back(0); };
    text("NAME", options.installName.empty() ? "default.metallib" : options.installName);
    for (auto &u : options.uses) text("DYNL", u);
    whole += "ENDT";
    uint64_t bitcode = (file.size() + list.size() + 6 + 16 + 4 + 15) & ~15ull;
    list += "HDYN", put(list, 16, 2), put(list, bitcode + output.bitcode.size(), 8), put(list, whole.size(), 8), list += "ENDT";
    file[10] = options.dynamic ? 2 : 0;
    set(0x10, bitcode + output.bitcode.size() + whole.size()), set(0x18, file.size()), set(0x20, list.size() - 26 - 4), set(0x28, file.size() + list.size()), set(0x48, bitcode), set(0x50, output.bitcode.size());
    file += list;
    file.resize(bitcode);
    return file + output.bitcode + whole;
}

}  // namespace msl
