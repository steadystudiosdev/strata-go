// A small C interface to the Basis Universal transcoder, so Swift can call it without C++
// interop. See src/cbasisu.cpp.
#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Output formats. Values are this wrapper's own, mapped to basist::transcoder_texture_format.
typedef enum {
    CBASISU_ETC1_RGB = 0,      ///< 8 bytes per 4x4 block. Opaque.
    CBASISU_ETC2_RGBA = 1,     ///< 16 bytes per 4x4 block: EAC alpha then ETC1 colour.
    CBASISU_ASTC_4x4_RGBA = 2, ///< 16 bytes per 4x4 block.
    CBASISU_RGBA32 = 3         ///< 4 bytes per pixel, uncompressed.
} cbasisu_format;

typedef enum {
    CBASISU_TEX_2D = 0,
    CBASISU_TEX_2D_ARRAY = 1,
    CBASISU_TEX_CUBEMAP_ARRAY = 2,
    CBASISU_TEX_VIDEO_FRAMES = 3,
    CBASISU_TEX_VOLUME = 4
} cbasisu_texture_type;

typedef struct {
    uint32_t total_images;
    uint32_t texture_type;    ///< cbasisu_texture_type
    uint32_t is_etc1s;        ///< 1 for ETC1S files (the only kind Substrata servers make)
    uint32_t us_per_frame;    ///< Microseconds per frame, for video frames
} cbasisu_file_info;

typedef struct {
    uint32_t orig_width;
    uint32_t orig_height;
    uint32_t width;           ///< Rounded up to whole blocks
    uint32_t height;
    uint32_t total_levels;
    uint32_t alpha_flag;
} cbasisu_image_info;

typedef struct {
    uint32_t orig_width;
    uint32_t orig_height;
    uint32_t num_blocks_x;
    uint32_t num_blocks_y;
    uint32_t total_blocks;
    uint32_t alpha_flag;
} cbasisu_level_info;

/// Call once before anything else. Safe to call more than once.
void cbasisu_init(void);

/// 1 on success. Validates the header first.
int cbasisu_get_file_info(const void* data, uint32_t size, cbasisu_file_info* info);
int cbasisu_get_image_info(const void* data, uint32_t size, uint32_t image_index, cbasisu_image_info* info);
uint32_t cbasisu_get_level_count(const void* data, uint32_t size, uint32_t image_index);
int cbasisu_get_level_info(const void* data, uint32_t size, uint32_t image_index, uint32_t level_index, cbasisu_level_info* info);

/// A transcoder for one file. `data` must stay valid until it is freed. NULL on failure.
typedef struct cbasisu_transcoder cbasisu_transcoder;
cbasisu_transcoder* cbasisu_transcoder_create(const void* data, uint32_t size);
void cbasisu_transcoder_free(cbasisu_transcoder* transcoder);

/// Transcodes one level of one image into `out`, which holds `out_capacity` blocks (or pixels,
/// for CBASISU_RGBA32). 1 on success.
int cbasisu_transcode_level(cbasisu_transcoder* transcoder, uint32_t image_index, uint32_t level_index,
                            cbasisu_format format, void* out, uint32_t out_capacity);

#ifdef __cplusplus
}
#endif
