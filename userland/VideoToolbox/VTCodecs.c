/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#include "VTInternal.h"
#include <dav1d/dav1d.h>
#include <vpx/vp8dx.h>
#include <vpx/vpx_decoder.h>
#include <errno.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    vpx_codec_ctx_t context;
    Boolean initialized;
} VTVpxDecoder;

typedef struct {
    Dav1dContext *context;
} VTDav1dDecoder;

void
_VTDecodedFrameFree(VTDecodedFrame *frame)
{
    if (!frame) return;
    free(frame->data);
    memset(frame, 0, sizeof(*frame));
}

/* Copies a decoder's planes, 4:2:0 or luma alone; above eight bits each sample is a 16-bit word, kept in ten bits. */
OSStatus
_VTDecodedFrameSet(VTDecodedFrame *frame, size_t width, size_t height, int depth, const void *const planes[3], const size_t strides[3],
                   Boolean fullRange)
{
    if (!width || !height || width > INT32_MAX || height > INT32_MAX || !planes[0] || !planes[1] != !planes[2] || depth < 8 || depth > 16)
        return kVTVideoDecoderBadDataErr;
    size_t chromaWidth = (width + 1) / 2, chromaHeight = (height + 1) / 2, sample = depth > 8 ? 2 : 1;
    size_t luma = width * height * sample, chroma = chromaWidth * chromaHeight * sample;
    uint8_t *data = malloc(luma + 2 * chroma), *to = data;
    if (!data)
        return kVTAllocationFailedErr;
    for (int i = 0; i < 3; i++) {
        size_t columns = i ? chromaWidth : width, rows = i ? chromaHeight : height;
        for (size_t y = 0; y < rows; y++, to += columns * sample) {
            const uint8_t *from = planes[i] ? (const uint8_t *)planes[i] + y * strides[i] : NULL;
            if (depth == 8 || (from && depth == 10)) {
                if (from) memcpy(to, from, columns * sample);
                else memset(to, 128, columns);
                continue;
            }
            for (size_t x = 0; x < columns; x++) {
                unsigned v = !from ? 512 : depth < 10 ? (unsigned)((const uint16_t *)from)[x] << (10 - depth) :
                                                        (unsigned)((const uint16_t *)from)[x] >> (depth - 10);
                ((uint16_t *)to)[x] = (uint16_t)(v > 1023 ? 1023 : v);
            }
        }
    }
    _VTDecodedFrameFree(frame);
    *frame = (VTDecodedFrame){
        .width = (int32_t)width, .height = (int32_t)height, .size = luma + 2 * chroma, .data = data, .yStride = width * sample,
        .uStride = chromaWidth * sample, .vStride = chromaWidth * sample, .bitsPerComponent = depth > 8 ? 10 : 8,
        .fullRange = fullRange, .monochrome = !planes[1],
    };
    return noErr;
}

static OSStatus
copy_vpx_image(const vpx_image_t *image, VTDecodedFrame *frame)
{
    if (image->fmt != VPX_IMG_FMT_I420 && image->fmt != VPX_IMG_FMT_YV12 && image->fmt != VPX_IMG_FMT_I42016)
        return kVTVideoDecoderUnsupportedDataFormatErr;
    Boolean swapped = image->fmt == VPX_IMG_FMT_YV12;
    const void *planes[3] = {image->planes[VPX_PLANE_Y], image->planes[swapped ? VPX_PLANE_V : VPX_PLANE_U],
                             image->planes[swapped ? VPX_PLANE_U : VPX_PLANE_V]};
    size_t strides[3] = {(size_t)image->stride[VPX_PLANE_Y], (size_t)image->stride[VPX_PLANE_U], (size_t)image->stride[VPX_PLANE_V]};
    return _VTDecodedFrameSet(frame, image->d_w, image->d_h, image->fmt == VPX_IMG_FMT_I42016 ? (int)image->bit_depth : 8, planes, strides,
                              image->range == VPX_CR_FULL_RANGE);
}

void *
_VTVpxDecoderCreate(CMVideoCodecType codecType, int threads)
{
    vpx_codec_iface_t *iface = codecType == kCMVideoCodecType_VP9 ? vpx_codec_vp9_dx() :
                               codecType == VTCodecTypeVP8 ? vpx_codec_vp8_dx() : NULL;
    if (!iface)
        return NULL;
    VTVpxDecoder *decoder = calloc(1, sizeof(*decoder));
    if (!decoder)
        return NULL;
    vpx_codec_dec_cfg_t config = {(unsigned int)(threads > 0 ? threads : 1), 0, 0};
    if (vpx_codec_dec_init(&decoder->context, iface, &config, 0) != VPX_CODEC_OK) {
        free(decoder);
        return NULL;
    }
    decoder->initialized = true;
    if (codecType == kCMVideoCodecType_VP9) /* rows of blocks side by side, not only tiles */
        vpx_codec_control(&decoder->context, VP9D_SET_ROW_MT, 1);
    return decoder;
}

