/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * OpenGL's core profile, as browsers' and games' renderers use it: compiled shaders with
 * uniform blocks, instances, multisampling and its resolve, floating-point and integer
 * targets, transform feedback, tessellation, and errors. Compared with Apple's.
 */
#include <OpenGL/OpenGL.h>
#include <OpenGL/gl3.h>
#include <OpenGL/gl3ext.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>

enum { W = 32, H = 32 };

static GLuint
shader(GLenum kind, const char *body)
{
    const char *parts[] = {"#version 410 core\n", body};
    GLuint s = glCreateShader(kind);
    glShaderSource(s, 2, parts, NULL);
    glCompileShader(s);
    GLint ok = 0;
    glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        char log[500];
        glGetShaderInfoLog(s, sizeof log, NULL, log);
        printf("shader: %s\n", log);
    }
    return s;
}

static GLuint
program(const char *vs, const char *tcs, const char *tes, const char *fs, const char *captured)
{
    GLuint p = glCreateProgram();
    glAttachShader(p, shader(GL_VERTEX_SHADER, vs));
    if (tcs) {
        glAttachShader(p, shader(GL_TESS_CONTROL_SHADER, tcs));
        glAttachShader(p, shader(GL_TESS_EVALUATION_SHADER, tes));
    }
    if (fs)
        glAttachShader(p, shader(GL_FRAGMENT_SHADER, fs));
    if (captured)
        glTransformFeedbackVaryings(p, 1, &captured, GL_INTERLEAVED_ATTRIBS);
    glLinkProgram(p);
    GLint ok = 0;
    glGetProgramiv(p, GL_LINK_STATUS, &ok);
    if (!ok) {
        char log[500];
        glGetProgramInfoLog(p, sizeof log, NULL, log);
        printf("program: %s\n", log);
    }
    return p;
}

static GLuint
target(GLenum format, int samples)
{
    GLuint f, r;
    glGenFramebuffers(1, &f);
    glBindFramebuffer(GL_FRAMEBUFFER, f);
    glGenRenderbuffers(1, &r);
    glBindRenderbuffer(GL_RENDERBUFFER, r);
    glRenderbufferStorageMultisample(GL_RENDERBUFFER, samples, format, W, H);
    GLint got = -1;
    glGetRenderbufferParameteriv(GL_RENDERBUFFER, GL_RENDERBUFFER_SAMPLES, &got);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, r);
    printf("  target %x: %d samples, complete %d, error %x\n", format, got,
        glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE, glGetError());
    return f;
}

/* (gl.h and gl3.h don't go together) */
extern void glGenVertexArraysAPPLE(GLsizei, GLuint *), glDeleteVertexArraysAPPLE(GLsizei, const GLuint *), glBindVertexArrayAPPLE(GLuint);
extern GLboolean glIsVertexArrayAPPLE(GLuint), glIsFenceAPPLE(GLuint), glTestFenceAPPLE(GLuint), glTestObjectAPPLE(GLenum, GLuint);
extern void glGenFencesAPPLE(GLsizei, GLuint *), glDeleteFencesAPPLE(GLsizei, const GLuint *), glSetFenceAPPLE(GLuint), glFinishFenceAPPLE(GLuint);
extern void glFlushRenderAPPLE(void), glFinishRenderAPPLE(void);
#define GL_FENCE_APPLE 0x8A0B

static const char *const flat = "uniform vec4 colour; out vec4 c; void main() { c = colour; }";
static const char *const passing = "layout(location = 0) in vec2 p; void main() { gl_Position = vec4(p, 0, 1); }";

