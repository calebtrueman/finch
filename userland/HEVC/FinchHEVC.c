/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * libfinch_hevc: FinchHEVC.h over libhevc. This part reads the hvcC record and
 * each sequence parameter set itself, so that sizes are known and bounded
 * before libhevc sees them, hands it only the NAL units it needs, and turns
 * its many error reports into one answer: a whole picture, or none.
 */
#include "FinchHEVC.h"
#include "ihevc_typedefs.h"
#include "iv.h"
#include "ivd.h"
#include "ihevcd_cxa.h"
#include <limits.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

/* The most luma samples a picture has at the highest level (6.2), and bytes in all the pictures a stream may keep. */
#define MAX_SAMPLES 35651584u
#define MAX_KEPT (1u << 30)

enum { kVPS = 32, kSPS = 33, kPPS = 34 };

typedef struct {
    uint32_t w, h;       /* coded */
    uint32_t pw, ph;     /* cropped */
    int chroma, depth;
    int kept;            /* pictures the stream may refer to */
} Sequence;

struct FinchHEVCDecoder {
    iv_obj_t *codec;
    int length_size;
    Sequence seq;
    bool stills;
    bool broken;                /* a picture was damaged: nothing more until one that needs no other */
    bool started;               /* the parameter sets have been sent */
    uint8_t *sets;              /* those of the record, with start codes */
    size_t sets_size;
    uint8_t *stream;            /* the picture being decoded, with start codes */
    size_t stream_size, stream_room;
    uint8_t *planes;
    size_t plane_size[3];
    int matrix, full_range;
};

/* ---- bits ------------------------------------------------------------------------ */

typedef struct {
    const uint8_t *p;
    size_t n, bit;
    bool ok;
} Bits;

static uint32_t
bits(Bits *b, int n)
{
    uint32_t v = 0;
    for (; n > 0; n--) {
        if (b->bit >= b->n * 8) {
            b->ok = false;
            return 0;
        }
        v = v << 1 | (b->p[b->bit / 8] >> (7 - b->bit % 8) & 1u);
        b->bit++;
    }
    return v;
}

static void
skip_bits(Bits *b, size_t n)
{
    if (n > b->n * 8 - b->bit)
        b->ok = false;
    else
        b->bit += n;
}

static uint32_t
golomb(Bits *b)
{
    int zeros = 0;
    while (b->ok && !bits(b, 1))
        if (++zeros > 31)
            b->ok = false;
    return b->ok ? (uint32_t)((1ull << zeros) - 1 + bits(b, zeros)) : 0;
}

