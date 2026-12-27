# Golden fixtures

The Swift protocol code is a fresh implementation, so these fixtures are how we know it matches the real thing. `make_fixtures.cpp` uses the upstream Substrata and glare-core C++ serialisation code to write sample handshake bytes and messages, and the tests in `Packages/SubstrataKit` decode them and re-encode them byte for byte.

The C++ is built only to write the fixtures. It is not part of the app.

## Regenerating

```sh
Tools/GoldenFixtures/build.sh
```

This clones upstream at the reference commit (see the script), builds the tool and writes the `.bin` files into `Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures`. Pass paths to existing `substrata` and `glare-core` checkouts to skip the clone.

Rerun it when upstream bumps `CyberspaceProtocolVersion` or changes a format, then run `swift test --package-path Packages/SubstrataKit` and fix what breaks.

## What is covered

| Fixture | Upstream source |
| --- | --- |
| `client_hello_*`, `client_capabilities` | `gui_client/ClientThread.cpp` (`doRun`) |
| `server_handshake_ok`, `server_handshake_too_old` | `server/WorkerThread.cpp` (`doRun`) |
| `msg_time_sync`, `msg_ping`, `msg_pong`, `msg_chat`, `msg_info`, `msg_error`, `msg_server_admin`, `msg_avatar_transform_update` | `shared/MessageUtils.h` framing, field order from `ClientThread.cpp` |
| `msg_world_settings_initial` | `shared/WorldSettings.cpp` (version 8) |
| `world_settings_snow_default`, `world_settings_rain` | `shared/WorldSettings.cpp` (version 9, precipitation) and `shared/ParticleParams.cpp`, written by `build_precipitation.sh` at a later upstream commit than the rest |
| `msg_world_details_initial` | `shared/WorldDetails.cpp` (version 1) |
| `msg_log_in`, `msg_log_out`, `msg_sign_up` | client side in `gui_client/GUIClient.cpp`, read in `server/WorkerThread.cpp` |
| `msg_logged_in`, `msg_logged_out`, `msg_signed_up` | `server/WorkerThread.cpp`; the avatar settings in `msg_logged_in` are written field by field (no materials) because `shared/Avatar.cpp` needs the OpenGL engine |

| `msg_object_initial_send_*`, `msg_object_created_voxels`, `msg_object_full_update_spotlight` | `WorldObject::writeToNetworkStream` and `writeWorldMaterialToStream` (see below) |
| `msg_object_destroyed`, `msg_object_transform_update` | `server/Server.cpp` |
| `msg_parcel_created`, `msg_parcel_full_update`, `msg_parcel_list`, `msg_parcel_destroyed` | `writeParcelToNetworkStream` (see below); the list as `WorkerThread.cpp` answers `QueryParcels` |
| `msg_parcel_initial_send_compressed`, `msg_object_initial_send_compressed` | `server/WorkerThread.cpp` (`sendPerWorldInitialDataToClient`, `QueryObjectsInAABB`), compressed with glare-core's zstd |
| `msg_query_objects_in_aabb`, `msg_query_objects`, `msg_query_parcels` | client side in `gui_client/GUIClient.cpp` |

### Objects, materials and parcels

`shared/WorldObject.cpp`, `shared/WorldMaterial.cpp` and `shared/Parcel.cpp` pull in the OpenGL engine, physics and scripting, so they can't be compiled here. `build.sh` copies their network writer functions out verbatim (`writeToNetworkStream`, `writeWorldMaterialToStream`, `writeParcelToNetworkStream` and the helpers they call) into `upstream_writers.inc`, and `make_fixtures.cpp` compiles them against small stand-in structs with the same field names. If upstream changes a writer, the copy changes with it and the fixtures follow; if upstream renames one, `build.sh` stops with an error.


Some of the files these scripts copy aren't in this repository (see `THIRD_PARTY_ASSETS.md`). `scripts/fetch-assets.sh` downloads them, and `.gitignore` keeps them out of commits.

## Meshes (.bmesh)

```sh
Tools/GoldenFixtures/build_bmesh.sh [substrata-checkout] [glare-core-checkout]
```

This copies 19 upstream `.bmesh` test meshes (from glare-core `testfiles/bmesh` and substrata `resources`, both MIT) into `Fixtures/bmesh`, then builds glare-core's own `BatchedMesh.cpp` with `dump_bmesh.cpp` and records what `BatchedMesh::readFromData` decodes from each one in `<name>.json`. The vertex and index data are stored as SHA-256 hashes, so the Swift decoder has to reproduce upstream's bytes exactly. The meshes cover every read path (uncompressed is built in the test), every index type, quantised positions with oct16 normals, half-float texture coordinates, animation chunks, and two fuzzer crash files that upstream rejects.

