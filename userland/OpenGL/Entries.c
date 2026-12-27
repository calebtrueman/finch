/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Libraries/libGL.dylib: Mesa's library (libGLMesa.dylib) and the OpenGL functions that
 * macOS's exports and Mesa's doesn't by name. Programs look them up here as well as in the
 * framework, ANGLE among them.
 *
 * First those Mesa has but gives out only through OSMesaGetProcAddress: each is a jump
 * through a (signed) pointer that is looked up when the library loads. Then Apple's own
 * extensions, over what does the same in Mesa: vertex array objects, fences, markers for
 * debuggers, and the hints about ranges of the program's memory, which a renderer that
 * reads that memory directly needs none of.
 */
#include <OpenGL/OpenGL.h>
#include <OpenGL/gl.h>
#include <OpenGL/glext.h>
#include <pthread.h>
#include <ptrauth.h>
#include <stdbool.h>
#include <stdlib.h>

/* What only CGL knows, which is over this library; it says so as it loads (CGL.c). */
__attribute__((visibility("default"))) struct {
    CGLShareGroupObj (*share_group)(void);
    void (*swap)(void);
} finch_gl_cgl;

typedef void (*Function)(void);
extern Function OSMesaGetProcAddress(const char *name);

/* (x16 and x17 are free between a caller and what it calls) */
#define ENTRY(name) \
    __attribute__((used, visibility("hidden"))) Function finch_entry_##name __asm__("_finch_entry_" #name); \
    __asm__(".text\n.p2align 2\n.globl _" #name "\n_" #name ":\n" \
            "  adrp x16, _finch_entry_" #name "@PAGE\n" \
            "  ldr x16, [x16, _finch_entry_" #name "@PAGEOFF]\n" \
            "  braaz x16\n");

#define ENTRIES(X) \
    X(glActiveStencilFaceEXT) \
    X(glBeginTransformFeedbackEXT) \
    X(glBindBufferBaseEXT) \
    X(glBindBufferOffsetEXT) \
    X(glBindBufferRangeEXT) \
    X(glBlendEquationSeparateATI) \
    X(glBlendEquationSeparateEXT) \
    X(glBlitFramebufferEXT) \
    X(glBufferParameteriAPPLE) \
    X(glColorSubTableEXT) \
    X(glCompileShaderIncludeARB) \
    X(glDeleteNamedStringARB) \
    X(glDepthBoundsEXT) \
    X(glEndTransformFeedbackEXT) \
    X(glFlushMappedBufferRangeAPPLE) \
    X(glFramebufferTextureEXT) \
    X(glGetActiveSubroutineName) \
    X(glGetActiveSubroutineUniformiv) \
    X(glGetActiveSubroutineUniformName) \
    X(glGetInternalformativ) \
    X(glGetNamedStringARB) \
    X(glGetNamedStringivARB) \
    X(glGetObjectParameterivAPPLE) \
    X(glGetProgramStageiv) \
    X(glGetQueryObjecti64v) \
    X(glGetQueryObjecti64vEXT) \
    X(glGetQueryObjectui64v) \
    X(glGetQueryObjectui64vEXT) \
    X(glGetSubroutineIndex) \
    X(glGetSubroutineUniformLocation) \
    X(glGetTransformFeedbackVaryingEXT) \
    X(glGetUniformdv) \
    X(glGetUniformSubroutineuiv) \
    X(glGetVertexAttribLdv) \
    X(glIsNamedStringARB) \
    X(glNamedStringARB) \
    X(glObjectPurgeableAPPLE) \
    X(glObjectUnpurgeableAPPLE) \
    X(glPatchParameterfv) \
    X(glPointParameteriNV) \
    X(glPointParameterivNV) \
    X(glProgramEnvParameters4fvEXT) \
    X(glProgramLocalParameters4fvEXT) \
    X(glProgramParameteriEXT) \
    X(glProgramUniform1d) \
    X(glProgramUniform1dv) \
    X(glProgramUniform2d) \
    X(glProgramUniform2dv) \
    X(glProgramUniform3d) \
    X(glProgramUniform3dv) \
    X(glProgramUniform4d) \
    X(glProgramUniform4dv) \
    X(glProgramUniformMatrix2dv) \
    X(glProgramUniformMatrix2x3dv) \
    X(glProgramUniformMatrix2x4dv) \
    X(glProgramUniformMatrix3dv) \
    X(glProgramUniformMatrix3x2dv) \
    X(glProgramUniformMatrix3x4dv) \
    X(glProgramUniformMatrix4dv) \
    X(glProgramUniformMatrix4x2dv) \
    X(glProgramUniformMatrix4x3dv) \
    X(glQueryCounter) \
    X(glStencilFuncSeparateATI) \
    X(glStencilOpSeparateATI) \
    X(glTransformFeedbackVaryingsEXT) \
    X(glUniform1d) \
    X(glUniform1dv) \
    X(glUniform2d) \
    X(glUniform2dv) \
    X(glUniform3d) \
    X(glUniform3dv) \
    X(glUniform4d) \
    X(glUniform4dv) \
    X(glUniformMatrix2dv) \
    X(glUniformMatrix2x3dv) \
    X(glUniformMatrix2x4dv) \
    X(glUniformMatrix3dv) \
    X(glUniformMatrix3x2dv) \
    X(glUniformMatrix3x4dv) \
    X(glUniformMatrix4dv) \
    X(glUniformMatrix4x2dv) \
    X(glUniformMatrix4x3dv) \
    X(glUniformSubroutinesuiv) \
    X(glVertexAttribL1d) \
    X(glVertexAttribL1dv) \
    X(glVertexAttribL2d) \
    X(glVertexAttribL2dv) \
    X(glVertexAttribL3d) \
    X(glVertexAttribL3dv) \
    X(glVertexAttribL4d) \
    X(glVertexAttribL4dv) \
    X(glVertexAttribLPointer) \