void
_VTVpxDecoderDestroy(void *context)
{
    VTVpxDecoder *decoder = context;
    if (!decoder) return;
    if (decoder->initialized) vpx_codec_destroy(&decoder->context);
    free(decoder);
}

OSStatus
_VTVpxDecoderDecode(void *context, const uint8_t *bytes, size_t length, VTDecodedFrame *frame)
{
    VTVpxDecoder *decoder = context;
    if (!decoder || !decoder->initialized || !bytes || !length || length > UINT_MAX || !frame)
        return kVTParameterErr;
    if (vpx_codec_decode(&decoder->context, bytes, (unsigned int)length, NULL, 0) != VPX_CODEC_OK)
        return kVTVideoDecoderBadDataErr;
    vpx_codec_iter_t iterator = NULL;
    vpx_image_t *image;
    while ((image = vpx_codec_get_frame(&decoder->context, &iterator)) != NULL) {
        OSStatus status = copy_vpx_image(image, frame);
        if (status != noErr) return status;
    }
    return noErr;
}

void *
_VTDav1dDecoderCreate(int threads)
{
    VTDav1dDecoder *decoder = calloc(1, sizeof(*decoder));
    if (!decoder)
        return NULL;
    Dav1dSettings settings;
    dav1d_default_settings(&settings);
    settings.n_threads = threads > 0 ? threads : 1;
    settings.max_frame_delay = 1;
    settings.apply_grain = 1;
    settings.all_layers = 0;
    if (dav1d_open(&decoder->context, &settings) < 0) {
        free(decoder);
        return NULL;
    }
    return decoder;
}

void
_VTDav1dDecoderDestroy(void *context)
{
    VTDav1dDecoder *decoder = context;
    if (!decoder) return;
    dav1d_close(&decoder->context);
    free(decoder);
}

static OSStatus
copy_dav1d_picture(const Dav1dPicture *picture, VTDecodedFrame *frame)
{
    if (picture->p.w <= 0 || picture->p.h <= 0 || (picture->p.layout != DAV1D_PIXEL_LAYOUT_I420 && picture->p.layout != DAV1D_PIXEL_LAYOUT_I400))
        return kVTVideoDecoderUnsupportedDataFormatErr;
    Boolean gray = picture->p.layout == DAV1D_PIXEL_LAYOUT_I400;
    const void *planes[3] = {picture->data[0], gray ? NULL : picture->data[1], gray ? NULL : picture->data[2]};
    size_t strides[3] = {(size_t)picture->stride[0], (size_t)picture->stride[1], (size_t)picture->stride[1]};
    return _VTDecodedFrameSet(frame, (size_t)picture->p.w, (size_t)picture->p.h, picture->p.bpc, planes, strides,
                              picture->seq_hdr && picture->seq_hdr->color_range);
}

OSStatus
_VTDav1dDecoderDecode(void *context, const uint8_t *bytes, size_t length, VTDecodedFrame *frame)
{
    VTDav1dDecoder *decoder = context;
    if (!decoder || !decoder->context || !bytes || !length || !frame)
        return kVTParameterErr;
    Dav1dData data = {0};
    uint8_t *copy = dav1d_data_create(&data, length);
    if (!copy)
        return kVTAllocationFailedErr;
    memcpy(copy, bytes, length);
    int result = dav1d_send_data(decoder->context, &data);
    if (result == -EAGAIN) {
        Dav1dPicture ready = {0};
        while (dav1d_get_picture(decoder->context, &ready) == 0) {
            OSStatus status = copy_dav1d_picture(&ready, frame);
            dav1d_picture_unref(&ready);
            if (status != noErr) { dav1d_data_unref(&data); return status; }
        }
        result = dav1d_send_data(decoder->context, &data);
    }
    dav1d_data_unref(&data);
    if (result < 0)
        return kVTVideoDecoderBadDataErr;
    Dav1dPicture picture = {0};
    while (dav1d_get_picture(decoder->context, &picture) == 0) {
        OSStatus status = copy_dav1d_picture(&picture, frame);
        dav1d_picture_unref(&picture);
        if (status != noErr) return status;
    }
    return noErr;
}