/* The start of a sequence parameter set, as far as the sizes go. */
static FinchHEVCStatus
read_sequence(const uint8_t *nal, size_t size, Sequence *out)
{
    /* what is wanted fits well within this many bytes, without the emulation prevention */
    uint8_t raw[256];
    size_t n = 0;
    int zeros = 0;
    for (size_t i = 2; i < size && n < sizeof raw; i++) {
        if (zeros >= 2 && nal[i] == 3) {
            zeros = 0;
            continue;
        }
        zeros = nal[i] ? 0 : zeros + 1;
        raw[n++] = nal[i];
    }
    Bits b = {raw, n, 0, true};
    skip_bits(&b, 4);
    uint32_t layers = bits(&b, 3);
    skip_bits(&b, 1 + 88 + 8);
    bool profile[8] = {false}, level[8] = {false};
    for (uint32_t i = 0; i < (layers ? 8 : 0); i++) {
        bool p = bits(&b, 1), l = bits(&b, 1);
        if (i < layers)
            profile[i] = p, level[i] = l;
    }
    for (uint32_t i = 0; i < layers; i++)
        skip_bits(&b, (profile[i] ? 88 : 0) + (level[i] ? 8 : 0));
    golomb(&b);
    uint32_t chroma = golomb(&b);
    if (chroma == 3 && bits(&b, 1))
        return kFinchHEVCUnsupported;  /* three pictures in one */
    uint32_t w = golomb(&b), h = golomb(&b), crop[4] = {0};
    if (bits(&b, 1))
        for (int i = 0; i < 4; i++)
            crop[i] = golomb(&b);
    uint32_t luma_depth = golomb(&b), chroma_depth = golomb(&b);
    golomb(&b);
    uint32_t kept = 0;
    for (uint32_t i = bits(&b, 1) ? 0 : layers; i <= layers; i++) {
        uint32_t k = golomb(&b);
        kept = k > kept ? k : kept;
        golomb(&b), golomb(&b);
    }
    if (!b.ok || chroma > 3 || !w || !h || kept > 16)
        return kFinchHEVCBadData;
    if (w > INT16_MAX - 64 || h > INT16_MAX - 64 || (uint64_t)w * h > MAX_SAMPLES || luma_depth > 2 || luma_depth == 1 ||
        (chroma && chroma_depth != luma_depth))
        return kFinchHEVCUnsupported;
    uint64_t x = chroma == 1 || chroma == 2 ? 2 : 1, y = chroma == 1 ? 2 : 1;
    uint64_t across = ((uint64_t)crop[0] + crop[1]) * x, down = ((uint64_t)crop[2] + crop[3]) * y;
    if (across >= w || down >= h)
        return kFinchHEVCBadData;
    *out = (Sequence){w, h, w - (uint32_t)across, h - (uint32_t)down, (int)chroma, 8 + (int)luma_depth, (int)kept + 1};
    return kFinchHEVCOK;
}

static bool
same_sequence(const Sequence *a, const Sequence *b)
{
    return a->w == b->w && a->h == b->h && a->pw == b->pw && a->ph == b->ph && a->chroma == b->chroma && a->depth == b->depth;
}

/* ---- libhevc ----------------------------------------------------------------------- */

static void *
allocate(void *context, WORD32 alignment, WORD32 size)
{
    (void)context;
    void *p = NULL;
    if (size <= 0 || alignment <= 0 || posix_memalign(&p, (size_t)alignment, (size_t)size))
        return NULL;
    memset(p, 0, (size_t)size);
    return p;
}

static void
release(void *context, void *p)
{
    (void)context;
    free(p);
}

static bool
open_codec(FinchHEVCDecoder *d)
{
    static const IV_COLOR_FORMAT_T formats[4] = {IV_GRAY, IV_YUV_420P, IV_YUV_422P, IV_YUV_444P};
    ihevcd_cxa_create_ip_t in = {0};
    ihevcd_cxa_create_op_t out = {0};
    in.s_ivd_create_ip_t.u4_size = sizeof in;
    in.s_ivd_create_ip_t.e_cmd = IVD_CMD_CREATE;
    in.s_ivd_create_ip_t.e_output_format = formats[d->seq.chroma];
    in.s_ivd_create_ip_t.pf_aligned_alloc = allocate;
    in.s_ivd_create_ip_t.pf_aligned_free = release;
    in.u4_enable_yuv_formats = 1u << d->seq.chroma;
    in.u4_enable_hbd = d->seq.depth > 8;
    in.u4_disable_ref_retention = d->stills;
    out.s_ivd_create_op_t.u4_size = sizeof out;
    if (ihevcd_cxa_api_function(NULL, &in, &out) != IV_SUCCESS || !out.s_ivd_create_op_t.pv_handle)
        return false;
    d->codec = out.s_ivd_create_op_t.pv_handle;
    d->codec->pv_fxns = (void *)ihevcd_cxa_api_function;
    d->codec->u4_size = sizeof(iv_obj_t);

    ihevcd_cxa_ctl_set_num_cores_ip_t cores = {0};
    ihevcd_cxa_ctl_set_num_cores_op_t cores_out = {0};
    cores.u4_size = sizeof cores;
    cores.e_cmd = IVD_CMD_VIDEO_CTL;
    cores.e_sub_cmd = (IVD_CONTROL_API_COMMAND_TYPE_T)IHEVCD_CXA_CMD_CTL_SET_NUM_CORES;
    cores.u4_num_cores = 1;
    cores_out.u4_size = sizeof cores_out;
    ivd_ctl_set_config_ip_t config = {0};
    ivd_ctl_set_config_op_t config_out = {0};
    config.u4_size = sizeof config;
    config.e_cmd = IVD_CMD_VIDEO_CTL;
    config.e_sub_cmd = IVD_CMD_CTL_SETPARAMS;
    config.e_vid_dec_mode = IVD_DECODE_FRAME;
    config.e_frm_out_mode = IVD_DECODE_FRAME_OUT;
    config.e_frm_skip_mode = IVD_SKIP_NONE;
    config.u4_disp_wd = (d->seq.pw + 1) & ~1u;
    config_out.u4_size = sizeof config_out;
    return ihevcd_cxa_api_function(d->codec, &cores, &cores_out) == IV_SUCCESS &&
           ihevcd_cxa_api_function(d->codec, &config, &config_out) == IV_SUCCESS;
}

