# CZstd

Zstandard decompression, vendored from https://github.com/facebook/zstd at v1.5.6
(commit 794ea1b0afca0f020f4e57b6732332231fb23c70), used under its BSD licence (see `LICENSE`).

Substrata servers compress the parcels they send on connect, and the objects they send in
answer to `QueryObjectsInAABB`, with zstd.

Only `lib/common` and `lib/decompress` are here, without the multithreading pool, and the
x86-64 assembly is turned off (`ZSTD_DISABLE_ASM` in Package.swift) so the same C builds for
every Apple platform. To update, copy those folders and `lib/zstd.h` and `lib/zstd_errors.h`
from a newer release, remove `common/pool.*` and `common/threading.*`, and run the tests.
