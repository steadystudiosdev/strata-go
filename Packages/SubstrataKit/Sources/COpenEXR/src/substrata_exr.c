/* SubstrataKit: a small memory-to-RGBA-float reader over OpenEXRCore. */
#include "substrata_exr.h"
#include "openexr.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { const uint8_t* data; size_t size; } MemorySource;

static int64_t memory_read(exr_const_context_t ctxt, void* userdata, void* buffer, uint64_t sz,
                           uint64_t offset, exr_stream_error_func_ptr_t error_cb)
{
    (void) ctxt; (void) error_cb;
    const MemorySource* src = (const MemorySource*) userdata;
    if (offset >= src->size) return 0;
    uint64_t n = src->size - offset;
    if (n > sz) n = sz;
    memcpy(buffer, src->data + offset, (size_t) n);
    return (int64_t) n;
}

static int64_t memory_size(exr_const_context_t ctxt, void* userdata)
{
    (void) ctxt;
    return (int64_t) ((const MemorySource*) userdata)->size;
}

static void quiet(exr_const_context_t ctxt, exr_result_t code, const char* msg)
{
    (void) ctxt; (void) code; (void) msg;
}

static int fail(char* error, size_t error_size, const char* what, exr_result_t rv)
{
    if (error && error_size)
        snprintf(error, error_size, "%s%s%s", what, rv == EXR_ERR_SUCCESS ? "" : ": ",
                 rv == EXR_ERR_SUCCESS ? "" : exr_get_error_code_as_string(rv));
    return rv == EXR_ERR_SUCCESS ? -1 : (int) rv;
}

int substrata_exr_decode(const uint8_t* data, size_t size, size_t max_pixels,
                         float** rgba, int32_t* width, int32_t* height,
                         int32_t* has_alpha, int32_t* compression,
                         char* error, size_t error_size)
{
    *rgba = NULL;
    MemorySource src = { data, size };
    exr_context_initializer_t init = EXR_DEFAULT_CONTEXT_INITIALIZER;
    init.user_data = &src;
    init.read_fn = memory_read;
    init.size_fn = memory_size;
    init.error_handler_fn = quiet;

    exr_context_t ctxt = NULL;
    exr_result_t rv = exr_start_read(&ctxt, "memory", &init);
    if (rv != EXR_ERR_SUCCESS) return fail(error, error_size, "not a readable EXR file", rv);

    int result = 0;
    float* out = NULL;
    exr_decode_pipeline_t decoder = EXR_DECODE_PIPELINE_INITIALIZER;
    int have_decoder = 0;

    exr_storage_t storage;
    exr_attr_box2i_t dw;
    int32_t lines_per_chunk;
    exr_compression_t comp;
    const exr_attr_chlist_t* channels;
    if ((rv = exr_get_storage(ctxt, 0, &storage)) || (rv = exr_get_data_window(ctxt, 0, &dw)) ||
        (rv = exr_get_scanlines_per_chunk(ctxt, 0, &lines_per_chunk)) ||
        (rv = exr_get_compression(ctxt, 0, &comp)) || (rv = exr_get_channels(ctxt, 0, &channels)))
    {
        result = fail(error, error_size, "bad header", rv);
        goto done;
    }
    if (storage != EXR_STORAGE_SCANLINE) { result = fail(error, error_size, "only scanline images are supported", 0); goto done; }

    int64_t w = (int64_t) dw.max.x - dw.min.x + 1, h = (int64_t) dw.max.y - dw.min.y + 1;
    if (w <= 0 || h <= 0 || (uint64_t) w * (uint64_t) h > max_pixels) { result = fail(error, error_size, "bad image size", 0); goto done; }

    int has_y = 0, has_r = 0;
    *has_alpha = 0;
    for (int c = 0; c < channels->num_channels; ++c)
    {
        const exr_attr_chlist_entry_t* e = channels->entries + c;
        if (e->x_sampling != 1 || e->y_sampling != 1) { result = fail(error, error_size, "subsampled channels are not supported", 0); goto done; }
        if (!strcmp(e->name.str, "A")) *has_alpha = 1;
        if (!strcmp(e->name.str, "Y")) has_y = 1;
        if (!strcmp(e->name.str, "R")) has_r = 1;
    }

    out = (float*) malloc((size_t) (w * h * 4) * sizeof(float));
    if (!out) { result = fail(error, error_size, "out of memory", 0); goto done; }
    for (int64_t i = 0; i < w * h; ++i)
    {
        out[i * 4 + 0] = out[i * 4 + 1] = out[i * 4 + 2] = 0.f;
        out[i * 4 + 3] = 1.f;
    }

    for (int64_t y = dw.min.y; y <= dw.max.y; y += lines_per_chunk)
    {
        exr_chunk_info_t cinfo;
        if ((rv = exr_read_scanline_chunk_info(ctxt, 0, (int) y, &cinfo))) { result = fail(error, error_size, "bad chunk", rv); goto done; }
        if (!have_decoder)
            rv = exr_decoding_initialize(ctxt, 0, &cinfo, &decoder);
        else
            rv = exr_decoding_update(ctxt, 0, &cinfo, &decoder);
        if (rv) { result = fail(error, error_size, "could not set up decoding", rv); goto done; }

        float* row = out + (size_t) ((cinfo.start_y - dw.min.y) * w * 4);
        for (int c = 0; c < decoder.channel_count; ++c)
        {
            exr_coding_channel_info_t* ch = decoder.channels + c;
            int k = -1;
            if (!strcmp(ch->channel_name, "R") || (!has_r && !strcmp(ch->channel_name, "Y"))) k = 0;
            else if (!strcmp(ch->channel_name, "G")) k = 1;
            else if (!strcmp(ch->channel_name, "B")) k = 2;
            else if (!strcmp(ch->channel_name, "A")) k = 3;
            ch->decode_to_ptr = k < 0 ? NULL : (uint8_t*) (row + k);
            ch->user_pixel_stride = 4 * sizeof(float);
            ch->user_line_stride = (int32_t) (w * 4 * sizeof(float));
            ch->user_bytes_per_element = sizeof(float);
            ch->user_data_type = EXR_PIXEL_FLOAT;
        }
        if (!have_decoder)
        {
            have_decoder = 1;
            if ((rv = exr_decoding_choose_default_routines(ctxt, 0, &decoder))) { result = fail(error, error_size, "no decoder for this file", rv); goto done; }
        }
        if ((rv = exr_decoding_run(ctxt, 0, &decoder))) { result = fail(error, error_size, "could not decode", rv); goto done; }
    }

    if (has_y && !has_r)
        for (int64_t i = 0; i < w * h; ++i) out[i * 4 + 1] = out[i * 4 + 2] = out[i * 4];

    *width = (int32_t) w;
    *height = (int32_t) h;
    *compression = (int32_t) comp;
    *rgba = out;
    out = NULL;

done:
    if (have_decoder) exr_decoding_destroy(ctxt, &decoder);
    free(out);
    exr_finish(&ctxt);
    return result;
}

void substrata_exr_free(float* rgba) { free(rgba); }
