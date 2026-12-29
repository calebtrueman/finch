/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Libraries from Metal's source, on the software device: a service of the framework's compiles it
 * (Compiler/, docs/design/METAL.md), as on macOS, so that what goes wrong in there ends the
 * service and not the app.
 */
#import "MTLSoft.h"
#import "Compiler/wire.h"
#include <crt_externs.h>
#include <pthread.h>
#include <spawn.h>
#include <sys/socket.h>
#include <unistd.h>
#include <xpc/xpc.h>

static void
put(NSMutableData *to, const char *name, NSData *value)
{
    uint32_t n = (uint32_t)strlen(name), v = (uint32_t)value.length;
    [to appendBytes:&n length:4], [to appendBytes:name length:n];
    [to appendBytes:&v length:4], [to appendData:value];
}
static void
put_text(NSMutableData *to, const char *name, NSString *value)
{
    put(to, name, [value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES]);
}
static NSData *
get(NSData *from, const char *name)
{
    const uint8_t *p = from.bytes, *end = p + from.length;
    for (uint32_t length[2]; end - p >= 4;) {
        const uint8_t *part[2];
        for (int i = 0; i < 2; i++) {
            if (end - p < 4)
                return nil;
            memcpy(&length[i], p, 4), p += 4;
            if (length[i] > (size_t)(end - p))
                return nil;
            part[i] = p, p += length[i];
        }
        if (length[0] == strlen(name) && !memcmp(part[0], name, length[0]))
            return [NSData dataWithBytes:part[1] length:length[1]];
    }
    return nil;
}

/* A compiler that a test on another system names by its path, as launchd there knows of another
   one. (Without a slash it's the name of a service in the test's own bundle.) */
static NSData *
ask_child(const char *path, NSData *request)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    static int child = -1;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.apple.Metal.compiler", NULL); });
    __block NSMutableData *reply = nil;
    dispatch_sync(queue, ^{
      for (int tries = 0; tries < 2 && !reply; tries++) {
          if (child < 0) {
              int ends[2], on = 1;
              if (socketpair(AF_UNIX, SOCK_STREAM, 0, ends))
                  return;
              setsockopt(ends[0], SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
              posix_spawn_file_actions_t files;
              posix_spawnattr_t attributes;
              pid_t pid;
              posix_spawn_file_actions_init(&files), posix_spawnattr_init(&attributes);
              posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT);
              posix_spawn_file_actions_adddup2(&files, ends[1], 0), posix_spawn_file_actions_adddup2(&files, ends[1], 1);
              posix_spawn_file_actions_addinherit_np(&files, 2);
              int failed = posix_spawn(&pid, path, &files, &attributes, (char *const[]){(char *)path, "--pipe", NULL}, *_NSGetEnviron());
              posix_spawn_file_actions_destroy(&files), posix_spawnattr_destroy(&attributes);
              close(ends[1]);
              if (failed) {
                  close(ends[0]);
                  return;
              }
              child = ends[0];
          }
          uint32_t length = (uint32_t)request.length;
          NSMutableData *whole = [NSMutableData dataWithBytes:&length length:4];
          [whole appendData:request];
          BOOL ok = YES;
          for (size_t at = 0; ok && at < whole.length;) {
              ssize_t n = write(child, (const char *)whole.bytes + at, whole.length - at);
              ok = n > 0, at += ok ? (size_t)n : 0;
          }
          NSMutableData *in = [NSMutableData dataWithLength:4];
          for (int part = 0; ok && part < 2; part++) {
              for (size_t at = 0; ok && at < in.length;) {
                  ssize_t n = read(child, (char *)in.mutableBytes + at, in.length - at);
                  ok = n > 0, at += ok ? (size_t)n : 0;
              }
              if (ok && !part)
                  memcpy(&length, in.bytes, 4), in = [NSMutableData dataWithLength:length];
          }
          if (ok)
              reply = in;
          else
              close(child), child = -1;
      }
    });
    return reply;
}

/* One message to the service and what it answers: nil, and what went wrong instead. */
static NSData *
send_one(xpc_connection_t service, NSData *request, xpc_object_t *wrong)
{
    xpc_object_t message = xpc_dictionary_create(NULL, NULL, 0);
    if (request)
        xpc_dictionary_set_data(message, FINCH_METAL_REQUEST, request.bytes, request.length);
    xpc_object_t reply = xpc_connection_send_message_with_reply_sync(service, message);
    *wrong = xpc_get_type(reply) == XPC_TYPE_DICTIONARY ? nil : reply;
    size_t length = 0;
    const void *data = *wrong ? NULL : xpc_dictionary_get_data(reply, FINCH_METAL_REPLY, &length);
    return data ? [NSData dataWithBytes:data length:length] : nil;
}

