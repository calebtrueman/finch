// SPDX-License-Identifier: MIT OR Apache-2.0
// Makes the module Clang gives for a Metal program into AIR: a function with AIR's arguments and
// results around each vertex, fragment and kernel function, and the metadata that says what
// they are (docs/design/METAL.md).
#include "air.h"
#include "clang/AST/ASTContext.h"
#include "clang/AST/Attr.h"
#include "clang/AST/DeclTemplate.h"
#include "clang/AST/Mangle.h"
#include "clang/AST/RecordLayout.h"
#include "clang/AST/RecursiveASTVisitor.h"
#include "clang/CodeGen/CodeGenABITypes.h"
#include "clang/CodeGen/ModuleBuilder.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Module.h"
#include "llvm/Passes/PassBuilder.h"
#include "llvm/TargetParser/Triple.h"
#include <map>
#include <set>

using namespace clang;
using llvm::StringRef;

namespace msl {
namespace {

// --- what the source says ---

const AnnotateAttr *
attribute(const Decl *d, StringRef name)
{
    for (auto *a : d->specific_attrs<AnnotateAttr>())
        if (a->getAnnotation() == name) return a;
    return nullptr;
}
int64_t
number(const AnnotateAttr *a, unsigned i, int64_t otherwise)
{
    if (!a || i >= a->args_size()) return otherwise;
    const Expr *e = a->args_begin()[i];
    if (auto *c = dyn_cast<ConstantExpr>(e); c && c->hasAPValueResult() && c->getAPValueResult().isInt())
        return c->getAPValueResult().getInt().getExtValue();
    if (auto *l = dyn_cast<IntegerLiteral>(e->IgnoreParenImpCasts())) return (int64_t)l->getValue().getZExtValue();
    return otherwise;
}
std::string
text(const AnnotateAttr *a, unsigned i)
{
    if (!a || i >= a->args_size()) return "";
    if (auto *s = dyn_cast<clang::StringLiteral>(a->args_begin()[i]->IgnoreParenImpCasts())) return s->getString().str();
    return "";
}
const VarDecl *
variable(const AnnotateAttr *a)
{
    if (!a || !a->args_size()) return nullptr;
    const Expr *e = a->args_begin()[0]->IgnoreParenImpCasts();
    if (auto *c = dyn_cast<ConstantExpr>(e)) e = c->getSubExpr()->IgnoreParenImpCasts();
    if (auto *u = dyn_cast<UnaryOperator>(e)) e = u->getSubExpr()->IgnoreParenImpCasts();
    auto *r = dyn_cast<DeclRefExpr>(e);
    return r ? dyn_cast<VarDecl>(r->getDecl()) : nullptr;
}

const RecordDecl *
library(QualType t, StringRef name)              // one of the library's own types
{
    const RecordDecl *r = t->getAsRecordDecl();
    return r && r->getName() == name && r->getDeclContext()->isNamespace() && cast<NamespaceDecl>(r->getDeclContext())->getName() == "metal" ? r : nullptr;
}
const TemplateArgument *
templateArgument(QualType t, unsigned i)
{
    auto *s = dyn_cast_or_null<ClassTemplateSpecializationDecl>(t->getAsRecordDecl());
    return s && i < s->getTemplateArgs().size() ? &s->getTemplateArgs()[i] : nullptr;
}
bool
isTexture(QualType t)
{
    const RecordDecl *r = t->getAsRecordDecl();
    return r && (r->getName().starts_with("texture") || r->getName().starts_with("depth")) && r->getName() != "depth_stencil_state" && library(t, r->getName());
}
bool isSampler(QualType t) { return library(t, "sampler"); }
// The rest of what a device's objects are to a shader: AIR has the name with "air." before it.
bool
isObject(QualType t)
{
    for (const char *n : {"command_buffer", "render_pipeline_state", "compute_pipeline_state", "depth_stencil_state"})
        if (library(t, n)) return true;
    return library(t, "visible_function_table");
}
// (Tables of functions are set where buffers are.)
bool isTable(QualType t) { return library(t, "visible_function_table"); }
bool isInterpolant(QualType t) { return library(t, "interpolant"); }
bool isControlPoints(QualType t) { return library(t, "patch_control_point"); }
// The patches a vertex function is for: "triangle", "quad" or nothing.
std::string patchOf(const FunctionDecl *f) { return text(attribute(f, "msl.patch"), 0); }
// The N of an array<T, N>, or a T[N], and T.
bool
isArray(QualType t, QualType &element, uint64_t &count, ASTContext &c)
{
    if (library(t, "array")) {
        element = templateArgument(t, 0)->getAsType(), count = templateArgument(t, 1)->getAsIntegral().getZExtValue();
        return true;
    }
    if (auto *a = c.getAsConstantArrayType(t)) {
        element = a->getElementType(), count = a->getZExtSize();
        return true;
    }
    return false;
}

const char *accesses[] = {"sample", "read", "write", "read_write"};
unsigned
textureAccess(QualType t)
{
    auto *a = templateArgument(t, 1);
    return a ? (unsigned)a->getAsIntegral().getZExtValue() & 3 : 0;
}

// A type's name as reflection has it.
std::string
typeName(QualType t, ASTContext &c)
{
    t = t.getCanonicalType().getUnqualifiedType();
    if (auto *v = t->getAs<clang::VectorType>()) return typeName(v->getElementType(), c) + std::to_string(v->getNumElements());
    if (auto *b = t->getAs<BuiltinType>()) {
        switch (b->getKind()) {
        case BuiltinType::Bool: return "bool";
        case BuiltinType::Char_S: case BuiltinType::Char_U: case BuiltinType::SChar: return "char";
        case BuiltinType::UChar: return "uchar";
        case BuiltinType::Short: return "short";
        case BuiltinType::UShort: return "ushort";
        case BuiltinType::Int: return "int";
        case BuiltinType::UInt: return "uint";
        case BuiltinType::Long: return "long";
        case BuiltinType::ULong: return "ulong";
        case BuiltinType::Float: return "float";
        case BuiltinType::Half: return "half";
        case BuiltinType::BFloat16: return "bfloat";
        default: return "void";
        }
    }
    if (t->isPointerType() || t->isReferenceType()) return typeName(t->getPointeeType(), c);
    if (isTexture(t)) return t->getAsRecordDecl()->getName().str() + "<" + typeName(templateArgument(t, 0)->getAsType(), c) + ", " + accesses[textureAccess(t)] + ">";
    if (isSampler(t)) return "sampler";
    if (isObject(t)) return t->getAsRecordDecl()->getName().str();
    if (library(t, "array"))
        return "array<" + typeName(templateArgument(t, 0)->getAsType(), c) + ", " + std::to_string(templateArgument(t, 1)->getAsIntegral().getZExtValue()) + ">";
    if (library(t, "packed_vec")) return "packed_" + typeName(templateArgument(t, 0)->getAsType(), c) + std::to_string(templateArgument(t, 1)->getAsIntegral().getZExtValue());
    if (isControlPoints(t)) return "patch_control_point<" + typeName(templateArgument(t, 0)->getAsType(), c) + ">";
    if (library(t, "matrix"))
        return typeName(templateArgument(t, 0)->getAsType(), c) + std::to_string(templateArgument(t, 1)->getAsIntegral().getZExtValue()) + "x" + std::to_string(templateArgument(t, 2)->getAsIntegral().getZExtValue());
    if (auto *e = t->getAs<EnumType>()) return typeName(e->getDecl()->getIntegerType(), c);
    if (auto *a = c.getAsArrayType(t)) return typeName(a->getElementType(), c);
    if (auto *r = t->getAsRecordDecl()) return r->getQualifiedNameAsString();
    return t.getAsString();
}
// Whether it's a structure whose members count each for themselves.
bool
isStructure(QualType t)
{
    return t->isRecordType() && !isTexture(t) && !isSampler(t) && !isObject(t) && !isInterpolant(t) && !isControlPoints(t) && !library(t, "array") && !library(t, "packed_vec") && !library(t, "matrix");
}

struct Leaf {
    const FieldDecl *field;
    QualType type;
    uint64_t offset;
};
void
leaves(QualType t, uint64_t at, ASTContext &c, std::vector<Leaf> &out, const FieldDecl *outer = nullptr)
{
    const RecordDecl *r = t->getAsRecordDecl();
    const ASTRecordLayout &l = c.getASTRecordLayout(r);
    if (auto *x = dyn_cast<CXXRecordDecl>(r))
        for (auto &b : x->bases()) leaves(b.getType(), at + (uint64_t)l.getBaseClassOffset(b.getType()->getAsCXXRecordDecl()).getQuantity(), c, out);
    for (auto *f : r->fields()) {
        uint64_t offset = at + l.getFieldOffset(f->getFieldIndex()) / 8;
        if (isStructure(f->getType()) && !c.getASTRecordLayout(f->getType()->getAsRecordDecl()).getSize().isZero()) leaves(f->getType(), offset, c, out, f);
        else out.push_back({f, f->getType(), offset});
    }
}

// Does it hold what only an argument buffer can?
bool
holdsArguments(QualType t, ASTContext &c, int depth = 0)
{
    if (depth > 20) return false;
    QualType element;
    uint64_t n;
    if (isArray(t, element, n, c)) return holdsArguments(element, c, depth + 1);
    if (t->isPointerType() || t->isReferenceType() || isTexture(t) || isSampler(t) || isObject(t)) return true;
    if (!isStructure(t)) return false;
    for (auto *f : t->getAsRecordDecl()->fields())
        if (attribute(f, "msl.id") || holdsArguments(f->getType(), c, depth + 1)) return true;
    return false;
}

// Does reflection describe it member by member? An array<T, N> of data is a structure of one member there.
bool
isDescribed(QualType t, ASTContext &c)
{
    return isStructure(t) || (library(t, "array") && !holdsArguments(t, c));
}

// --- what's wrong ---

const char *const stageNames[] = {"vertex", "fragment", "kernel"};

// The functions that pipelines run, with their stages, in the source's order.
void
functions(const DeclContext *in, std::vector<std::pair<const FunctionDecl *, unsigned>> &all)
{
    auto function = [&](const FunctionDecl *f) {
        if (!f->isThisDeclarationADefinition() || f->isDependentContext()) return;
        for (unsigned s = 0; s < 3; s++)
            if (attribute(f, std::string("msl.") + stageNames[s])) all.push_back({f, s});
    };
    for (const Decl *d : in->decls()) {
        if (auto *f = dyn_cast<FunctionDecl>(d)) function(f);
        if (auto *t = dyn_cast<FunctionTemplateDecl>(d))
            for (auto *s : t->specializations())
                if (s->getTemplateSpecializationKind() == TSK_ExplicitInstantiationDefinition) function(s);
        if (auto *s = dyn_cast<NamespaceDecl>(d); s ? s->getName() != "metal" && s->getName() != "simd" : isa<LinkageSpecDecl>(d)) functions(cast<DeclContext>(d), all);
    }
}
std::string
nameOf(const FunctionDecl *f)
{
    auto *h = attribute(f, "msl.host_name");
    return h ? text(h, 0) : f->getQualifiedNameAsString();
}

class Check {
public:
    Check(ASTContext &c) : c(c), d(c.getDiagnostics()) {}
    void run()
    {
        std::vector<std::pair<const FunctionDecl *, unsigned>> all;
        functions(c.getTranslationUnitDecl(), all);
        std::map<std::string, const FunctionDecl *> names;
        for (auto &[f, stage] : all) {
            auto [at, fresh] = names.try_emplace(nameOf(f), f);
            if (!fresh) {
                say(f->getLocation(), "definition with same mangled name '%0' as another definition") << nameOf(f);
                d.Report(at->second->getLocation(), d.getCustomDiagID(DiagnosticsEngine::Note, "previous definition is here"));
                continue;
            }
            result(f, stage);
            patches(f, stage);
            std::map<StringRef, std::set<int64_t>> taken;
            for (auto *p : f->parameters()) {
                patchParameter(p, f, stage);
                parameter(p, stage, taken);
            }
        }
    }
private:
    ASTContext &c;
    DiagnosticsEngine &d;
    template <unsigned N> DiagnosticBuilder say(SourceLocation at, const char (&what)[N]) { return d.Report(at, d.getCustomDiagID(DiagnosticsEngine::Error, what)); }

