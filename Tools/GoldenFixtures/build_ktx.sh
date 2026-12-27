#!/usr/bin/env bash
# Rebuilds the KTX texture fixtures with upstream glare-core's KTXDecoder.
#
#   Tools/GoldenFixtures/build_ktx.sh [glare-core-checkout]
#
# With no argument, clones glare-core into a temporary folder. Copies a selection of its KTX
# and KTX2 test files (lightmaps, animated textures, and broken or unsupported files) into
# Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures/ktx, and next to each one
# writes <name>.json: what upstream decoded from it.
# Needs g++ or clang++ and python3. Tested on Linux x86_64 (the glare-core maths uses SSE4.1).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
OUT="$REPO/Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures/ktx"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

G="${1:-}"
if [[ -z "$G" ]]; then
  git clone --quiet --depth 1 https://github.com/glaretechnologies/glare-core "$WORK/glare-core"
  G="$WORK/glare-core"
fi

T="$G/testfiles/ktx"
FILES=(
  "$T/lightmap_BC6H_no_mipmap.KTX"
  "$T/lightmap_BC6H_with_mipmaps.KTX"
  "$T/lightmap_BC6H_no_mipmap.KTX2"
  "$T/lightmap_BC6H_with_mipmaps.KTX2"
  "$T/anim_bc1_raw_mips.ktx2"
  "$T/anim_bc1_raw_non_mult_4.ktx2"
  "$T/anim_bc1_zstd_mips.ktx2"
  "$T/anim_bc1_zstd_non_square.ktx2"
  "$T/anim_bc3_raw_no_mips.ktx2"
  "$T/anim_bc3_zstd_mips.ktx2"
  "$T/miptest.ktx2"
  "$T/ktx2_from_ktxtest/format_bc1_rgb_unorm.ktx2"
  "$T/ktx2_from_ktxtest/format_raw_r8g8b8a8_srgb.ktx2"
  "$T/ktx2_from_ktxtest/mipmap_level_overflow.ktx2"
  "$T/ktx2_from_ktxtest/metadata_kvbytesize_overflow.ktx2"
  "$T/ktx2_from_ktxtest/glformat_invalid.ktx2"
)

mkdir -p "$WORK/stub/tracy"
cat > "$WORK/stub/tracy/Tracy.hpp" <<'H'
#define ZoneScoped
#define ZoneScopedN(x)
#define TracyAllocS(a, b, c)
#define TracyFreeS(a, b)
H
cat > "$WORK/stub/half.h" <<'H'
#pragma once
typedef _Float16 half;
H

CC="${CC:-cc}"
CXX="${CXX:-c++}"
FLAGS=(-std=c++17 -msse4.1 -O1 -w -ffunction-sections -fdata-sections -I"$G" -I"$G/utils" -I"$G/maths" -I"$G/opengl" -I"$WORK/stub" -I"$G/zstd/lib" -I"$G/zstd/lib/common")
mkdir -p "$WORK/obj"
for f in "$G"/zstd/lib/common/*.c "$G"/zstd/lib/compress/*.c "$G"/zstd/lib/decompress/*.c; do
  "$CC" -c -O1 -w -DZSTD_DISABLE_ASM=1 -I"$G/zstd/lib" "$f" -o "$WORK/obj/zstd_$(basename "$f" .c).o"
done
SOURCES=(
  graphics/KTXDecoder graphics/CompressedImage graphics/TextureData graphics/Map2D
  utils/BufferViewInStream utils/InStream utils/OutStream utils/FileInStream utils/FileOutStream
  utils/MemAlloc utils/RuntimeCheck utils/StringUtils utils/Clock utils/MemMappedFile utils/FileUtils
  utils/Exception utils/ConPrint utils/Lock utils/Mutex utils/PlatformUtils
)
for s in "${SOURCES[@]}"; do
  "$CXX" "${FLAGS[@]}" -c "$G/$s.cpp" -o "$WORK/obj/$(echo "$s" | tr / _).o"
done
"$CXX" "${FLAGS[@]}" -c "$HERE/dump_ktx.cpp" -o "$WORK/obj/dump_ktx.o"
"$CXX" -Wl,--gc-sections "$WORK"/obj/*.o -lpthread -o "$WORK/dump_ktx"

rm -rf "$OUT"
mkdir -p "$OUT"
for f in "${FILES[@]}"; do
  base="$(basename "$f")"
  name="${base%.*}"
  ext="${base##*.}"
  ext="$(echo "$ext" | tr '[:upper:]' '[:lower:]')"
  # Two lightmaps share a name and differ only in extension.
  [[ "$ext" == "ktx2" ]] && name="${name}_v2"
  cp "$f" "$OUT/$name.$ext"
  "$WORK/dump_ktx" "$WORK/$name.decoded" "$f"
  python3 "$HERE/summarise_ktx.py" "$WORK/$name.decoded" "$OUT/$name.json"
done
echo "Wrote ${#FILES[@]} textures to $OUT"