static void
drawing(const char *name)
{
    printf("== %s\n", name);
    CGLPixelFormatAttribute attrs[] = {kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)kCGLOGLPVersion_GL4_Core, 0};
    CGLPixelFormatObj pix = NULL;
    GLint n = 0;
    CGLContextObj context = NULL;
    CGLChoosePixelFormat(attrs, &pix, &n);
    printf("context: %d\n", CGLCreateContext(pix, NULL, &context));
    CGLSetCurrentContext(context);
    GLint major = 0, minor = 0, samples = 0;
    glGetIntegerv(GL_MAJOR_VERSION, &major);
    glGetIntegerv(GL_MINOR_VERSION, &minor);
    glGetIntegerv(GL_MAX_SAMPLES, &samples);
    printf("at least 4.1: %d, at least 4 samples: %d\n", major * 10 + minor >= 41, samples >= 4);

    GLuint vao, buffer;
    glGenVertexArrays(1, &vao);
    glBindVertexArray(vao);
    glGenBuffers(1, &buffer);
    glBindBuffer(GL_ARRAY_BUFFER, buffer);
    glViewport(0, 0, W, H);

    /* the left 40.0% and a bit: pixel 13's samples are half covered */
    printf("multisampling\n");
    const float edge = 13.5f / W * 2 - 1;
    const float quad[] = {-1, -1, edge, -1, -1, 1, edge, 1};
    glBufferData(GL_ARRAY_BUFFER, sizeof quad, quad, GL_STATIC_DRAW);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, NULL);
    GLuint many = target(GL_RGBA8, 4), one = target(GL_RGBA8, 0);
    GLuint p = program(passing, NULL, NULL, flat, NULL);
    glUseProgram(p);
    glUniform4f(glGetUniformLocation(p, "colour"), 1, 0.5f, 0, 1);
    glBindFramebuffer(GL_FRAMEBUFFER, many);
    glClearColor(0, 0, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    glBindFramebuffer(GL_READ_FRAMEBUFFER, many);
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, one);
    glBlitFramebuffer(0, 0, W, H, 0, 0, W, H, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    glBindFramebuffer(GL_FRAMEBUFFER, one);
    for (int x = 11; x < 16; x++) {
        unsigned char c[4];
        glReadPixels(x, 9, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, c);
        printf("  %d: %d %d %d\n", x, (c[0] + 8) / 16, (c[1] + 8) / 16, c[2]);
    }

    printf("a uniform block and instances, into floats\n");
    GLuint floats = target(GL_RGBA32F, 0);
    p = program("layout(std140) uniform Places { vec4 place[4]; }; flat out int which;\n"
                "void main() { which = gl_InstanceID; vec2 c = vec2(gl_VertexID & 1, gl_VertexID >> 1);\n"
                "  gl_Position = vec4(place[gl_InstanceID].xy + c * place[gl_InstanceID].zw, 0, 1); }",
        NULL, NULL, "flat in int which; out vec4 c; void main() { c = vec4(which * 1000.25, gl_FragCoord.xy, sqrt(float(which))); }", NULL);
    glUseProgram(p);
    const float places[4][4] = {{-1, -1, 1, 1}, {0, -1, 1, 1}, {-1, 0, 1, 1}, {0, 0, 1, 1}};
    GLuint block;
    glGenBuffers(1, &block);
    glBindBufferBase(GL_UNIFORM_BUFFER, 2, block);
    glBufferData(GL_UNIFORM_BUFFER, sizeof places, places, GL_STATIC_DRAW);
    glUniformBlockBinding(p, glGetUniformBlockIndex(p, "Places"), 2);
    glDrawArraysInstanced(GL_TRIANGLE_STRIP, 0, 4, 4);
    for (int i = 0; i < 4; i++) {
        float c[4];
        glReadPixels(5 + 16 * (i & 1), 7 + 16 * (i >> 1), 1, 1, GL_RGBA, GL_FLOAT, c);
        printf("  %.2f %.1f %.1f %.4f\n", c[0], c[1], c[2], c[3]);
    }
    glBindFramebuffer(GL_FRAMEBUFFER, floats);

    printf("integers\n");
    target(GL_RGBA32UI, 0);
    p = program(passing, NULL, NULL,
        "out uvec4 c; void main() { uint x = uint(gl_FragCoord.x); c = uvec4(x * 0x01010101u, bitfieldReverse(x), bitCount(x), findMSB(x)); }", NULL);
    glUseProgram(p);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    GLuint u[4];
    glReadPixels(11, 3, 1, 1, GL_RGBA_INTEGER, GL_UNSIGNED_INT, u);
    printf("  %x %x %u %u\n", u[0], u[1], u[2], u[3]);

    printf("transform feedback\n");
    p = program("layout(location = 0) in vec2 p; out vec3 made; void main() { made = vec3(p.yx * 3, gl_VertexID); gl_Position = vec4(p, 0, 1); }",
        NULL, NULL, flat, "made");
    glUseProgram(p);
    GLuint out, query, written = 0;
    glGenBuffers(1, &out);
    glBindBufferBase(GL_TRANSFORM_FEEDBACK_BUFFER, 0, out);
    glBufferData(GL_TRANSFORM_FEEDBACK_BUFFER, 4 * 12, NULL, GL_DYNAMIC_READ);
    glGenQueries(1, &query);
    glEnable(GL_RASTERIZER_DISCARD);
    glBeginQuery(GL_TRANSFORM_FEEDBACK_PRIMITIVES_WRITTEN, query);
    glBeginTransformFeedback(GL_POINTS);
    glDrawArrays(GL_POINTS, 0, 4);
    glEndTransformFeedback();
    glEndQuery(GL_TRANSFORM_FEEDBACK_PRIMITIVES_WRITTEN);
    glDisable(GL_RASTERIZER_DISCARD);
    glGetQueryObjectuiv(query, GL_QUERY_RESULT, &written);
    const float *made = glMapBufferRange(GL_TRANSFORM_FEEDBACK_BUFFER, 0, 48, GL_MAP_READ_BIT);
    printf("  %u written:", written);
    for (int i = 0; made && i < 12; i++)
        printf(" %.3f", made[i]);
    printf("\n");
    glUnmapBuffer(GL_TRANSFORM_FEEDBACK_BUFFER);

    printf("tessellation\n");
    target(GL_RGBA8, 0);
    glClear(GL_COLOR_BUFFER_BIT);
    p = program(passing,
        "layout(vertices = 4) out; void main() { gl_out[gl_InvocationID].gl_Position = gl_in[gl_InvocationID].gl_Position;\n"
        " gl_TessLevelOuter[0] = gl_TessLevelOuter[1] = gl_TessLevelOuter[2] = gl_TessLevelOuter[3] = 4; gl_TessLevelInner[0] = gl_TessLevelInner[1] = 4; }",
        "layout(quads, equal_spacing) in; out vec2 at; void main() { at = gl_TessCoord.xy;\n"
        " gl_Position = mix(mix(gl_in[0].gl_Position, gl_in[1].gl_Position, at.x), mix(gl_in[2].gl_Position, gl_in[3].gl_Position, at.x), at.y); }",
        "in vec2 at; out vec4 c; void main() { c = vec4(at, 1, 1); }", NULL);
    glUseProgram(p);
    glPatchParameteri(GL_PATCH_VERTICES, 4);
    glDrawArrays(GL_PATCHES, 0, 4);
    unsigned char c[4];
    glReadPixels(6, 24, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, c);
    printf("  %d %d %d\n", (c[0] + 8) / 16, (c[1] + 8) / 16, c[2]);

    printf("samples each format can have\n ");
    const GLenum formats[] = {GL_R8, GL_RGB8, GL_RGBA8, GL_SRGB8_ALPHA8, GL_RGB10_A2, GL_RGBA16F, GL_DEPTH_COMPONENT24, GL_DEPTH24_STENCIL8, GL_DEPTH32F_STENCIL8};
    for (int i = 0; i < 9; i++) {
        GLint most = 0;
        glGetInternalformativ(GL_RENDERBUFFER, formats[i], GL_SAMPLES, 1, &most);
        printf(" %d", most >= 4);
    }
    printf("\n");
    printf("errors: %x", glGetError());
    glEnable(0x1234);
    printf(" %x", glGetError());
    glDrawArrays(GL_TRIANGLES, 0, -1);
    printf(" %x\n", glGetError());
    CGLSetCurrentContext(NULL);
    CGLDestroyContext(context);
    CGLDestroyPixelFormat(pix);
}

