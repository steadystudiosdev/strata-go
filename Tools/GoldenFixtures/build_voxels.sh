#!/usr/bin/env bash
# Rebuilds the voxel fixtures with upstream's own voxel code.
#
#   Tools/GoldenFixtures/build_voxels.sh [substrata-checkout] [glare-core-checkout]
#
# With no arguments, clones both upstream repositories into a temporary folder. For each of
# upstream's test voxel files (substrata testfiles/voxels), writes into
# Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures/voxels:
#   <name>.voxels  the voxels compressed by upstream WorldObject::compressVoxelGroup, as a
#                  server sends them;
#   <name>.json    what upstream decompressVoxelGroup and VoxelMeshBuilding produce from it.
# Needs g++ or clang++ and python3. Tested on Linux x86_64 (the glare-core maths uses SSE4.1).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
OUT="$REPO/Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures/voxels"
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

# Stand-ins for headers that aren't in glare-core: the Tracy profiler macros and OpenEXR's half.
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

# WorldObject.cpp needs most of the client to build, so copy out just the two voxel
# functions (and the sort key they use), verbatim.
awk '/^struct GetMatIndex/{on=1} /^void WorldObject::compressVoxels\(\)/{on=0} on' "$S/shared/WorldObject.cpp" > "$WORK/upstream_voxels.inc"
grep -q "WorldObject::decompressVoxelGroup" "$WORK/upstream_voxels.inc" || { echo "upstream voxel functions moved"; exit 1; }

CC="${CC:-cc}"
CXX="${CXX:-c++}"
FLAGS=(-std=c++17 -msse4.1 -O1 -w -ffunction-sections -fdata-sections -I"$S" -I"$G" -I"$G/utils" -I"$G/maths" -I"$WORK/stub" -I"$WORK" -I"$G/zstd/lib" -I"$G/zstd/lib/common")
mkdir -p "$WORK/obj"
for f in "$G"/zstd/lib/common/*.c "$G"/zstd/lib/compress/*.c "$G"/zstd/lib/decompress/*.c; do
  "$CC" -c -O1 -w -DZSTD_DISABLE_ASM=1 -I"$G/zstd/lib" "$f" -o "$WORK/obj/zstd_$(basename "$f" .c).o"
done
SOURCES=(
  dll/IndigoAllocation dll/IndigoMesh dll/IndigoStringUtils
  utils/BufferInStream utils/InStream utils/OutStream utils/FileInStream utils/FileOutStream
  utils/MemAlloc utils/RuntimeCheck utils/StringUtils utils/Clock utils/MemMappedFile utils/FileUtils
  utils/Exception utils/ConPrint utils/Lock utils/Mutex utils/PlatformUtils maths/vec3 maths/Vec4i
)
for s in "${SOURCES[@]}"; do
  if [[ -f "$G/$s.cpp" ]]; then
    "$CXX" "${FLAGS[@]}" -c "$G/$s.cpp" -o "$WORK/obj/$(echo "$s" | tr / _).o"
  fi
done
"$CXX" "${FLAGS[@]}" -c "$S/shared/VoxelMeshBuilding.cpp" -o "$WORK/obj/VoxelMeshBuilding.o"
"$CXX" "${FLAGS[@]}" -c "$HERE/dump_voxels.cpp" -o "$WORK/obj/dump_voxels.o"
"$CXX" -Wl,--gc-sections "$WORK"/obj/*.o -lpthread -o "$WORK/dump_voxels"

rm -rf "$OUT"
mkdir -p "$OUT" "$WORK/decoded"
"$WORK/dump_voxels" "$WORK/decoded" "$S"/testfiles/voxels/*.voxdata
n=0
for d in "$WORK"/decoded/*.decoded; do
  name="$(basename "$d" .decoded)"
  [[ -f "$WORK/decoded/$name.voxels" ]] && cp "$WORK/decoded/$name.voxels" "$OUT/$name.voxels"
  python3 "$HERE/summarise_voxels.py" "$d" "$OUT/$name.json"
  n=$((n + 1))
done
echo "Wrote $n voxel fixtures to $OUT"