static void
close_codec(FinchHEVCDecoder *d)
{
    if (!d->codec)
        return;
    ivd_delete_ip_t in = {0};
    ivd_delete_op_t out = {0};
    in.u4_size = sizeof in, in.e_cmd = IVD_CMD_DELETE, out.u4_size = sizeof out;
    ihevcd_cxa_api_function(d->codec, &in, &out);
    d->codec = NULL;
}

/* ---- NAL units ----------------------------------------------------------------------- */

static bool
append(uint8_t **to, size_t *size, size_t *room, const uint8_t *nal, size_t n)
{
    if (n > INT_MAX / 2 || *size > INT_MAX / 2 - n)
        return false;
    size_t need = *size + n + 4;
    if (need > *room) {
        size_t more = need > *room * 2 ? need : *room * 2;
        uint8_t *p = realloc(*to, more);
        if (!p)
            return false;
        *to = p, *room = more;
    }
    memcpy(*to + *size, "\0\0\0\1", 4);
    memcpy(*to + *size + 4, nal, n);
    *size = need;
    return true;
}

/* A sequence parameter set may come again, but not change the pictures. */
static FinchHEVCStatus
check_sequence(FinchHEVCDecoder *d, const uint8_t *nal, size_t n)
{
    Sequence s;
    FinchHEVCStatus r = read_sequence(nal, n, &s);
    if (r != kFinchHEVCOK)
        return r;
    if (d->seq.w && !same_sequence(&d->seq, &s))
        return kFinchHEVCUnsupported;
    if (d->seq.w && d->seq.kept >= s.kept)
        return kFinchHEVCOK;
    if (d->codec)
        return kFinchHEVCUnsupported;  /* its memory is for fewer */
    d->seq = s;
    return kFinchHEVCOK;
}

static FinchHEVCStatus
read_config(FinchHEVCDecoder *d, const uint8_t *p, size_t n)
{
    if (n < 23)
        return kFinchHEVCBadData;
    d->length_size = (p[21] & 3) + 1;
    size_t at = 23, room = 0;
    for (int arrays = p[22]; arrays > 0; arrays--) {
        if (n - at < 3)
            return kFinchHEVCBadData;
        int type = p[at] & 63, count = p[at + 1] << 8 | p[at + 2];
        at += 3;
        for (; count > 0; count--) {
            if (n - at < 2)
                return kFinchHEVCBadData;
            size_t size = (size_t)p[at] << 8 | p[at + 1];
            at += 2;
            if (size > n - at)
                return kFinchHEVCBadData;
            const uint8_t *nal = p + at;
            at += size;
            if (type < kVPS || type > kPPS || size < 3 || (nal[0] >> 1 & 63) != type || nal[0] & 1 || nal[1] >> 3)
                continue;
            FinchHEVCStatus r = type == kSPS ? check_sequence(d, nal, size) : kFinchHEVCOK;
            if (r != kFinchHEVCOK)
                return r;
            if (!append(&d->sets, &d->sets_size, &room, nal, size))
                return kFinchHEVCNoMemory;
        }
    }
    return d->seq.w ? kFinchHEVCOK : kFinchHEVCBadData;
}

