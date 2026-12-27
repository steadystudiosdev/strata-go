# COpenEXR

OpenEXRCore, the C core of [OpenEXR](https://github.com/AcademySoftwareFoundation/openexr) v3.5.5 (BSD-3-Clause, `LICENSE.md`), with its bundled [libdeflate](https://github.com/ebiggers/libdeflate) (MIT, `deflate/COPYING`). Substrata's lightmapper uploads lightmaps as DWAB-compressed float EXR, which ImageIO can't read.

Changes from upstream:

- `OpenEXRCore/` is upstream `src/lib/OpenEXRCore` without the HTJ2K (`internal_ht*.cpp`, which needs OpenJPH and C++) and zstd (`internal_zstd*.c`) codecs. `src/unsupported_codecs.c` stubs them to return `EXR_ERR_FEATURE_NOT_IMPLEMENTED`. Neither is used for Substrata resources.
- `deflate/` is upstream `external/deflate`. `compression.c` includes its sources directly, as upstream does with `OPENEXR_USE_INTERNAL_DEFLATE`, so the include paths there are changed from `../../../external/deflate/` to `../deflate/`. SwiftPM doesn't compile `deflate/` on its own.
- `config/` replaces the headers CMake would generate (`OpenEXRConfig.h`, `OpenEXRConfigInternal.h`, `IlmThreadConfig.h`, `Imath/ImathConfig.h`). Imath is reported as 3.0, so OpenEXRCore uses its own half conversion. Threading is on, so the DWA and B44 lookup tables are built once under `pthread_once` and decodes can run on several threads at once.
- `src/substrata_exr.c` and `include/substrata_exr.h` are ours: they decode a single-part scanline image from memory into RGBA floats.

To update: copy those directories from a new release, delete the HTJ2K and zstd sources, and redo the `compression.c` include paths.
