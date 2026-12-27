#pragma once
#include <stddef.h>
#include <stdint.h>

/// Decodes a single-part scanline OpenEXR image from memory into RGBA floats, top row first
/// (R, G and B from channels of those names, or Y; A from A, or 1). Returns 0 on success, and
/// otherwise writes a message to `error`. Free the pixels with `substrata_exr_free`.
int substrata_exr_decode(const uint8_t* data, size_t size, size_t max_pixels,
                         float** rgba, int32_t* width, int32_t* height,
                         int32_t* has_alpha, int32_t* compression,
                         char* error, size_t error_size);

void substrata_exr_free(float* rgba);
