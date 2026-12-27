#include "../include/CBasisu.h"
#include "../transcoder/basisu_transcoder.h"
#include <mutex>
#include <new>

using namespace basist;

struct cbasisu_transcoder {
    basisu_transcoder transcoder;
    const void* data;
    uint32_t size;
};

void cbasisu_init(void) {
    static std::once_flag once;
    std::call_once(once, [] { basisu_transcoder_init(); });
}

int cbasisu_get_file_info(const void* data, uint32_t size, cbasisu_file_info* info) {
    basisu_transcoder t;
    if (!data || !t.validate_header(data, size)) return 0;
    basisu_file_info file_info;
    if (!t.get_file_info(data, size, file_info)) return 0;
    info->total_images = t.get_total_images(data, size);
    info->texture_type = (uint32_t)t.get_texture_type(data, size);
    info->is_etc1s = t.get_basis_tex_format(data, size) == basis_tex_format::cETC1S ? 1 : 0;
    info->us_per_frame = file_info.m_us_per_frame;
    return 1;
}

int cbasisu_get_image_info(const void* data, uint32_t size, uint32_t image_index, cbasisu_image_info* info) {
    basisu_transcoder t;
    basisu_image_info image;
    if (!t.get_image_info(data, size, image, image_index)) return 0;
    info->orig_width = image.m_orig_width;
    info->orig_height = image.m_orig_height;
    info->width = image.m_width;
    info->height = image.m_height;
    info->total_levels = image.m_total_levels;
    info->alpha_flag = image.m_alpha_flag ? 1 : 0;
    return 1;
}

uint32_t cbasisu_get_level_count(const void* data, uint32_t size, uint32_t image_index) {
    basisu_transcoder t;
    return t.get_total_image_levels(data, size, image_index);
}

int cbasisu_get_level_info(const void* data, uint32_t size, uint32_t image_index, uint32_t level_index, cbasisu_level_info* info) {
    basisu_transcoder t;
    basisu_image_level_info level;
    if (!t.get_image_level_info(data, size, level, image_index, level_index)) return 0;
    info->orig_width = level.m_orig_width;
    info->orig_height = level.m_orig_height;
    info->num_blocks_x = level.m_num_blocks_x;
    info->num_blocks_y = level.m_num_blocks_y;
    info->total_blocks = level.m_total_blocks;
    info->alpha_flag = level.m_alpha_flag ? 1 : 0;
    return 1;
}

cbasisu_transcoder* cbasisu_transcoder_create(const void* data, uint32_t size) {
    cbasisu_transcoder* t = new (std::nothrow) cbasisu_transcoder();
    if (!t) return nullptr;
    t->data = data;
    t->size = size;
    if (!t->transcoder.start_transcoding(data, size)) {
        delete t;
        return nullptr;
    }
    return t;
}

void cbasisu_transcoder_free(cbasisu_transcoder* t) { delete t; }

int cbasisu_transcode_level(cbasisu_transcoder* t, uint32_t image_index, uint32_t level_index,
                            cbasisu_format format, void* out, uint32_t out_capacity) {
    transcoder_texture_format f;
    switch (format) {
    case CBASISU_ETC1_RGB: f = transcoder_texture_format::cTFETC1_RGB; break;
    case CBASISU_ETC2_RGBA: f = transcoder_texture_format::cTFETC2_RGBA; break;
    case CBASISU_ASTC_4x4_RGBA: f = transcoder_texture_format::cTFASTC_4x4_RGBA; break;
    case CBASISU_RGBA32: f = transcoder_texture_format::cTFRGBA32; break;
    default: return 0;
    }
    return t->transcoder.transcode_image_level(t->data, t->size, image_index, level_index, out, out_capacity, f) ? 1 : 0;
}