    // Tessellation: the function's own attribute, then what only functions of patches may take, or can't.
    void patches(const FunctionDecl *f, unsigned stage)
    {
        auto *a = attribute(f, "msl.patch");
        if (!a) return;
        std::string kind = text(a, 0);
        int64_t points = number(a, 1, 0);
        if (kind.empty()) say(a->getLocation(), "'patch' attribute takes at least 1 argument");
        else if (kind != "quad" && kind != "triangle") say(a->args_begin()[0]->getExprLoc(), "'patch' attribute argument not supported: %0") << kind;
        else if (points < 0 || points > 32) say(a->args_begin()[1]->getExprLoc(), "'patch' attribute parameter is out of bounds: must be between 0 and 32");
        else if (stage) say(f->getLocation(), "'patch' attribute only applies to vertex functions");
    }
    void patchParameter(const ParmVarDecl *p, const FunctionDecl *f, unsigned stage)
    {
        std::string kind = patchOf(f), in = kind.empty() ? std::string(stageNames[stage]) : "post-tessellation vertex";
        QualType t = p->getType();
        for (const char *k : {"patch_id", "position_in_patch", "vertex_id", "base_vertex"}) {
            auto *a = attribute(p, (std::string("msl.") + k).c_str());
            if (a && kind.empty() == (k[0] == 'p')) say(a->getLocation(), "invalid '%0' attribute for input declaration in a %1 function") << k << in;
        }
        if (attribute(p, "msl.position_in_patch") && !kind.empty())
            if (auto *v = t->getAs<clang::VectorType>(); v && v->getElementType()->isSpecificBuiltinType(BuiltinType::Float) && v->getNumElements() != (kind == "quad" ? 2 : 3))
                say(p->getBeginLoc(), "input declaration with attribute 'position_in_patch' has incompatible type for patch '%0'") << kind;
        bool given = attribute(p, "msl.stage_in");
        std::vector<QualType> points;
        if (isControlPoints(t)) points.push_back(t);
        if (given && isStructure(t)) {
            std::vector<Leaf> all;
            leaves(t, 0, c, all);
            for (auto &l : all) if (isControlPoints(l.type)) points.push_back(l.type);
        }
        if (points.empty()) return;
        if (kind.empty()) { say(p->getBeginLoc(), "invalid type %0 of input declaration with attribute 'stage_in' in a %1 function") << t << in; return; }
        for (QualType one : points) {
            QualType of = templateArgument(one, 0)->getAsType();
            std::vector<Leaf> all;
            if (isStructure(of)) leaves(of, 0, c, all);
            bool fits = !all.empty();
            for (auto &l : all) fits = fits && attribute(l.field, "msl.attribute") && (l.type->isArithmeticType() || l.type->isVectorType());
            if (!fits) say(p->getBeginLoc(), "implicit instantiation of undefined template 'metal::patch_control_point<%0>'") << typeName(of, c);
        }
    }