/* What only the older profile has: Apple's vertex arrays, fences and markers. */
static void
older(void)
{
    printf("== the 2.1 profile\n");
    CGLPixelFormatAttribute attrs[] = {kCGLPFAColorSize, 24, 0};
    CGLPixelFormatObj pix = NULL;
    GLint n = 0;
    CGLContextObj context = NULL;
    CGLChoosePixelFormat(attrs, &pix, &n);
    CGLCreateContext(pix, NULL, &context);
    CGLSetCurrentContext(context);
    GLuint a[2] = {0}, f[2] = {0};
    glGenVertexArraysAPPLE(2, a);
    printf("arrays: made %d, distinct %d, is one %d", a[0] && a[1], a[0] != a[1], glIsVertexArrayAPPLE(a[0]));
    glBindVertexArrayAPPLE(a[0]);
    printf(" bound %d", glIsVertexArrayAPPLE(a[0]));
    glDeleteVertexArraysAPPLE(2, a);
    printf(" deleted %d\n", glIsVertexArrayAPPLE(a[0]));
    glGenFencesAPPLE(2, f);
    printf("fences: made %d, distinct %d, is one %d", f[0] && f[1], f[0] != f[1], glIsFenceAPPLE(f[0]));
    glSetFenceAPPLE(f[0]);
    printf(" set %d", glIsFenceAPPLE(f[0]));
    glFinishFenceAPPLE(f[0]);
    printf(" passed %d %d", glTestFenceAPPLE(f[0]), glTestObjectAPPLE(GL_FENCE_APPLE, f[0]));
    glDeleteFencesAPPLE(2, f);
    printf(" deleted %d, error %x\n", glIsFenceAPPLE(f[0]), glGetError());
    glPushGroupMarkerEXT(0, "group");
    glInsertEventMarkerEXT(5, "event");
    glPopGroupMarkerEXT();
    glFlushRenderAPPLE();
    glFinishRenderAPPLE();
    printf("markers and flushes: error %x\n", glGetError());
    CGLSetCurrentContext(NULL);
    CGLDestroyContext(context);
    CGLDestroyPixelFormat(pix);
}

static void *
elsewhere(void *name)
{
    drawing(name);
    return NULL;
}

int
main(void)
{
    drawing("the main thread");
    pthread_t t;
    pthread_create(&t, NULL, elsewhere, "another thread");
    pthread_join(t, NULL);
    older();
}