ENTRIES(ENTRY)

static void
absent(void)
{
}

__attribute__((constructor)) static void
look_up(void)
{
#define LOOK_UP(name) \
    finch_entry_##name = OSMesaGetProcAddress(#name) ?: absent;
    ENTRIES(LOOK_UP)
}

/* MARK: - APPLE_vertex_array_object */

extern void glBindVertexArray(GLuint array);
extern void glDeleteVertexArrays(GLsizei n, const GLuint *arrays);
extern void glGenVertexArrays(GLsizei n, GLuint *arrays);
extern GLboolean glIsVertexArray(GLuint array);

void glBindVertexArrayAPPLE(GLuint array) { glBindVertexArray(array); }
void glDeleteVertexArraysAPPLE(GLsizei n, const GLuint *arrays) { glDeleteVertexArrays(n, arrays); }
void glGenVertexArraysAPPLE(GLsizei n, GLuint *arrays) { glGenVertexArrays(n, arrays); }
GLboolean glIsVertexArrayAPPLE(GLuint array) { return glIsVertexArray(array); }

/* MARK: - APPLE_fence: names for what ARB_sync has objects for */

typedef struct Fence {
    struct Fence *next;
    CGLShareGroupObj group;
    GLuint name;
    bool set;
    GLsync sync; /* NULL once passed */
} Fence;

static pthread_mutex_t fences_lock = PTHREAD_MUTEX_INITIALIZER;
static Fence *fences;

static CGLShareGroupObj
share_group(void)
{
    return finch_gl_cgl.share_group ? finch_gl_cgl.share_group() : NULL;
}

static Fence *
find_fence(GLuint name)
{
    CGLShareGroupObj group = share_group();
    for (Fence *f = fences; f; f = f->next)
        if (f->name == name && f->group == group)
            return f;
    return NULL;
}

static Fence *
add_fence(GLuint name)
{
    Fence *f = calloc(1, sizeof *f);
    if (!f)
        abort();
    *f = (Fence){fences, share_group(), name, false, NULL};
    return fences = f;
}

static void
remove_fence(GLuint name)
{
    Fence *f = name ? find_fence(name) : NULL;
    if (!f)
        return;
    for (Fence **p = &fences; *p; p = &(*p)->next)
        if (*p == f) {
            *p = f->next;
            break;
        }
    if (f->sync)
        glDeleteSync(f->sync);
    free(f);
}

void
glGenFencesAPPLE(GLsizei n, GLuint *names)
{
    pthread_mutex_lock(&fences_lock);
    GLuint name = 1;
    for (GLsizei i = 0; i < n; i++) {
        while (find_fence(name))
            name++;
        add_fence(name);
        names[i] = name;
    }
    pthread_mutex_unlock(&fences_lock);
}

