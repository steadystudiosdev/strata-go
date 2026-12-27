#!/usr/bin/env bash
# Rebuilds the lightmap UV fixtures with upstream's own unwrapper.
#
#   Tools/GoldenFixtures/build_unwrap.sh [substrata-checkout] [glare-core-checkout]
#
# With no arguments, clones both upstream repositories into a temporary folder. For upstream's
# test voxel files (substrata testfiles/voxels) and a few groups made in dump_unwrap.cpp,
# writes into Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures/unwrap:
#   <name>.voxels  the voxels compressed as a server sends them;
#   <name>.json    the lightmap size, patch count, object-to-world matrix and a SHA-256 of
#                  the lightmap UVs upstream's UVUnwrapper lays out, for three transforms.
# glare-core's ShelfPack sorts with std::sort, whose order of equal elements differs between
# standard libraries. The lightmapper bot is built with Visual Studio, so ShelfPack is compiled
# with MSVC's sort (msvc_sort.h) in its place.
# Needs g++ or clang++ and python3, on x86_64 (the glare-core maths uses SSE4.1).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
OUT="$REPO/Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures/unwrap"
SUBSTRATA_COMMIT=636259d12407824a17fc760da1f88367911fa617

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

S="${1:-}"
G="${2:-}"
if [[ -z "$S" ]]; then
  git clone --quiet https://github.com/glaretechnologies/substrata "$WORK/substrata"
  git -C "$WORK/substrata" checkout --quiet "$SUBSTRATA_COMMIT"
  S="$WORK/substrata"
fi
if [[ -z "$G" ]]; then
  git clone --quiet --depth 1 https://github.com/glaretechnologies/glare-core "$WORK/glare-core"
  G="$WORK/glare-core"
fi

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

# WorldObject.cpp needs most of the client to build, so copy out the functions used, verbatim.
{
  awk '/^static const float MIN_SCALE_VAL/{on=1} /^const Matrix4f obToWorldMatrix\(const WorldObject& ob\)/{on=0} on' "$S/shared/WorldObject.cpp"
  awk '/^const Matrix4f obToWorldMatrix\(const Vec3d/{on=1} /^const Matrix4f worldToObMatrix/{on=0} on' "$S/shared/WorldObject.cpp"
  awk '/^int WorldObject::getLightMapSideResForAABBWS/{on=1} /^void WorldObject::compressVoxels\(\)/{on=0} on' "$S/shared/WorldObject.cpp"
} > "$WORK/upstream_unwrap.inc"
for f in getUseScale "obToWorldMatrix(const Vec3d" getLightMapSideResForAABBWS "WorldObject::decompressVoxelGroup"; do
  grep -qF "$f" "$WORK/upstream_unwrap.inc" || { echo "upstream function moved: $f"; exit 1; }
done

# ShelfPack with MSVC's sort.
grep -q "std::sort(rects.begin(), rects.end(), AreaGreaterThan());" "$G/graphics/ShelfPack.cpp" || { echo "ShelfPack's sort changed"; exit 1; }
sed -e 's|#include <algorithm>|#include <algorithm>\n#include "msvc_sort.h"|' \
    -e 's|std::sort(rects.begin(), rects.end(), AreaGreaterThan());|msvc::sort(rects.begin(), rects.end(), AreaGreaterThan());|' \
    "$G/graphics/ShelfPack.cpp" > "$WORK/ShelfPack.cpp"

CC="${CC:-cc}"
CXX="${CXX:-c++}"
FLAGS=(-std=c++17 -msse4.1 -O1 -w -ffunction-sections -fdata-sections -I"$S" -I"$G" -I"$G/utils" -I"$G/maths" -I"$G/graphics" -I"$WORK/stub" -I"$WORK" -I"$HERE" -I"$G/zstd/lib" -I"$G/zstd/lib/common")
mkdir -p "$WORK/obj"
for f in "$G"/zstd/lib/common/*.c "$G"/zstd/lib/compress/*.c "$G"/zstd/lib/decompress/*.c; do
  "$CC" -c -O1 -w -DZSTD_DISABLE_ASM=1 -I"$G/zstd/lib" "$f" -o "$WORK/obj/zstd_$(basename "$f" .c).o"
done
SOURCES=(
  dll/IndigoAllocation dll/IndigoMesh dll/IndigoStringUtils
  utils/BufferInStream utils/InStream utils/OutStream utils/FileInStream utils/FileOutStream
  utils/MemAlloc utils/RuntimeCheck utils/StringUtils utils/Clock utils/MemMappedFile utils/FileUtils
  utils/Exception utils/ConPrint utils/Lock utils/Mutex utils/PlatformUtils utils/StandardPrintOutput
  maths/vec3 maths/Vec4i maths/Matrix4f indigo/UVUnwrapper
)
for s in "${SOURCES[@]}"; do
  if [[ -f "$G/$s.cpp" ]]; then
    "$CXX" "${FLAGS[@]}" -c "$G/$s.cpp" -o "$WORK/obj/$(echo "$s" | tr / _).o"
  fi
done
"$CXX" "${FLAGS[@]}" -c "$WORK/ShelfPack.cpp" -o "$WORK/obj/ShelfPack.o"
"$CXX" "${FLAGS[@]}" -c "$S/shared/VoxelMeshBuilding.cpp" -o "$WORK/obj/VoxelMeshBuilding.o"
"$CXX" "${FLAGS[@]}" -c "$HERE/dump_unwrap.cpp" -o "$WORK/obj/dump_unwrap.o"
"$CXX" -Wl,--gc-sections "$WORK"/obj/*.o -lpthread -o "$WORK/dump_unwrap"

rm -rf "$OUT"
mkdir -p "$OUT" "$WORK/decoded"
"$WORK/dump_unwrap" "$WORK/decoded" "$S"/testfiles/voxels/*.voxdata
n=0
for d in "$WORK"/decoded/*.unwrap; do
  name="$(basename "$d" .unwrap)"
  cp "$WORK/decoded/$name.voxels" "$OUT/$name.voxels"
  python3 "$HERE/summarise_unwrap.py" "$d" "$OUT/$name.json"
  n=$((n + 1))
done
echo "Wrote $n unwrap fixtures to $OUT"
