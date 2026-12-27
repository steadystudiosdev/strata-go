/* SubstrataKit: HTJ2K (needs OpenJPH, C++) and zstd EXR compressions are left out. */
#include "internal_compress.h"
#include "internal_decompress.h"

exr_result_t internal_exr_apply_ht (exr_encode_pipeline_t* encode) { (void) encode; return EXR_ERR_FEATURE_NOT_IMPLEMENTED; }
exr_result_t internal_exr_apply_zstd (exr_encode_pipeline_t* encode) { (void) encode; return EXR_ERR_FEATURE_NOT_IMPLEMENTED; }
exr_result_t internal_exr_undo_ht (exr_decode_pipeline_t* d, const void* c, uint64_t cs, void* u, uint64_t us)
{ (void) d; (void) c; (void) cs; (void) u; (void) us; return EXR_ERR_FEATURE_NOT_IMPLEMENTED; }
exr_result_t internal_exr_undo_zstd (exr_decode_pipeline_t* d, const void* c, uint64_t cs, void* u, uint64_t us)
{ (void) d; (void) c; (void) cs; (void) u; (void) us; return EXR_ERR_FEATURE_NOT_IMPLEMENTED; }