Unlike `build.sh`, this one compiles the real upstream reader (with stand-ins for the Tracy profiler and OpenEXR `half`), and the glare-core maths needs SSE4.1, so it runs on x86_64 (Linux, or an Intel Mac).

## Textures (.basis)

```sh
Tools/GoldenFixtures/build_basis.sh [substrata-checkout] [glare-core-checkout]
```

This copies 6 upstream `.basis` test textures (glare-core `testfiles/basis`, MIT) into `Fixtures/basis`, then builds glare-core's own `BasisDecoder.cpp` and the vendored Basis Universal transcoder with `dump_basis.cpp`, and records what `BasisDecoder::decodeFromBuffer` produces with ETC support (ETC1 when opaque, ETC2 with alpha otherwise) in `<name>.json`: size, levels, frames, array images and a SHA-256 of the transcoded bytes. The set covers an opaque and an alpha texture, a 20-frame animation, two array textures and a file upstream rejects. Like `build_bmesh.sh`, it needs x86_64 with SSE4.1.

## Voxels

```sh
Tools/GoldenFixtures/build_voxels.sh [substrata-checkout] [glare-core-checkout]
```

This takes upstream's 7 test voxel groups (substrata `testfiles/voxels`, raw voxel arrays), compresses each with upstream `WorldObject::compressVoxelGroup` into `Fixtures/voxels/<name>.voxels` (the form a server sends in a voxel object), and builds upstream's own `VoxelMeshBuilding.cpp` with `dump_voxels.cpp` to record in `<name>.json` what `decompressVoxelGroup` and `makeIndigoMeshForVoxelGroup` produce: the voxels, and the mesh at subsampling 1, 2 and 4 and with material 0 transparent, as SHA-256 hashes of the positions and triangles. `WorldObject.cpp` needs most of the client to build, so, like `build.sh`, the script copies the two voxel functions out of it verbatim. It needs x86_64 with SSE4.1.

## Voxel lightmap layouts

```sh
Tools/GoldenFixtures/build_unwrap.sh [substrata-checkout] [glare-core-checkout]
```

Voxel objects carry no lightmap coordinates: upstream lays them out when it loads the object, with glare-core's `UVUnwrapper::build`, and the lightmapper bot lays them out the same way before baking. Our layout has to match theirs exactly or the lightmap lands in the wrong place. The script builds upstream's `UVUnwrapper.cpp` and `ShelfPack.cpp` with `dump_unwrap.cpp` and, for upstream's test voxel groups plus three made in `dump_unwrap.cpp`, writes `Fixtures/unwrap/<name>.voxels` and `<name>.json`: for three object transforms, the object-to-world matrix bits, the lightmap side resolution, the patch count, the first UVs' bits and a SHA-256 of all of them. ShelfPack sorts with `std::sort`, which orders equal elements differently in each standard library. The bot is built with Visual Studio, so the script compiles ShelfPack against `msvc_sort.h`, a transcription of Microsoft STL's sort, and the Swift side uses `MSVCSort`, the same code. It needs x86_64 with SSE4.1.

## KTX textures and lightmaps

```sh
Tools/GoldenFixtures/build_ktx.sh [glare-core-checkout]
```

This copies 16 of glare-core's KTX and KTX2 test files (`testfiles/ktx`, MIT) into `Fixtures/ktx`: BC6H lightmaps with and without mipmaps in both versions, animated BC1 and BC3 textures (raw and zstd-supercompressed), a large mipmapped texture, and files upstream rejects. KTX2 files get a `_v2` suffix, since two lightmaps differ only by extension. The script then builds glare-core's own `KTXDecoder.cpp` with `dump_ktx.cpp` and records what upstream decodes in `<name>.json`, with a SHA-256 of the texture bytes. It needs x86_64 with SSE4.1.

`Fixtures/images` holds a few small jpg, png and gif files from glare-core and substrata, for the ImageIO decoder.

## EXR images

```sh
python3 -m venv venv && venv/bin/pip install OpenEXR numpy
venv/bin/python Tools/GoldenFixtures/make_exr.py <glare-core-checkout>
```

This copies a real Substrata lightmap (glare-core `testfiles/EXRs/ob_163088_lightmap.exr`, DWAB) and a sky map into `Fixtures/exr`, writes small synthetic images with the compressions lightmaps and textures use (float DWAB and DWAA, half DWAB, ZIP, PIZ, RLE, none, and RGBA and greyscale channel sets), and records in `<name>.json` what the reference OpenEXR library decodes: size, compression, alpha, the RGBA mean and 12 sample pixels. DWA decoding takes SIMD paths on some machines, which can change the last bit of a half, so the tests compare within 0.5%.