    // What a value from the device may be: numbers of these kinds, and as many of them.
    static bool allowed(StringRef name, QualType t)
    {
        unsigned n = 1;
        t = t.getNonReferenceType().getCanonicalType();
        if (auto *v = t->getAs<clang::VectorType>()) n = v->getNumElements(), t = v->getElementType();
        bool index = t->isSpecificBuiltinType(BuiltinType::UInt) || t->isSpecificBuiltinType(BuiltinType::UShort), whole = t->isSpecificBuiltinType(BuiltinType::UInt);
        bool real = t->isSpecificBuiltinType(BuiltinType::Float), half = t->isSpecificBuiltinType(BuiltinType::Half);
        if (name == "position") return real && n == 4;
        if (name == "position_in_patch") return real && (n == 2 || n == 3);
        if (name == "point_coord") return (real || half) && n == 2;
        if (name == "point_size") return (real || half) && n == 1;
        if (name == "front_facing") return t->isBooleanType() && n == 1;
        if (name == "barycentric_coord") return (real || half) && n <= 3;
        static const std::set<StringRef> positions = {"thread_position_in_grid", "thread_position_in_threadgroup", "threadgroup_position_in_grid", "threads_per_grid", "threads_per_threadgroup",
            "threadgroups_per_grid", "dispatch_threads_per_threadgroup", "grid_origin", "grid_size", "stage_in_grid_origin", "stage_in_grid_size"};
        static const std::set<StringRef> indexes = {"vertex_id", "instance_id", "base_vertex", "base_instance", "viewport_array_index", "render_target_array_index", "amplification_count", "amplification_id", "patch_id",
            "thread_index_in_threadgroup", "thread_index_in_simdgroup", "thread_index_in_quadgroup", "simdgroup_index_in_threadgroup", "quadgroup_index_in_threadgroup", "simdgroups_per_threadgroup",
            "quadgroups_per_threadgroup", "threads_per_simdgroup", "thread_execution_width", "dispatch_simdgroups_per_threadgroup", "dispatch_quadgroups_per_threadgroup"};
        if (positions.count(name)) return index && n <= 3;
        if (indexes.count(name)) return index && n == 1;
        if (name == "primitive_id" || name == "sample_id" || name == "sample_mask") return whole && n == 1;
        return true;
    }
    // A structure given as it is, not as [[stage_in]]: each member is what a parameter could be, all resources or all colors.
    void structured(const ParmVarDecl *p, unsigned stage, std::map<StringRef, std::set<int64_t>> &taken)
    {
        std::vector<Leaf> all;
        leaves(p->getType(), 0, c, all);
        struct Told { SourceLocation at; const char *what; QualType type; };
        std::vector<Told> notes;
        unsigned resources = 0, colors = 0, told = 0;
        for (auto &l : all) told += attribute(l.field, "msl.color") != nullptr;
        for (auto &l : all) {
            QualType element = l.type;
            uint64_t count;
            while (isArray(element, element, count, c)) {}
            auto *color = attribute(l.field, "msl.color");
            if (isResource(element)) resources++;
            else if (color && stage != 1) notes.push_back({color->getLocation(), "invalid 'color' attribute for input declaration", {}});
            else if (stage != 1 || (!color && isGiven(l.field)) || !(l.type->isArithmeticType() || l.type->isVectorType()))
                notes.push_back({l.field->getBeginLoc(), "type %0 cannot be used in struct of resources/colors", l.type});
            else if (told && !color) notes.push_back({l.field->getLocation(), "'color' attribute must be made explicit", {}});
            else colors++;
        }
        if (!notes.empty() || (resources && colors)) {
            say(p->getBeginLoc(), "invalid type %0 for input declaration in a %1 function") << p->getType() << stageNames[stage];
            for (auto &one : notes) {
                auto note = d.Report(one.at, d.getDiagnosticIDs()->getCustomDiagID(DiagnosticIDs::Note, one.what));
                if (!one.type.isNull()) note << one.type;
            }
            return;
        }
        for (auto &l : all) parameter(l.field, stage, taken, colors != 0);
    }
    static bool isResource(QualType t) { return t->isPointerType() || t->isReferenceType() || isTexture(t) || isSampler(t); }
    static bool isGiven(const Decl *f)          // (by an attribute that says what it is)
    {
        for (auto *a : f->specific_attrs<AnnotateAttr>())
            if (StringRef k = a->getAnnotation(); k.consume_front("msl.") && k != "function_constant" && k != "raster_order_group" && k != "id") return true;
        return false;
    }
    void parameter(const DeclaratorDecl *p, unsigned stage, std::map<StringRef, std::set<int64_t>> &taken, bool color = false)
    {
        QualType t = p->getType(), element = t;
        if (auto *whole = dyn_cast<ParmVarDecl>(p); whole && isStructure(t) && !isGiven(p)) return structured(whole, stage, taken);
        uint64_t count = 1;
        while (isArray(element, element, count, c)) {}
        bool pointer = t->isPointerType() || t->isReferenceType(), known = false;
        for (auto *a : p->specific_attrs<AnnotateAttr>()) {
            StringRef k = a->getAnnotation();
            if (!k.consume_front("msl.")) continue;
            if (k == "function_constant") continue;
            if (k == "raster_order_group") {
                int64_t at = number(a, 0, 0);
                bool written = isTexture(element) || (pointer && t->getPointeeType().getAddressSpace() == LangAS::opencl_global) || color || attribute(p, "msl.color");
                if (at < 0 || at > 0xffffffffll) say(a->args_size() ? a->args_begin()[0]->getExprLoc() : a->getLocation(), "'raster_order_group' attribute parameter is out of bounds: must be between 0 and 4294967295");
                else if (stage != 1 || !written) say(a->getLocation(), "invalid 'raster_order_group' attribute for input declaration in a %0 function") << stageNames[stage];
                continue;
            }
            if (k == "id" && isa<FieldDecl>(p)) continue;
            known = true;
            int limit = k == "buffer" || k == "threadgroup" ? 31 : k == "texture" ? 128 : k == "sampler" ? 16 : 0;
            if (limit) {
                bool fits = k == "texture" ? isTexture(element) : k == "sampler" ? isSampler(element) : k == "buffer" ? pointer || isTable(t) : pointer;
                if (!fits) { say(p->getBeginLoc(), "type %0 is not valid for attribute '%1'") << t << k; continue; }
                int64_t at = number(a, 0, 0);
                if (at < 0 || at >= limit) {
                    say(a->args_size() ? a->args_begin()[0]->getExprLoc() : a->getLocation(), "'%0' attribute parameter is out of bounds: must be between 0 and %1") << k << limit - 1;
                    continue;
                }
                bool constantValue = attribute(p, "msl.function_constant");       // (of those that depend on one, only some are there)
                if (!constantValue && !taken[k].insert(at).second) say(p->getLocation(), "cannot reserve '%0' resource location at index %1") << k << (int)at;
            } else if (!allowed(k, t)) say(a->getLocation(), "type %0 is not valid for attribute '%1'") << t << k;
        }
        if (!known && !color && !pointer && !isTexture(element) && !isSampler(element) && !isControlPoints(t) && !isTable(t)) say(p->getBeginLoc(), "invalid type %0 for input declaration in a %1 function") << t << stageNames[stage];
    }
    void result(const FunctionDecl *f, unsigned stage)
    {
        QualType t = f->getReturnType();
        SourceLocation at = f->getReturnTypeSourceRange().getBegin();
        auto wrong = [&] { say(at, "invalid return type %0 for %1 function") << t << (patchOf(f).empty() ? stageNames[stage] : "post-tessellation vertex"); };
        if (t->isVoidType()) return;
        if (stage == 2 || t->isPointerType() || t->isReferenceType()) return wrong();
        if (!isStructure(t)) {
            if (!t->isArithmeticType() && !t->isVectorType()) wrong();
            return;
        }
        std::vector<Leaf> all;
        leaves(t, 0, c, all);
        for (auto &l : all) {
            bool clip = attribute(l.field, "msl.clip_distance");
            if (l.type->isArithmeticType() || l.type->isVectorType() || (clip && l.type->isArrayType())) continue;
            wrong();
            d.Report(l.field->getLocation(), d.getCustomDiagID(DiagnosticsEngine::Note, "field of illegal type %0 declared here")) << l.type;
            return;
        }
    }
};

// --- metadata ---

class Notes {
public:
    Notes(llvm::LLVMContext &x) : context(x) {}
    llvm::Metadata *i(int64_t v) { return llvm::ConstantAsMetadata::get(llvm::ConstantInt::get(llvm::Type::getInt32Ty(context), (uint64_t)v)); }
    llvm::Metadata *s(StringRef v) { return llvm::MDString::get(context, v); }
    llvm::MDNode *node(llvm::ArrayRef<llvm::Metadata *> all) { return llvm::MDTuple::get(context, all); }
private:
    llvm::LLVMContext &context;
};
using List = std::vector<llvm::Metadata *>;

struct Input {
    List words;                                  // all but the argument's number
    const VarDecl *when = nullptr;               // a function constant it depends on
    std::string points;                          // of control points: the function that gives one, and what's in it
    std::vector<Input> members;
    unsigned argument;
};

class Builder {
public:
    Builder(ASTContext &c, CodeGenerator &g, const Options &options) : options(options), c(c), g(g), m(*g.GetModule()), x(m.getContext()), n(x), mangler(c.createMangleContext()) {}
    std::vector<Function> run();
    std::string undefined;
private:
    const Options &options;
    ASTContext &c;
    CodeGenerator &g;
    llvm::Module &m;
    llvm::LLVMContext &x;
    Notes n;
    std::unique_ptr<MangleContext> mangler;
    struct Entry {
        const FunctionDecl *decl;
        std::string name;
        unsigned stage;
        llvm::Function *function, *body;
        std::vector<std::pair<List, const VarDecl *>> outputs;       // (with a function constant each depends on)
        List extras;
        std::vector<Input> inputs;
    };
    std::vector<Entry> entries;
    struct Constant { const VarDecl *decl; llvm::GlobalVariable *global; int64_t index; };
    std::vector<Constant> constants;

    void bad(SourceLocation at, const std::string &what)
    {
        auto &d = c.getDiagnostics();
        d.Report(at, d.getCustomDiagID(DiagnosticsEngine::Error, "%0")) << what;
    }
    llvm::Type *memoryType(QualType t) { return CodeGen::convertTypeForMemory(g.CGM(), t); }
    llvm::Type *valueType(QualType t)
    {
        if (t->isBooleanType()) return llvm::Type::getInt1Ty(x);
        if (isTexture(t) || isInterpolant(t)) return llvm::PointerType::get(x, 1);
        if (isSampler(t)) return llvm::PointerType::get(x, 2);
        if (isControlPoints(t)) return llvm::PointerType::get(x, 0);
        return memoryType(t);
    }
    llvm::GlobalVariable *global(const VarDecl *v)
    {
        auto *a = g.GetAddrOfGlobal(GlobalDecl(v), false);
        return dyn_cast<llvm::GlobalVariable>(a->stripPointerCasts());
    }
    void named(List &words, QualType t, const NamedDecl *d)
    {
        words.push_back(n.s("air.arg_type_name")), words.push_back(n.s(typeName(t, c)));
        if (d) words.push_back(n.s("air.arg_name")), words.push_back(n.s(d->getName()));
    }
    std::string linked(const FieldDecl *f, QualType t)
    {
        if (auto *u = attribute(f, "msl.user")) return "user(" + text(u, 0) + ")";
        llvm::SmallString<64> s;
        llvm::raw_svector_ostream o(s);
        mangler->mangleCXXRTTIName(t.getCanonicalType().getUnqualifiedType(), o);
        return "generated(" + std::to_string(f->getName().size()) + f->getName().str() + s.str().substr(4).str() + ")";
    }