static void
read_colours(FinchHEVCDecoder *d)
{
    ihevcd_cxa_ctl_get_vui_params_ip_t in = {0};
    ihevcd_cxa_ctl_get_vui_params_op_t out = {0};
    in.u4_size = sizeof in, in.e_cmd = IVD_CMD_VIDEO_CTL;
    in.e_sub_cmd = (IVD_CONTROL_API_COMMAND_TYPE_T)IHEVCD_CXA_CMD_CTL_GET_VUI_PARAMS;
    out.u4_size = sizeof out;
    d->matrix = 2, d->full_range = 0;
    if (ihevcd_cxa_api_function(d->codec, &in, &out) != IV_SUCCESS || !out.u1_video_signal_type_present_flag)
        return;
    d->full_range = out.u1_video_full_range_flag != 0;
    if (out.u1_colour_description_present_flag)
        d->matrix = out.u1_matrix_coefficients;
}

/* ---- the interface --------------------------------------------------------------------- */

static void
destroy(FinchHEVCDecoder *d)
{
    if (!d)
        return;
    close_codec(d);
    free(d->sets);
    free(d->stream);
    free(d->planes);
    free(d);
}

static FinchHEVCStatus
create(const uint8_t *config, size_t size, uint32_t width, uint32_t height, int stills, FinchHEVCDecoder **out)
{
    *out = NULL;
    FinchHEVCDecoder *d = calloc(1, sizeof *d);
    if (!d)
        return kFinchHEVCNoMemory;
    d->stills = stills;
    FinchHEVCStatus r = read_config(d, config, size);
    const Sequence *s = &d->seq;
    if (r == kFinchHEVCOK && (s->pw > width || s->ph > height))
        r = kFinchHEVCBadData;
    if (r == kFinchHEVCOK) {
        /* libhevc adds up its pictures' memory in an int, padding included */
        static const int parts[4] = {2, 3, 4, 6};  /* halves of a luma plane */
        int bytes = s->depth > 8 ? 2 : 1;
        uint64_t picture = ((uint64_t)s->w + 64 + 160) * (s->h + 64 + 160) / 2 * (uint64_t)(parts[s->chroma] * bytes);
        if (picture * (uint64_t)(stills ? 1 : s->kept + 1) > MAX_KEPT)
            r = kFinchHEVCUnsupported;
        size_t across = (s->pw + 1) & ~1u, down = s->ph;
        d->plane_size[0] = across * down * (size_t)bytes;
        if (s->chroma) {
            size_t cw = s->chroma == 3 ? across : across / 2, ch = s->chroma == 1 ? (down + 1) / 2 : down;
            d->plane_size[1] = d->plane_size[2] = cw * ch * (size_t)bytes;
        }
        if (r == kFinchHEVCOK && !(d->planes = calloc(1, d->plane_size[0] + 2 * d->plane_size[1])))
            r = kFinchHEVCNoMemory;
    }
    if (r == kFinchHEVCOK && !open_codec(d))
        r = kFinchHEVCNoMemory;
    if (r != kFinchHEVCOK) {
        destroy(d);
        return r;
    }
    *out = d;
    return kFinchHEVCOK;
}

