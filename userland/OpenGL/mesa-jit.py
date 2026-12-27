#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Lets llvmpipe's compiled shaders run in arm64e programs (mesa.sh runs this on the pinned source).

- Addresses of functions are signed in arm64e's C and plain in the code LLVM makes here, so they
  are signed on the way out of it and stripped on the way in.
- Code goes into MAP_JIT memory, the only kind a hardened program can write and then run, and
  only with the allow-jit entitlement.
- libGL.dylib exports OpenGL and OSMesa only: a program may have an LLVM of its own.
- Where a program can't have such memory, llvmpipe says so and OpenGL uses softpipe.
"""
import os
import sys

root = sys.argv[1]


def change(path, *pairs):
    path = os.path.join(root, path)
    text = open(path).read()
    if 'Finch:' in text:
        return
    for old, new in pairs:
        if text.count(old) != 1:
            sys.exit(f'mesa-jit: {path}: expected once: {old!r}')
        text = text.replace(old, new)
    open(path, 'w').write(text)


change('src/util/u_pointer.h',
       ('typedef void (*func_pointer)(void);\n', '''typedef void (*func_pointer)(void);

/* Finch: compiled shaders hold plain addresses, arm64e's C signed ones. */
#if defined(__arm64e__)
#include <ptrauth.h>
#define FINCH_SIGN_FUNCTION(p) ptrauth_sign_unauthenticated((p), ptrauth_key_function_pointer, 0)
#define FINCH_STRIP_FUNCTION(p) ptrauth_strip((p), ptrauth_key_function_pointer)
#else
#define FINCH_SIGN_FUNCTION(p) (p)
#define FINCH_STRIP_FUNCTION(p) (p)
#endif
'''),
       ('   pf.p = p;\n   return pf.f;', '   pf.p = p ? FINCH_SIGN_FUNCTION(p) : p;\n   return pf.f;'),
       ('   pf.f = f;\n   return pf.p;', '   pf.f = f;\n   return FINCH_STRIP_FUNCTION(pf.p);'))

change('src/gallium/auxiliary/gallivm/lp_bld_init.c',
       ('   LLVMAddGlobalMapping(gallivm->engine, sym, addr);',
        '   LLVMAddGlobalMapping(gallivm->engine, sym, FINCH_STRIP_FUNCTION(addr)); /* Finch: plain */'))

change('src/gallium/drivers/llvmpipe/lp_texture_handle.c',
       ('   matrix->compile_function = get_sample_function;',
        '   /* Finch: compiled shaders call it */\n'
        '   matrix->compile_function = func_to_pointer((func_pointer)get_sample_function);'))

change('src/gallium/auxiliary/gallivm/lp_bld_misc.cpp',
       ('class LPObjectCache : public llvm::ObjectCache {', '''#if defined(__APPLE__) && defined(__aarch64__)
#include <libkern/OSCacheControl.h>
#include <pthread.h>
#include <sys/mman.h>

/* Finch: code in MAP_JIT memory, which each thread either writes or runs. */
class FinchJITMapper : public llvm::SectionMemoryManager::MemoryMapper {
   public:
      llvm::sys::MemoryBlock
      allocateMappedMemory(llvm::SectionMemoryManager::AllocationPurpose Purpose, size_t NumBytes,
                           const llvm::sys::MemoryBlock *const NearBlock, unsigned Flags,
                           std::error_code &EC) override {
         if (Purpose != llvm::SectionMemoryManager::AllocationPurpose::Code)
            return llvm::sys::Memory::allocateMappedMemory(NumBytes, NearBlock, Flags, EC);
         size_t page = getpagesize(), size = (NumBytes + page - 1) & ~(page - 1);
         void *near = NearBlock && NearBlock->base() ? (char *)NearBlock->base() + NearBlock->allocatedSize() : NULL;
         void *p = mmap(near, size, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
         if (p == MAP_FAILED) {
            EC = std::error_code(errno, std::generic_category());
            return llvm::sys::MemoryBlock();
         }
         EC = std::error_code();
         return llvm::sys::MemoryBlock(p, size);
      }
      std::error_code
      protectMappedMemory(const llvm::sys::MemoryBlock &Block, unsigned Flags) override {
         if (!(Flags & llvm::sys::Memory::MF_EXEC))
            return llvm::sys::Memory::protectMappedMemory(Block, Flags);
         sys_icache_invalidate(Block.base(), Block.allocatedSize());
         return std::error_code();
      }
      std::error_code
      releaseMappedMemory(llvm::sys::MemoryBlock &M) override {
         return llvm::sys::Memory::releaseMappedMemory(M);
      }
};

static FinchJITMapper finch_jit_mapper;

class FinchJITMemoryManager : public llvm::SectionMemoryManager {
   public:
      FinchJITMemoryManager() : llvm::SectionMemoryManager(&finch_jit_mapper) {}
      uint8_t *allocateCodeSection(uintptr_t Size, unsigned Alignment, unsigned SectionID,
                                   llvm::StringRef SectionName) override {
         /* (this thread writes until finalizeMemory) */
         pthread_jit_write_protect_np(0);
         return llvm::SectionMemoryManager::allocateCodeSection(Size, Alignment, SectionID, SectionName);
      }
      bool finalizeMemory(std::string *ErrMsg = nullptr) override {
         bool failed = llvm::SectionMemoryManager::finalizeMemory(ErrMsg);
         pthread_jit_write_protect_np(1);
         return failed;
      }
      /* (nothing is thrown through a shader) */
      void registerEHFrames(uint8_t *Addr, uint64_t LoadAddr, size_t Size) override {}
      void deregisterEHFrames() override {}
};
#endif

class LPObjectCache : public llvm::ObjectCache {'''),
       ('   mm = new llvm::SectionMemoryManager();', '''#if defined(__APPLE__) && defined(__aarch64__)
   mm = new FinchJITMemoryManager();
#else
   mm = new llvm::SectionMemoryManager();
#endif'''))

MAY_MAKE_CODE = '''#if defined(__APPLE__)
#include <pthread.h>
#include <sys/mman.h>
#include <unistd.h>

static bool finch_code_allowed;
static void
finch_try_code(void)
{
   void *code = mmap(NULL, getpagesize(), PROT_READ | PROT_WRITE | PROT_EXEC,
                     MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
   finch_code_allowed = code != MAP_FAILED;
   if (finch_code_allowed)
      munmap(code, getpagesize());
}
static bool
finch_may_make_code(void)
{
   static pthread_once_t once = PTHREAD_ONCE_INIT;
   pthread_once(&once, finch_try_code);
   return finch_code_allowed;
}
#endif
'''

# (vertices are Mesa's draw module's, for selection and feedback, whichever driver there is)
change('src/gallium/auxiliary/draw/draw_context.c',
       ('bool\ndraw_get_option_use_llvm(void)\n{\n#if DRAW_LLVM_AVAILABLE\n',
        MAY_MAKE_CODE + '''/* Finch: a program that may not make code goes without. */
bool
draw_get_option_use_llvm(void)
{
#if DRAW_LLVM_AVAILABLE
#if defined(__APPLE__)
   if (!finch_may_make_code())
      return false;
#endif
'''))

change('src/gallium/drivers/llvmpipe/lp_screen.c',
       ('/**\n * Create a new pipe_screen object', '''''' + MAY_MAKE_CODE + '''/**
 * Create a new pipe_screen object'''),
       ('   struct llvmpipe_screen *screen;\n\n   glsl_type_singleton_init_or_ref();\n', '''   struct llvmpipe_screen *screen;

#if defined(__APPLE__)
   /* Finch: a program that may not make code gets softpipe. */
   if (!finch_may_make_code())
      return NULL;
#endif

   glsl_type_singleton_init_or_ref();
'''))

change('src/gallium/targets/osmesa/meson.build',
       ('osmesa_link_args = []\n',
        "# Finch: LLVM is linked in, and stays inside\n"
        "osmesa_link_args = ['-Wl,-exported_symbol,_gl*', '-Wl,-exported_symbol,_OSMesa*']\n"))