void
glDeleteFencesAPPLE(GLsizei n, const GLuint *names)
{
    pthread_mutex_lock(&fences_lock);
    for (GLsizei i = 0; i < n; i++)
        remove_fence(names[i]);
    pthread_mutex_unlock(&fences_lock);
}

void
glSetFenceAPPLE(GLuint name)
{
    pthread_mutex_lock(&fences_lock);
    Fence *f = name ? find_fence(name) ?: add_fence(name) : NULL;
    if (f) {
        if (f->sync)
            glDeleteSync(f->sync);
        f->sync = glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0);
        f->set = true;
    }
    pthread_mutex_unlock(&fences_lock);
}

GLboolean
glIsFenceAPPLE(GLuint name)
{
    pthread_mutex_lock(&fences_lock);
    Fence *f = name ? find_fence(name) : NULL;
    bool is = f && f->set;
    pthread_mutex_unlock(&fences_lock);
    return is;
}

static GLboolean
passed(GLuint name, GLuint64 wait)
{
    pthread_mutex_lock(&fences_lock);
    Fence *f = name ? find_fence(name) : NULL;
    if (f && f->sync) {
        GLenum said = glClientWaitSync(f->sync, GL_SYNC_FLUSH_COMMANDS_BIT, wait);
        if (said != GL_TIMEOUT_EXPIRED) {
            glDeleteSync(f->sync);
            f->sync = NULL;
        }
    }
    bool has = !f || !f->sync;
    pthread_mutex_unlock(&fences_lock);
    return has;
}

GLboolean glTestFenceAPPLE(GLuint name) { return passed(name, 0); }

void
glFinishFenceAPPLE(GLuint name)
{
    while (!passed(name, 1000000000))
        ;
}

/* (whether an object is still in use: what was asked of it is done when everything is) */
GLboolean
glTestObjectAPPLE(GLenum kind, GLuint name)
{
    if (kind == GL_FENCE_APPLE)
        return glTestFenceAPPLE(name);
    glFinish();
    return GL_TRUE;
}

void
glFinishObjectAPPLE(GLenum kind, GLuint name)
{
    if (kind == GL_FENCE_APPLE)
        glFinishFenceAPPLE(name);
    else
        glFinish();
}

/* MARK: - APPLE_flush_render */

void glFlushRenderAPPLE(void) { glFlush(); }
void glFinishRenderAPPLE(void) { glFinish(); }
void
glSwapAPPLE(void)
{
    if (finch_gl_cgl.swap)
        finch_gl_cgl.swap();
}

/* MARK: - EXT_debug_marker, over KHR_debug */

extern void glPushDebugGroup(GLenum source, GLuint id, GLsizei length, const GLchar *message);
extern void glPopDebugGroup(void);
extern void glDebugMessageInsert(GLenum source, GLenum type, GLuint id, GLenum severity, GLsizei length, const GLchar *text);
enum { DEBUG_SOURCE_APPLICATION = 0x824A, DEBUG_TYPE_MARKER = 0x8268, DEBUG_SEVERITY_NOTIFICATION = 0x826B };

/* (a length of 0 means the text ends with a 0) */
void glPushGroupMarkerEXT(GLsizei length, const GLchar *marker)
{
    glPushDebugGroup(DEBUG_SOURCE_APPLICATION, 0, length > 0 ? length : -1, marker ?: "");
}
void glPopGroupMarkerEXT(void) { glPopDebugGroup(); }
void glInsertEventMarkerEXT(GLsizei length, const GLchar *marker)
{
    glDebugMessageInsert(DEBUG_SOURCE_APPLICATION, DEBUG_TYPE_MARKER, 0, DEBUG_SEVERITY_NOTIFICATION, length > 0 ? length : -1, marker ?: "");
}

/* MARK: - APPLE_vertex_array_range, APPLE_texture_range: hints about where data lies */

void glVertexArrayRangeAPPLE(GLsizei length, const GLvoid *pointer) {}
void glFlushVertexArrayRangeAPPLE(GLsizei length, const GLvoid *pointer) {}
void glVertexArrayParameteriAPPLE(GLenum name, GLint value) {}
void glTextureRangeAPPLE(GLenum target, GLsizei length, const GLvoid *pointer) {}