static FinchHEVCStatus
decode(FinchHEVCDecoder *d, const uint8_t *data, size_t size, FinchHEVCPicture *out)
{
    memset(out, 0, sizeof *out);
    d->stream_size = 0;
    if (d->sets_size && !d->started && !append(&d->stream, &d->stream_size, &d->stream_room, d->sets + 4, d->sets_size - 4))
        return kFinchHEVCNoMemory;
    if (!d->codec && !open_codec(d))
        return kFinchHEVCNoMemory;
    int slices = 0;
    bool alone = true;
    for (size_t at = 0; at < size;) {
        if (size - at < (size_t)d->length_size)
            return kFinchHEVCBadData;
        size_t n = 0;
        for (int i = 0; i < d->length_size; i++)
            n = n << 8 | data[at++];
        if (n > size - at)
            return kFinchHEVCBadData;
        const uint8_t *nal = data + at;
        at += n;
        if (n < 3 || nal[0] & 1 || nal[1] >> 3)
            continue;  /* another layer's */
        int type = nal[0] >> 1 & 63;
        if (type > 21 && type != kVPS && type != kSPS && type != kPPS)
            continue;
        if (type == kSPS) {
            FinchHEVCStatus r = check_sequence(d, nal, n);
            if (r != kFinchHEVCOK)
                return r;
        }
        slices += type <= 21;
        alone &= type > 21 || type >= 16;  /* none but those a decoder can start at */
        if (!append(&d->stream, &d->stream_size, &d->stream_room, nal, n))
            return kFinchHEVCNoMemory;
    }
    if (!slices || (d->broken && !alone))
        return kFinchHEVCBadData;

    ivd_video_decode_ip_t in = {0};
    ivd_video_decode_op_t got = {0};
    uint8_t *plane = d->planes;
    in.s_out_buffer.u4_num_bufs = d->seq.chroma ? 3 : 1;
    for (int i = 0; i < 3 && d->plane_size[i]; i++) {
        in.s_out_buffer.pu1_bufs[i] = plane;
        in.s_out_buffer.u4_min_out_buf_size[i] = (UWORD32)d->plane_size[i];
        plane += d->plane_size[i];
    }
    int pictures = 0;
    bool failed = false;
    for (size_t at = 0; at < d->stream_size && !failed;) {
        in.u4_size = sizeof in, in.e_cmd = IVD_CMD_VIDEO_DECODE;
        in.pv_stream_buffer = d->stream + at;
        in.u4_num_Bytes = (UWORD32)(d->stream_size - at);
        memset(&got, 0, sizeof got);
        got.u4_size = sizeof got;
        IV_API_CALL_STATUS_T r = ihevcd_cxa_api_function(d->codec, &in, &got);
        failed = r != IV_SUCCESS || got.u4_error_code || !got.u4_num_bytes_consumed || got.u4_num_bytes_consumed > in.u4_num_Bytes;
        pictures += got.u4_output_present ? 1 : 0;
        at += got.u4_num_bytes_consumed;
    }
    d->broken = failed || pictures > 1;
    if (d->broken) {
        /* start afresh, with nothing of it kept */
        close_codec(d);
        d->started = false;
    }
    if (d->broken || !pictures)
        return kFinchHEVCBadData;
    if (!d->started)
        read_colours(d);
    d->started = true;

    size_t bytes = d->seq.depth > 8 ? 2 : 1, across = (d->seq.pw + 1) & ~1u;
    *out = (FinchHEVCPicture){.width = d->seq.pw, .height = d->seq.ph, .depth = d->seq.depth, .chroma = d->seq.chroma,
                              .matrix = d->matrix, .full_range = d->full_range};
    for (int i = 0; i < 3 && d->plane_size[i]; i++) {
        out->plane[i] = in.s_out_buffer.pu1_bufs[i];
        out->stride[i] = (i && d->seq.chroma < 3 ? across / 2 : across) * bytes;
    }
    return kFinchHEVCOK;
}

__attribute__((visibility("default"))) const FinchHEVCInterface *
finch_hevc_interface(void)
{
    static const FinchHEVCInterface interface = {FINCH_HEVC_VERSION, create, decode, destroy};
    return &interface;
}