/* What the service answers, or nil when it isn't there or this program ends it. One process compiles all
   that this app asks for, so when it ends, it isn't known by whose program: some were with it, and some
   were sent to it when it was already dying. Each of them is sent once more, alone and to a process that
   answered before, and what ends that one too was at fault itself. */
static NSData *
ask(NSData *request)
{
    const char *path = issetugid() ? NULL : getenv("FINCH_METAL_COMPILER");
    if (path && strchr(path, '/'))
        return ask_child(path, request);
    static xpc_connection_t service;
    static dispatch_once_t once;
    static pthread_rwlock_t together = PTHREAD_RWLOCK_INITIALIZER;
    dispatch_once(&once, ^{
      service = xpc_connection_create(path ? path : FINCH_METAL_COMPILER_SERVICE, NULL);
      xpc_connection_set_event_handler(service, ^(xpc_object_t event) { (void)event; });
      xpc_connection_resume(service);
    });
    xpc_object_t wrong;
    pthread_rwlock_rdlock(&together);
    NSData *reply = send_one(service, request, &wrong);
    pthread_rwlock_unlock(&together);
    if (wrong != XPC_ERROR_CONNECTION_INTERRUPTED)
        return reply;
    pthread_rwlock_wrlock(&together);
    /* (A message without a request is answered with nothing. It may meet the dying process as well.) */
    for (int tries = 0; tries < 100; tries++) {
        send_one(service, nil, &wrong);
        if (wrong != XPC_ERROR_CONNECTION_INTERRUPTED)
            break;
        usleep(20000);
    }
    reply = wrong ? nil : send_one(service, request, &wrong);
    pthread_rwlock_unlock(&together);
    return reply;
}

@implementation FinchMTLDevice (Source)
- (id<MTLLibrary>)newLibraryWithSource:(NSString *)source options:(MTLCompileOptions *)options error:(NSError **)error
{
    if (error)
        *error = nil;
    if (!source) {
        fprintf(stderr, "newLibraryWithSource:%d: failed assertion `source must not be nil.'\n", __LINE__);
        abort();
    }
    if (options.libraryType == MTLLibraryTypeDynamic) {
        if (!options.installName.length) {
            if (error)
                *error = FinchMTLError(MTLLibraryErrorDomain, MTLLibraryErrorUnsupported, @"options.installName cannot be nil or empty when options.libraryType is MTLLibraryTypeDynamic.");
            return nil;
        }
    }
    NSMutableData *request = [NSMutableData data];
    put_text(request, "source", source);
    if (options) {
        put_text(request, "language", [NSString stringWithFormat:@"%lu", (unsigned long)options.languageVersion]);
        put_text(request, "math", [NSString stringWithFormat:@"%ld", (long)options.mathMode]);
        put_text(request, "functions", [NSString stringWithFormat:@"%ld", (long)options.mathFloatingPointFunctions]);
        NSDictionary *macros = options.preprocessorMacros;
        for (NSString *name in [macros.allKeys sortedArrayUsingSelector:@selector(compare:)])
            put_text(request, "macro", [NSString stringWithFormat:@"%@=%@", name, macros[name]]);
        if (options.libraryType == MTLLibraryTypeDynamic)
            put_text(request, "dynamic", @"");
        if (options.installName)
            put_text(request, "installs", options.installName);
        for (FinchMTLDynamicLibrary *l in options.libraries) {
            put_text(request, "uses", l.installName);
            const char *name;
            for (FinchMTLModule *m in l.library.modules)
                for (unsigned i = 0; (name = soft_module_exported(m->_module, i)); i++)
                    put_text(request, "symbol", @(name));
        }
    }
    NSData *reply = ask(request), *library = reply ? get(reply, "library") : nil, *messages = reply ? get(reply, "messages") : nil;
    if (!library) {
        NSString *what = messages.length ? [[NSString alloc] initWithData:messages encoding:NSUTF8StringEncoding] : nil;
        if (error)
            *error = FinchMTLError(MTLLibraryErrorDomain, messages.length ? MTLLibraryErrorCompileFailure : MTLLibraryErrorInternal,
                                   what ?: @"The compiler couldn't be reached, or ended before it was done.");
        return nil;
    }
    return [[FinchMTLLibrary alloc] initWithData:library url:nil error:error];
}
- (void)newLibraryWithSource:(NSString *)source options:(MTLCompileOptions *)options completionHandler:(MTLNewLibraryCompletionHandler)handler
{
    source = [source copy], options = [options copy];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
      NSError *error = nil;
      id<MTLLibrary> l = [self newLibraryWithSource:source options:options error:&error];
      handler(l, error);
    });
}
@end