    std::string pointFunction(QualType of)
    {
        llvm::SmallString<64> s;
        llvm::raw_svector_ostream o(s);
        mangler->mangleCXXRTTIName(of.getCanonicalType().getUnqualifiedType(), o);
        return "_Z" + s.str().substr(4).str() + ".MTL_CONTROL_POINT_FN";
    }
    void controlPoints();
    void describe(Input &in, QualType points);

    void find(const DeclContext *in);
    void wrap(Entry &e);
    bool builtin(const Decl *d, QualType t, unsigned stage, List &words);
    llvm::MDNode *structure(QualType t, bool arguments);
    std::map<std::pair<void *, bool>, llvm::MDNode *> structures;
    void members(QualType t, uint64_t at, bool arguments, int64_t &id, int64_t &ordinal, List &all);
    void resource(QualType t, int64_t location, int64_t count, List &words, const Decl *d);
    void buffer(QualType pointee, bool reference, int64_t location, List &words, const Decl *d);
    void ordered(const Decl *d, List &words)
    {
        if (auto *a = d ? attribute(d, "msl.raster_order_group") : nullptr) words.push_back(n.s("air.raster_order_group")), words.push_back(n.i(number(a, 0, 0)));
    }
    void output(Entry &e, const FieldDecl *f, QualType t, int64_t &color);
    void convert();
    void samplers();
    std::vector<llvm::Function *> exported;
    std::map<llvm::Function *, const FunctionDecl *> nameVisible(const DeclContext *in);
    void link(const std::set<llvm::GlobalValue *> &bodies);
};

// [[visible]] functions have the names the source gives them, here and in what calls them from elsewhere.
std::map<llvm::Function *, const FunctionDecl *>
Builder::nameVisible(const DeclContext *in)
{
    std::map<llvm::Function *, const FunctionDecl *> all;
    for (const Decl *d : in->decls()) {
        if (auto *s = dyn_cast<NamespaceDecl>(d); s ? s->getName() != "metal" && s->getName() != "simd" : isa<LinkageSpecDecl>(d)) all.merge(nameVisible(cast<DeclContext>(d)));
        auto *f = dyn_cast<FunctionDecl>(d);
        if (!f || f->isDependentContext() || !attribute(f, "msl.visible")) continue;
        llvm::SmallString<64> name;
        llvm::raw_svector_ostream o(name);
        mangler->mangleName(GlobalDecl(f), o);
        auto *made = m.getFunction(name);
        if (!made) continue;
        // (Calls by name are always references, which are looked for when a pipeline is made, but in a dynamic library to what it has itself.)
        const FunctionDecl *body = f->getDefinition() ? f->getDefinition() : f;
        if (!options.dynamic || made->isDeclaration()) {
            auto *reference = llvm::Function::Create(made->getFunctionType(), llvm::GlobalValue::ExternalLinkage, nameOf(f) + ".MTL_VISIBLE_FN_REF", m);
            reference->copyAttributesFrom(made);
            made->replaceUsesWithIf(reference, [&](llvm::Use &u) { auto *call = dyn_cast<llvm::CallBase>(u.getUser()); return call && call->isCallee(&u); });
            if (reference->use_empty()) reference->eraseFromParent();
            else m.getOrInsertNamedMetadata("air.visible_function_references")->addOperand(n.node({n.s("air.visible_function_reference"), llvm::ConstantAsMetadata::get(reference), n.s(nameOf(f))}));
        }
        made->setName(nameOf(f));
        all[made] = body;
    }
    return all;
}

// What a linker looks for: each name that is called and has no body must be in one of the libraries given.
void
Builder::link(const std::set<llvm::GlobalValue *> &bodies)
{
    std::map<std::string, std::set<std::string>> missing;
    for (auto &f : m) {
        std::string name = f.getName().str();
        bool ours = StringRef(name).starts_with("air.") || StringRef(name).starts_with("llvm.") || StringRef(name).starts_with("___metal") || StringRef(name).starts_with("finch.") || StringRef(name).ends_with(".MTL_CONTROL_POINT_FN") || StringRef(name).ends_with(".MTL_VISIBLE_FN_REF");
        if (!f.isDeclaration() || f.use_empty() || ours || std::find(options.symbols.begin(), options.symbols.end(), name) != options.symbols.end()) continue;
        std::set<llvm::Function *> seen;
        std::vector<llvm::Function *> from{&f};
        while (!from.empty()) {
            auto *one = from.back();
            from.pop_back();
            for (auto *u : one->users()) {
                auto *i = dyn_cast<llvm::Instruction>(u);
                auto *user = i ? i->getFunction() : nullptr;
                if (!user || !seen.insert(user).second) continue;
                if (user->hasExternalLinkage() && !bodies.count(user)) missing[name].insert(user->getName().str());
                else from.push_back(user);
            }
        }
    }
    if (missing.empty()) return;
    undefined = "Undefined symbol(s) for architecture 'air64':\n";
    for (auto &[name, users] : missing) {
        undefined += "  '" + name + "', referenced from:\n";
        for (auto &u : users) undefined += "      " + u + " in program_object_0\n";
    }
    undefined += "error: symbol(s) not found for target 'air64-apple-macosx26.4.0'\n";
}

void
Builder::find(const DeclContext *in)
{
    for (const Decl *d : in->decls()) {
        if (auto *v = dyn_cast<VarDecl>(d))
            if (auto *a = attribute(v, "msl.function_constant")) constants.push_back({v, nullptr, number(a, 0, 0)});
        if (auto *s = dyn_cast<NamespaceDecl>(d); s ? s->getName() != "metal" && s->getName() != "simd" : isa<LinkageSpecDecl>(d)) find(cast<DeclContext>(d));
    }
}

// What the device gives, by the attribute that asks for it.
bool
Builder::builtin(const Decl *d, QualType t, unsigned stage, List &words)
{
    (void)t;
    static const std::set<StringRef> plain = {
        "vertex_id", "instance_id", "base_vertex", "base_instance", "front_facing", "primitive_id", "sample_id", "point_coord", "viewport_array_index", "render_target_array_index",
        "amplification_count", "amplification_id", "patch_id", "position_in_patch", "thread_position_in_grid", "thread_position_in_threadgroup", "thread_index_in_threadgroup", "threadgroup_position_in_grid",
        "threads_per_grid", "threads_per_threadgroup", "threadgroups_per_grid", "dispatch_threads_per_threadgroup", "grid_origin", "grid_size", "stage_in_grid_origin", "stage_in_grid_size",
        "thread_index_in_simdgroup", "thread_index_in_quadgroup", "simdgroup_index_in_threadgroup", "quadgroup_index_in_threadgroup", "simdgroups_per_threadgroup",
        "quadgroups_per_threadgroup", "threads_per_simdgroup", "dispatch_simdgroups_per_threadgroup", "dispatch_quadgroups_per_threadgroup"};
    for (auto *a : d->specific_attrs<AnnotateAttr>()) {
        StringRef k = a->getAnnotation();
        if (!k.consume_front("msl.")) continue;
        if (k == "thread_execution_width" || k == "threads_execution_width") k = "threads_per_simdgroup";
        if (plain.count(k)) { words.push_back(n.s("air." + k.str())); return true; }
        if (k == "sample_mask") { words.push_back(n.s("air.sample_mask_in")); return true; }
        if (k == "position" && stage == 1) { words = {n.s("air.position"), n.s("air.center"), n.s("air.no_perspective")}; return true; }
        if (k == "barycentric_coord") {
            words = {n.s("air.barycentric_coord"), n.s("air.center"), n.s(attribute(d, "msl.center_no_perspective") ? "air.no_perspective" : "air.perspective")};
            return true;
        }
        if (k == "color" && stage == 1) { words = {n.s("air.render_target"), n.i(number(a, 0, 0))}, ordered(d, words); return true; }
    }
    return false;
}

void
Builder::resource(QualType t, int64_t location, int64_t count, List &words, const Decl *d)
{
    QualType element = t;
    uint64_t k;
    isArray(t, element, k, c);
    words.push_back(n.s(isTexture(element) ? "air.texture" : isSampler(element) ? "air.sampler" : "air." + typeName(element, c)));
    words.push_back(n.s("air.location_index")), words.push_back(n.i(location)), words.push_back(n.i(count));
    if (isTexture(element)) words.push_back(n.s(std::string("air.") + accesses[textureAccess(element)])), ordered(d, words);
    if (isTable(element)) words.push_back(n.s("air.read"));
}

void
Builder::buffer(QualType to, bool reference, int64_t location, List &words, const Decl *d)
{
    int64_t size = to->isIncompleteType() || to->isVoidType() ? 1 : c.getTypeSizeInChars(to).getQuantity();
    int64_t align = to->isIncompleteType() || to->isVoidType() ? 1 : c.getTypeAlignInChars(to).getQuantity();
    QualType element = to;
    uint64_t count;
    while (auto *a = c.getAsArrayType(element)) element = a->getElementType();
    (void)count;
    bool arguments = isStructure(element) && holdsArguments(element, c);
    unsigned space = to.getAddressSpace() == LangAS::Default ? 0 : c.getTargetAddressSpace(to.getAddressSpace());
    words.push_back(n.s(arguments ? "air.indirect_buffer" : "air.buffer"));
    if (reference) words.push_back(n.s("air.buffer_size")), words.push_back(n.i(size));
    words.push_back(n.s("air.location_index")), words.push_back(n.i(location)), words.push_back(n.i(1));
    words.push_back(n.s(space == 2 || to.isConstQualified() || element.isConstQualified() ? "air.read" : "air.read_write"));
    words.push_back(n.s("air.address_space")), words.push_back(n.i(space)), ordered(d, words);
    if (isDescribed(element, c)) words.push_back(n.s("air.struct_type_info")), words.push_back(structure(element, arguments));
    words.push_back(n.s("air.arg_type_size")), words.push_back(n.i(size));
    words.push_back(n.s("air.arg_type_align_size")), words.push_back(n.i(align));
}

llvm::MDNode *
Builder::structure(QualType t, bool arguments)
{
    // (a structure can lead back to itself: a node stands in for it while its members are described)
    auto &known = structures[{t.getCanonicalType().getUnqualifiedType().getAsOpaquePtr(), arguments}];
    if (known) return known;
    auto later = llvm::MDNode::getTemporary(x, {});
    known = later.get();
    List all;
    int64_t id = 0, ordinal = 0;
    members(t, 0, arguments, id, ordinal, all);
    llvm::MDNode *made = n.node(all);
    llvm::TrackingMDNodeRef kept(made);
    later->replaceAllUsesWith(made);
    made = kept.get();
    if (!made->isResolved() && llvm::none_of(structures, [](auto &s) { return s.second && s.second->isTemporary(); })) made->resolveCycles();
    return structures[{t.getCanonicalType().getUnqualifiedType().getAsOpaquePtr(), arguments}] = made;
}
void
Builder::members(QualType t, uint64_t at, bool arguments, int64_t &id, int64_t &ordinal, List &all)
{
    const RecordDecl *r = t->getAsRecordDecl();
    if (!r->isCompleteDefinition()) return;                  // (a template's, pointed to and never looked into)
    const ASTRecordLayout &l = c.getASTRecordLayout(r);
    if (auto *d = dyn_cast<CXXRecordDecl>(r))
        for (auto &b : d->bases()) members(b.getType(), at + (uint64_t)l.getBaseClassOffset(b.getType()->getAsCXXRecordDecl()).getQuantity(), arguments, id, ordinal, all);
    for (auto *f : r->fields()) {
        QualType type = f->getType(), element = type;
        uint64_t count = 0, one = 0, total = 1;
        for (QualType inner; !library(element, "array") && isArray(element, inner, one, c); element = inner) total *= one, count = total;
        if (isDescribed(element, c)) all.push_back(n.s("air.struct_type_info")), all.push_back(structure(element, arguments));
        all.push_back(n.i((int64_t)(at + l.getFieldOffset(f->getFieldIndex()) / 8)));
        all.push_back(n.i(element->isIncompleteType() ? 0 : c.getTypeSizeInChars(element).getQuantity()));
        all.push_back(n.i((int64_t)count)), all.push_back(n.s(typeName(element, c))), all.push_back(n.s(library(t, "array") ? "__elems" : f->getName()));
        if (!arguments) continue;
        id = number(attribute(f, "msl.id"), 0, id);
        List words{n.i(ordinal++)};
        QualType held = element;
        uint64_t elements = std::max<uint64_t>(count, 1);
        if (library(element, "array")) isArray(element, held, elements, c);
        all.push_back(n.s("air.indirect_argument"));
        if (isStructure(held)) {
            all.push_back(n.i(id)), id += (int64_t)elements;
            continue;
        }
        if (isTexture(held) || isSampler(held) || isObject(held)) resource(held, id, (int64_t)elements, words, f);
        else if (held->isPointerType() || held->isReferenceType()) buffer(held->getPointeeType(), held->isReferenceType(), id, words, f);
        else words.push_back(n.s("air.indirect_constant")), words.push_back(n.s("air.location_index")), words.push_back(n.i(id)), words.push_back(n.i(1));
        named(words, element, f);
        all.push_back(n.node(words)), id += (int64_t)elements;
    }
}

// What the library asks for a control point with becomes a call of the function the device gives them by.
void
Builder::controlPoints()
{
    auto &names = c.Idents;
    for (auto *space : c.getTranslationUnitDecl()->lookup(&names.get("metal"))) {
        auto *s = dyn_cast<NamespaceDecl>(space);
        if (!s) continue;
        for (auto *d : s->lookup(&names.get("__control_point"))) {
            auto *t = dyn_cast<FunctionTemplateDecl>(d);
            if (!t) continue;
            for (auto *f : t->specializations()) {
                auto *made = dyn_cast<llvm::Function>(g.GetAddrOfGlobal(GlobalDecl(f), false)->stripPointerCasts());
                if (!made || !made->isDeclaration()) continue;
                QualType of = f->getParamDecl(0)->getType()->getPointeeType();
                std::vector<Leaf> all;
                leaves(of, 0, c, all);
                std::vector<llvm::Type *> types;
                for (auto &l : all) types.push_back(memoryType(l.type));
                auto *pointer = llvm::PointerType::get(x, 0);
                auto to = m.getOrInsertFunction(pointFunction(of), llvm::FunctionType::get(llvm::StructType::get(x, types), {llvm::Type::getInt32Ty(x), pointer}, false));
                auto *given = cast<llvm::Function>(to.getCallee());
                given->setOnlyReadsMemory(), given->setDoesNotThrow(), given->setWillReturn();
                llvm::IRBuilder<> b(llvm::BasicBlock::Create(x, "", made));
                auto *point = b.CreateCall(to, {made->getArg(1), made->getArg(2)});
                for (unsigned i = 0; i < all.size(); i++)
                    b.CreateAlignedStore(b.CreateExtractValue(point, i), b.CreateConstInBoundsGEP1_64(b.getInt8Ty(), made->getArg(0), all[i].offset),
                                         llvm::commonAlignment(c.getTypeAlignInChars(of).getAsAlign(), all[i].offset));
                b.CreateRetVoid();
            }
        }
    }
}
void
Builder::describe(Input &in, QualType points)
{
    QualType of = templateArgument(points, 0)->getAsType();
    std::vector<Leaf> all;
    leaves(of, 0, c, all);
    in.points = pointFunction(of);
    int64_t next = 0;
    for (auto &l : all) {
        Input one;
        one.argument = 0;
        if (auto *a = attribute(l.field, "msl.function_constant")) one.when = variable(a);
        next = number(attribute(l.field, "msl.attribute"), 0, next);
        one.words = {n.s("air.location_index"), n.i(next++), n.i(1)};
        named(one.words, l.type, l.field);
        in.members.push_back(std::move(one));
    }
}

// What a function gives back, for the next stage or a texture.
void
Builder::output(Entry &e, const FieldDecl *f, QualType t, int64_t &color)
{
    List w;
    if (e.stage == 0) {
        if (!f || attribute(f, "msl.position")) {
            w = {n.s("air.position")};
            if (f && attribute(f, "msl.invariant")) w.push_back(n.s("air.invariant"));
        } else if (attribute(f, "msl.point_size")) w = {n.s("air.point_size")};
        else if (attribute(f, "msl.clip_distance")) {
            QualType element;
            uint64_t count = 1;
            isArray(t, element, count, c);
            w = {n.s("air.clip_distance"), n.s("air.clip_distance_array_size"), n.i((int64_t)count)};
        } else if (attribute(f, "msl.render_target_array_index")) w = {n.s("air.render_target_array_index")};
        else if (attribute(f, "msl.viewport_array_index")) w = {n.s("air.viewport_array_index")};
        else w = {n.s("air.vertex_output"), n.s(linked(f, t))};
    } else {
        const Decl *d = f;
        if (!d) d = e.decl;
        if (auto *a = attribute(d, "msl.depth")) w = {n.s("air.depth"), n.s("air.depth_qualifier"), n.s("air." + (text(a, 0).empty() ? "any" : text(a, 0)))};
        else if (attribute(d, "msl.sample_mask")) w = {n.s("air.sample_mask")};
        else if (attribute(d, "msl.stencil")) w = {n.s("air.stencil")};
        else {
            color = number(attribute(d, "msl.color"), 0, color);
            w = {n.s("air.render_target"), n.i(color++), n.i(number(attribute(d, "msl.index"), 0, 0))}, ordered(d, w);
        }
    }
    named(w, t, f);
    auto *when = f ? attribute(f, "msl.function_constant") : nullptr;
    e.outputs.push_back({w, when ? variable(when) : nullptr});
}

void
Builder::wrap(Entry &e)
{
    const FunctionDecl *f = e.decl;
    auto *callee = dyn_cast<llvm::Function>(g.GetAddrOfGlobal(GlobalDecl(f), false)->stripPointerCasts());
    if (!callee || callee->isDeclaration()) return;
    if (callee->getName() == e.name) callee->setName(e.name + ".body");

    // The arguments, and how each gets to the function's own parameters.
    std::vector<llvm::Type *> types;
    struct Move { unsigned parameter; enum { Whole, Into, Pointer, Copy } how; uint64_t offset; QualType type; unsigned argument; };
    std::vector<Move> moves;
    std::map<StringRef, std::set<int64_t>> taken;
    auto given = [&](const Decl *p) {
        for (const char *k : {"msl.buffer", "msl.texture", "msl.sampler", "msl.threadgroup"})
            if (auto *a = attribute(p, k)) taken[k].insert(number(a, 0, 0));
    };
    auto loose = [&](const ParmVarDecl *p) { return isStructure(p->getType()) && !attribute(p, "msl.stage_in"); };
    for (auto *p : f->parameters()) {
        given(p);
        if (!loose(p)) continue;
        std::vector<Leaf> all;
        leaves(p->getType(), 0, c, all);
        for (auto &l : all) given(l.field);
    }
    auto location = [&](const Decl *p, const char *kind, int64_t count) {
        if (auto *a = attribute(p, kind)) return number(a, 0, 0);
        int64_t at = 0;
        while (taken[kind].count(at)) at++;
        for (int64_t i = 0; i < count; i++) taken[kind].insert(at + i);
        return at;
    };
    // A parameter, or a member of a structure of resources or colors.
    auto one = [&](unsigned i, const DeclaratorDecl *p, QualType t, uint64_t offset, bool member, int64_t *color) {
        QualType element = t;
        Input in;
        in.argument = (unsigned)types.size();
        if (auto *a = attribute(p, "msl.function_constant")) in.when = variable(a);
        uint64_t count = 1;
        bool array = isArray(t, element, count, c);
        if (isTexture(element) || isSampler(element) || isTable(t)) {
            const char *kind = isTexture(element) ? "msl.texture" : isTable(t) ? "msl.buffer" : "msl.sampler";
            resource(t, location(p, kind, (int64_t)count), (int64_t)count, in.words, p);
            types.push_back(array ? llvm::PointerType::get(x, 0) : valueType(t));
            moves.push_back({i, !array ? Move::Into : member ? Move::Copy : Move::Pointer, offset, t, in.argument});
        } else if (t->isPointerType() || t->isReferenceType()) {
            QualType to = t->getPointeeType();
            bool group = to.getAddressSpace() == LangAS::opencl_local;
            if (to.getAddressSpace() == LangAS::Default) {
                bad(p->getLocation(), "pointer or reference parameters of a function that a pipeline runs must be in the device, constant or threadgroup address space");
                return false;
            }
            buffer(to, t->isReferenceType(), location(p, group ? "msl.threadgroup" : "msl.buffer", 1), in.words, p);
            types.push_back(llvm::PointerType::get(x, c.getTargetAddressSpace(to.getAddressSpace())));
            moves.push_back({i, member ? Move::Into : Move::Whole, offset, t, in.argument});
        } else if (member && e.stage == 1 && (t->isArithmeticType() || t->isVectorType())) {
            in.words = {n.s("air.render_target"), n.i(number(attribute(p, "msl.color"), 0, *color))}, ++*color, ordered(p, in.words);
            types.push_back(valueType(t));
            moves.push_back({i, Move::Into, offset, t, in.argument});
        } else if (!member && builtin(p, t, e.stage, in.words)) {
            types.push_back(valueType(t));
            moves.push_back({i, t->isRecordType() ? Move::Into : Move::Whole, 0, t, in.argument});
        } else {
            bad(p->getLocation(), "invalid type '" + typeName(t, c) + "' for input declaration in a " + stageNames[e.stage] + " function");
            return false;
        }
        named(in.words, t, p);
        e.inputs.push_back(std::move(in));
        return true;
    };
    for (unsigned i = 0; i < f->getNumParams(); i++) {
        const ParmVarDecl *p = f->getParamDecl(i);
        QualType t = p->getType();
        Input in;
        in.argument = (unsigned)types.size();
        if (auto *a = attribute(p, "msl.function_constant")) in.when = variable(a);
        if (isControlPoints(t)) {
            describe(in, t);
            types.push_back(valueType(t));
            moves.push_back({i, Move::Into, 0, t, in.argument});
            e.inputs.push_back(std::move(in));
            continue;
        }
        if (attribute(p, "msl.stage_in")) {
            if (!isStructure(t)) { bad(p->getLocation(), "type '" + typeName(t, c) + "' is not valid for attribute 'stage_in'"); return; }
            std::vector<Leaf> all;
            leaves(t, 0, c, all);
            int64_t next = 0;
            for (auto &l : all) {
                if (e.stage == 1 && (attribute(l.field, "msl.point_size") || attribute(l.field, "msl.clip_distance"))) continue;     // (not readable there)
                Input one;
                one.argument = (unsigned)types.size();
                if (auto *a = attribute(l.field, "msl.function_constant")) one.when = variable(a);
                QualType shown = l.type;
                if (isControlPoints(l.type)) {
                    describe(one, l.type);
                    moves.push_back({i, Move::Into, l.offset, l.type, one.argument});
                    types.push_back(valueType(l.type));
                    e.inputs.push_back(std::move(one));
                    continue;
                }
                if (builtin(l.field, l.type, e.stage, one.words)) {}
                else if (e.stage == 1 && isInterpolant(l.type)) {
                    shown = templateArgument(l.type, 0)->getAsType();
                    one.words = {n.s("air.fragment_input"), n.s(linked(l.field, shown)), n.s("air.interpolation_function"),
                                 n.s(templateArgument(l.type, 1)->getAsType()->getAsRecordDecl()->getName() == "no_perspective" ? "air.no_perspective" : "air.perspective")};
                }
                else if (e.stage == 1) {
                    one.words = {n.s("air.fragment_input"), n.s(linked(l.field, l.type))};
                    QualType scalar = l.type;
                    if (auto *v = scalar->getAs<clang::VectorType>()) scalar = v->getElementType();
                    if (attribute(l.field, "msl.flat") || !scalar->isFloatingType()) one.words.push_back(n.s("air.flat"));
                    else {
                        const char *where = "air.center", *how = "air.perspective";
                        for (const char *w : {"center", "centroid", "sample"})
                            for (const char *h : {"perspective", "no_perspective"})
                                if (attribute(l.field, std::string("msl.") + w + "_" + h)) {
                                    where = !strcmp(w, "center") ? "air.center" : !strcmp(w, "centroid") ? "air.centroid" : "air.sample";
                                    how = !strcmp(h, "perspective") ? "air.perspective" : "air.no_perspective";
                                }
                        one.words.push_back(n.s(where)), one.words.push_back(n.s(how));
                    }
                } else {
                    next = number(attribute(l.field, "msl.attribute"), 0, next);
                    one.words = {n.s(e.stage == 2 ? "air.stage_in" : patchOf(f).empty() ? "air.vertex_input" : "air.patch_input"), n.s("air.location_index"), n.i(next++), n.i(1)};
                }
                named(one.words, shown, l.field);
                moves.push_back({i, Move::Into, l.offset, l.type, one.argument});
                types.push_back(valueType(l.type));
                e.inputs.push_back(std::move(one));
            }
            continue;
        }
        if (loose(p)) {
            std::vector<Leaf> all;
            leaves(t, 0, c, all);
            int64_t color = 0;
            for (auto &l : all)
                if (!one(i, l.field, l.type, l.offset, true, &color)) return;
            continue;
        }
        if (!one(i, p, t, 0, false, nullptr)) return;
    }

    // What comes back.
    QualType back = f->getReturnType();
    std::vector<Leaf> results;
    int64_t color = 0;
    bool structured = isStructure(back);
    llvm::Type *result = llvm::Type::getVoidTy(x);
    if (structured) {
        leaves(back, 0, c, results);
        std::vector<llvm::Type *> parts;
        for (auto &l : results) output(e, l.field, l.type, color), parts.push_back(memoryType(l.type));
        if (parts.size() == 1) result = parts[0];
        else if (!parts.empty()) result = llvm::StructType::get(x, parts, true);
    } else if (!back->isVoidType()) {
        output(e, nullptr, back, color);
        result = memoryType(back);
    }

    auto *wrapper = llvm::Function::Create(llvm::FunctionType::get(result, types, false), llvm::GlobalValue::ExternalLinkage, e.name, m);
    wrapper->setDoesNotThrow();
    llvm::IRBuilder<> b(llvm::BasicBlock::Create(x, "", wrapper));
    b.setFastMathFlags({});
    // (parameters as the function takes them: a place for the result, then values, or places for what's passed whole)
    std::vector<llvm::Value *> call;
    llvm::AllocaInst *room = nullptr;
    if (callee->hasStructRetAttr()) {
        room = b.CreateAlloca(memoryType(back));
        room->setAlignment(c.getTypeAlignInChars(back).getAsAlign());
        call.push_back(room);
    }
    std::vector<llvm::Value *> places(f->getNumParams());
    for (unsigned i = 0; i < f->getNumParams(); i++) {
        QualType t = f->getParamDecl(i)->getType();
        if (!t->isRecordType()) continue;
        auto *a = b.CreateAlloca(memoryType(t));
        a->setAlignment(c.getTypeAlignInChars(t).getAsAlign());
        places[i] = a;
    }
    std::vector<llvm::Value *> values(f->getNumParams());
    for (auto &v : moves) {
        llvm::Value *a = wrapper->getArg(v.argument);
        if (v.how == Move::Whole) values[v.parameter] = a;
        else if (v.how == Move::Pointer) places[v.parameter] = a;
        else if (v.how == Move::Copy)
            b.CreateMemCpy(b.CreateConstInBoundsGEP1_64(b.getInt8Ty(), places[v.parameter], v.offset), llvm::Align(8), a, llvm::Align(8), (uint64_t)c.getTypeSizeInChars(v.type).getQuantity());
        else {
            if (v.type->isBooleanType()) a = b.CreateZExt(a, b.getInt8Ty());
            if (isSampler(v.type)) a = b.CreatePtrToInt(a, b.getInt64Ty());
            llvm::Value *to = v.offset ? b.CreateConstInBoundsGEP1_64(b.getInt8Ty(), places[v.parameter], v.offset) : places[v.parameter];
            b.CreateAlignedStore(a, to, llvm::commonAlignment(c.getTypeAlignInChars(f->getParamDecl(v.parameter)->getType()).getAsAlign(), v.offset));
        }
    }
    // (a structure's members are arguments of their own, as clang.patch has it, unless it has to be copied by its own code or is empty)
    auto *type = callee->getFunctionType();
    for (unsigned i = 0; i < f->getNumParams(); i++) {
        auto *structure = values[i] ? nullptr : dyn_cast<llvm::StructType>(memoryType(f->getParamDecl(i)->getType()));
        auto *record = f->getParamDecl(i)->getType()->getAsCXXRecordDecl();
        unsigned at = (unsigned)call.size();
        if (structure && record && record->canPassInRegisters() && !(at < type->getNumParams() && callee->hasParamAttribute(at, llvm::Attribute::ByVal)))
            for (unsigned k = 0; k < structure->getNumElements(); k++) call.push_back(b.CreateLoad(structure->getElementType(k), b.CreateStructGEP(structure, places[i], k)));
        else call.push_back(values[i] ? values[i] : places[i]);
    }
    bool fits = call.size() == type->getNumParams();
    for (unsigned i = 0; fits && i < call.size(); i++) fits = call[i]->getType() == type->getParamType(i);
    if (!fits) { bad(f->getLocation(), "the function's parameters aren't as they were expected"); return; }
    auto *made = b.CreateCall(callee, call);
    made->setCallingConv(callee->getCallingConv());
    made->setAttributes(callee->getAttributes());
    if (result->isVoidTy()) b.CreateRetVoid();
    else if (!structured) {
        llvm::Value *v = room ? b.CreateLoad(result, room) : (llvm::Value *)made;
        b.CreateRet(v->getType() == result ? v : b.CreateZExt(v, result));
    } else {
        if (!room) {
            room = b.CreateAlloca(made->getType());
            b.CreateStore(made, room);
        }
        llvm::Value *all = llvm::PoisonValue::get(result);
        for (unsigned i = 0; i < results.size(); i++) {
            auto align = llvm::commonAlignment(c.getTypeAlignInChars(back).getAsAlign(), results[i].offset);
            llvm::Value *v = b.CreateAlignedLoad(memoryType(results[i].type), b.CreateConstInBoundsGEP1_64(b.getInt8Ty(), room, results[i].offset), align);
            all = results.size() == 1 ? v : b.CreateInsertValue(all, v, i);
        }
        b.CreateRet(all);
    }
    e.function = wrapper, e.body = callee;

    if (auto *a = attribute(f, "msl.patch")) {
        List w{n.s("air.patch"), n.s(text(a, 0))};
        if (a->args_size() > 1) w.push_back(n.s("air.patch_control_point")), w.push_back(n.i(number(a, 1, 0)));
        e.extras.push_back(n.node(w));
    }
    if (attribute(f, "msl.early_fragment_tests")) e.extras.push_back(n.s("early_fragment_tests"));
    if (auto *a = attribute(f, "msl.max_total_threads_per_threadgroup")) e.extras.push_back(n.node({n.s("air.max_work_group_size"), n.i(number(a, 0, 0))}));
}

// Numbers too large for an integer become its largest one, in Metal: no operator of LLVM's.
void
Builder::convert()
{
    std::vector<llvm::CastInst *> all;
    for (auto &f : m)
        for (auto &i : llvm::instructions(f))
            if (isa<llvm::FPToSIInst>(i) || isa<llvm::FPToUIInst>(i)) all.push_back(cast<llvm::CastInst>(&i));
    auto name = [](llvm::Type *t) {
        std::string s;
        if (auto *v = dyn_cast<llvm::FixedVectorType>(t)) s = "v" + std::to_string(v->getNumElements());
        t = t->getScalarType();
        return s + (t->isIntegerTy() ? "i" + std::to_string(t->getIntegerBitWidth()) : t->isHalfTy() ? "f16" : "f32");
    };
    for (auto *i : all) {
        std::string n = std::string("air.convert.") + (isa<llvm::FPToSIInst>(i) ? "s." : "u.") + name(i->getDestTy()) + ".f." + name(i->getSrcTy());
        auto to = m.getOrInsertFunction(n, llvm::FunctionType::get(i->getDestTy(), {i->getSrcTy()}, false));
        auto *f = cast<llvm::Function>(to.getCallee());
        f->setDoesNotAccessMemory(), f->setDoesNotThrow(), f->setWillReturn();
        auto *call = llvm::CallInst::Create(to, {i->getOperand(0)}, "", i->getIterator());
        i->replaceAllUsesWith(call), i->eraseFromParent();
    }
}

// Samplers are a word: of the ones the program makes, what they do (with its last bit set), which
// AIR has in a variable of their own; of others, where they are.
void
Builder::samplers()
{
    auto *f = m.getFunction("finch.sampler");
    if (!f) return;
    auto *pointer = llvm::PointerType::get(x, 2);
    std::map<uint64_t, llvm::GlobalVariable *> made;
    std::map<llvm::Value *, llvm::Value *> done;
    std::function<llvm::Value *(llvm::Value *, llvm::Instruction *)> resolve = [&](llvm::Value *v, llvm::Instruction *before) -> llvm::Value * {
        if (auto *k = dyn_cast<llvm::ConstantInt>(v)) {
            uint64_t bits = k->getZExtValue();
            if (!(bits >> 63)) return llvm::ConstantExpr::getIntToPtr(k, pointer);
            auto *&g = made[bits];
            if (!g) {
                g = new llvm::GlobalVariable(m, k->getType(), true, llvm::GlobalValue::ExternalLinkage, k, "__air_sampler_state", nullptr, llvm::GlobalValue::NotThreadLocal, 2);
                m.getOrInsertNamedMetadata("air.sampler_states")->addOperand(n.node({n.s("air.sampler_state"), llvm::ConstantAsMetadata::get(g)}));
            }
            return g;
        }
        if (auto at = done.find(v); at != done.end()) return at->second;
        if (auto *s = dyn_cast<llvm::SelectInst>(v))
            return done[v] = llvm::SelectInst::Create(s->getCondition(), resolve(s->getTrueValue(), s), resolve(s->getFalseValue(), s), "", s->getIterator());
        if (auto *p = dyn_cast<llvm::PHINode>(v)) {
            auto *q = llvm::PHINode::Create(pointer, p->getNumIncomingValues(), "", p->getIterator());
            done[v] = q;
            for (unsigned i = 0; i < p->getNumIncomingValues(); i++) q->addIncoming(resolve(p->getIncomingValue(i), p->getIncomingBlock(i)->getTerminator()), p->getIncomingBlock(i));
            return q;
        }
        llvm::IRBuilder<> b(before);
        if (auto *i = dyn_cast<llvm::Instruction>(v); i && !isa<llvm::PHINode>(i)) b.SetInsertPoint(i->getNextNode());
        else if (isa<llvm::Argument>(v)) b.SetInsertPoint(&*before->getFunction()->getEntryBlock().getFirstInsertionPt());
        return done[v] = b.CreateIntToPtr(v, pointer);
    };
    for (auto *u : llvm::make_early_inc_range(f->users())) {
        auto *call = cast<llvm::CallInst>(u);
        call->replaceAllUsesWith(resolve(call->getArgOperand(0), call));
        call->eraseFromParent();
    }
    f->eraseFromParent();
}

std::vector<Function>
Builder::run()
{
    find(c.getTranslationUnitDecl());
    std::vector<std::pair<const FunctionDecl *, unsigned>> all;
    functions(c.getTranslationUnitDecl(), all);
    for (auto &[f, stage] : all) entries.push_back({f, nameOf(f), stage, nullptr, nullptr, {}, {}, {}});
    auto visible = nameVisible(c.getTranslationUnitDecl());
    for (auto &e : entries) wrap(e);
    controlPoints();
    if (c.getDiagnostics().hasErrorOccurred()) return {};

    std::set<llvm::GlobalValue *> kept, bodies;
    for (auto &e : entries) bodies.insert(e.body);
    link(bodies);
    if (!undefined.empty()) return {};
    for (auto v = visible.begin(); v != visible.end();) v = v->first->isDeclaration() ? visible.erase(v) : std::next(v);     // (which may go now)
    auto keep = [&](llvm::GlobalVariable *v) {
        if (!v) return;
        if (!v->hasInitializer()) v->setInitializer(llvm::Constant::getNullValue(v->getValueType()));
        v->setLinkage(llvm::GlobalValue::ExternalLinkage), v->setConstant(false), v->setExternallyInitialized(true), kept.insert(v);
    };
    for (auto &k : constants) keep(k.global = global(k.decl));
    for (auto &e : entries) {
        kept.insert(e.function);
        for (auto &o : e.outputs) if (o.second) keep(global(o.second));
        for (auto &i : e.inputs) {
            if (i.when) keep(global(i.when));
            for (auto &k : i.members) if (k.when) keep(global(k.when));
        }
    }
    for (auto &g : m.globals())
        if (!kept.count(&g) && !g.isDeclaration() && !g.getName().starts_with("llvm.")) g.setLinkage(llvm::GlobalValue::InternalLinkage);
    for (auto &f : m) {
        f.removeFnAttr(llvm::Attribute::NoInline), f.removeFnAttr(llvm::Attribute::OptimizeNone);
        if (f.isDeclaration() || kept.count(&f)) continue;
        auto shown = visible.find(&f);
        if (shown != visible.end() || (options.dynamic && !bodies.count(&f) && (f.hasExternalLinkage() || f.hasWeakODRLinkage()))) {
            f.setLinkage(llvm::GlobalValue::ExternalLinkage), kept.insert(&f), exported.push_back(&f);
            continue;
        }
        f.setLinkage(llvm::GlobalValue::InternalLinkage), f.addFnAttr(llvm::Attribute::AlwaysInline);
    }
    convert();

    llvm::LoopAnalysisManager la;
    llvm::FunctionAnalysisManager fa;
    llvm::CGSCCAnalysisManager ga;
    llvm::ModuleAnalysisManager ma;
    llvm::PipelineTuningOptions tuning;
    tuning.LoopVectorization = tuning.SLPVectorization = tuning.LoopInterleaving = false;
    llvm::PassBuilder passes(nullptr, tuning);
    passes.registerModuleAnalyses(ma), passes.registerCGSCCAnalyses(ga), passes.registerFunctionAnalyses(fa), passes.registerLoopAnalyses(la);
    passes.crossRegisterProxies(la, fa, ga, ma);
    passes.buildPerModuleDefaultPipeline(llvm::OptimizationLevel::O2).run(m, ma);
    samplers();

    std::vector<Function> made;
    for (auto *f : exported) made.push_back({f->getName().str(), visible.count(f) && !options.dynamic ? 4u : 3u});
    for (auto &[f, decl] : visible) {
        List outputs, inputs, w{n.s("air.visible_output")};
        named(w, decl->getReturnType(), nullptr), outputs.push_back(n.node(w));
        for (auto *p : decl->parameters()) {
            List i{n.i((int64_t)inputs.size()), n.s("air.visible_input")};
            named(i, p->getType(), p), inputs.push_back(n.node(i));
        }
        m.getOrInsertNamedMetadata("air.visible")->addOperand(n.node({llvm::ConstantAsMetadata::get(f), n.node(outputs), n.node(inputs)}));
    }
    static const char *stages[] = {"air.vertex", "air.fragment", "air.kernel"};
    for (auto &e : entries) {
        List inputs;
        auto depends = [&](List &w, const VarDecl *when) {
            if (when) w.push_back(n.s("air.function_constant")), w.push_back(n.node({llvm::ConstantAsMetadata::get(global(when)), n.s(typeName(when->getType(), c)), n.s(when->getName())}));
        };
        for (auto &i : e.inputs) {
            List w{n.i(i.argument)};
            depends(w, i.when);
            if (!i.points.empty()) {
                // (which members it asks for: what it takes out of the function's answers)
                auto *f = m.getFunction(i.points);
                std::set<unsigned> used;
                if (f)
                    for (auto *u : f->users())
                        if (auto *call = dyn_cast<llvm::CallInst>(u); call && call->getFunction() == e.function && call->getArgOperand(1) == e.function->getArg(i.argument))
                            for (auto *v : call->users())
                                if (auto *out = dyn_cast<llvm::ExtractValueInst>(v)) used.insert(out->getIndices()[0]);
                w.push_back(n.s("air.patch_control_point_input"));
                w.push_back(n.node({n.s("air.patch_control_point_function"), f ? llvm::ConstantAsMetadata::get(f) : nullptr}));
                for (unsigned k = 0; k < i.members.size(); k++) {
                    List one;
                    depends(one, i.members[k].when);
                    one.insert(one.end(), i.members[k].words.begin(), i.members[k].words.end());
                    if (!used.count(k)) one.push_back(n.s("air.arg_unused"));
                    w.push_back(n.node(one));
                }
            }
            w.insert(w.end(), i.words.begin(), i.words.end());
            if (e.function->getArg(i.argument)->use_empty()) w.push_back(n.s("air.arg_unused"));
            inputs.push_back(n.node(w));
        }
        List outputs;
        for (auto &[words, when] : e.outputs) {
            List w;
            depends(w, when);
            w.insert(w.end(), words.begin(), words.end());
            outputs.push_back(n.node(w));
        }
        List node{llvm::ConstantAsMetadata::get(e.function), n.node(outputs), n.node(inputs)};
        node.insert(node.end(), e.extras.begin(), e.extras.end());
        m.getOrInsertNamedMetadata(stages[e.stage])->addOperand(n.node(node));
        made.push_back({e.name, e.stage});
    }
    for (auto &k : constants)
        m.getOrInsertNamedMetadata("air.function_constants")->addOperand(n.node({llvm::ConstantAsMetadata::get(k.global), n.s(typeName(k.decl->getType(), c)), n.s(k.decl->getName()), n.i(k.index)}));
    m.setTargetTriple("air64-apple-macosx26.0.0");
    return made;
}

}  // namespace

std::vector<const FunctionDecl *>
pipelineFunctions(ASTContext &c)
{
    std::vector<std::pair<const FunctionDecl *, unsigned>> all;
    functions(c.getTranslationUnitDecl(), all);
    std::vector<const FunctionDecl *> found;
    for (auto &[f, stage] : all) found.push_back(f);
    return found;
}

void checkFunctions(ASTContext &context) { Check(context).run(); }

std::vector<Function>
makeAIR(ASTContext &context, CodeGenerator &generator, const Options &options, std::string &undefined)
{
    Builder b(context, generator, options);
    auto made = b.run();
    undefined = b.undefined;
    return made;
}

}  // namespace msl
