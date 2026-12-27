/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * A private finch-audiod for a test: started under a name of its own and writing what it plays
 * to a file, so nothing is heard. audio_server_start must come before anything audio, and ends
 * the program unless CoreAudio is Finch's: macOS's audio server is never asked anything.
 */
#include <CoreAudio/AudioHardware.h>
#include <dlfcn.h>
#include <math.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;
static pid_t audio_server;
static char audio_file[1024], audio_service[64];

static inline void
audio_server_stop(void)
{
    if (audio_server > 0) {
        kill(audio_server, SIGTERM);
        waitpid(audio_server, NULL, 0);
        audio_server = 0;
    }
}

static inline void
audio_server_end(void)
{
    audio_server_stop();
    unlink(audio_file);
}

static inline void
audio_server_launch(void)
{
    const char *path = getenv("FINCH_AUDIOD");
    if (!path)
        path = "/usr/libexec/finch-audiod";
    char *args[] = {(char *)path, "--service", audio_service, "--record", audio_file, NULL};
    int error = posix_spawn(&audio_server, path, NULL, NULL, args, environ);
    if (error) {
        printf("no audio server: %s\n", strerror(error));
        exit(1);
    }
}

static inline void
audio_server_start(void)
{
    Dl_info i = {0};
    dladdr((void *)AudioObjectGetPropertyData, &i);
    if ((!i.dli_fname || !strstr(i.dli_fname, "build/root/")) &&
        access("/System/Library/Finch/LaunchDaemons/com.apple.audio.coreaudiod.plist", F_OK)) {
        printf("CoreAudio isn't Finch's: not run\n");
        exit(1);
    }
    const char *tmp = getenv("TMPDIR");
    snprintf(audio_service, sizeof audio_service, "org.finch.test.audio.%d", getpid());
    snprintf(audio_file, sizeof audio_file, "%s/finch-audio-%d.wav", tmp ? tmp : "/tmp", getpid());
    setenv("FINCH_AUDIO_SERVICE", audio_service, 1);
    atexit(audio_server_end);
    audio_server_launch();
    /* (until it has registered its name) */
    extern kern_return_t bootstrap_look_up(mach_port_t, const char *, mach_port_t *);
    mach_port_t port = MACH_PORT_NULL;
    for (int n = 0; n < 500 && bootstrap_look_up(bootstrap_port, audio_service, &port); n++)
        usleep(10000);
    mach_port_deallocate(mach_task_self(), port);
}

/* Waits until the file of a device that has stopped is written: it's behind the device. */
static inline void
audio_settle(void)
{
    long last = -1;
    for (int n = 0, same = 0; n < 100 && same < 5; n++) {
        FILE *f = fopen(audio_file, "rb");
        long size = f && !fseek(f, 0, SEEK_END) ? ftell(f) : 0;
        if (f)
            fclose(f);
        same = size == last ? same + 1 : 0;
        last = size;
        usleep(50000);
    }
}

/* What has been played: interleaved stereo floats, the caller's to free. */
static inline float *
audio_played(size_t *frames, double *rate)
{
    *frames = 0;
    FILE *f = fopen(audio_file, "rb");
    if (!f)
        return NULL;
    fseek(f, 0, SEEK_END);
    long size = ftell(f) - 44;
    unsigned char h[44];
    rewind(f);
    if (size <= 0 || fread(h, 1, 44, f) != 44) {
        fclose(f);
        return NULL;
    }
    unsigned r;
    memcpy(&r, h + 24, 4);
    if (rate)
        *rate = r;
    float *p = malloc((size_t)size);
    *frames = fread(p, 8, (size_t)size / 8, f);
    fclose(f);
    return p;
}

/* The amplitude of a frequency in a channel of frames of interleaved sound. */
static inline double
tone(const float *p, size_t frames, int channels, int channel, double frequency, double rate)
{
    double c = 0, s = 0, w = 0;
    for (size_t i = 0; i < frames; i++) {
        double window = 0.5 - 0.5 * cos(2 * M_PI * (double)i / (double)frames), a = 2 * M_PI * frequency * (double)i / rate;
        c += p[i * channels + channel] * cos(a) * window;
        s += p[i * channels + channel] * sin(a) * window;
        w += window;
    }
    return frames ? 2 * sqrt(c * c + s * s) / w : 0;
}

/* The first and one past the last frame that isn't silent. */
static inline void
sounding(const float *p, size_t frames, int channels, size_t *from, size_t *to)
{
    *from = *to = 0;
    for (size_t i = 0; i < frames; i++)
        for (int c = 0; c < channels; c++)
            if (fabsf(p[i * channels + c]) > 1e-5f) {
                if (!*to)
                    *from = i;
                *to = i + 1;
            }
}

/* The longest silence inside the sound, in frames: 0 or 1 where nothing was lost. */
static inline size_t
longest_gap(const float *p, size_t from, size_t to, int channels)
{
    size_t longest = 0, now = 0;
    for (size_t i = from; i < to; i++) {
        bool silent = true;
        for (int c = 0; c < channels; c++)
            silent &= fabsf(p[i * channels + c]) < 1e-7f;
        now = silent ? now + 1 : 0;
        longest = now > longest ? now : longest;
    }
    return longest;
}
