#!/usr/bin/env bash
# Rebuilds the .bmesh mesh fixtures with the upstream glare-core reader.
#
#   Tools/GoldenFixtures/build_bmesh.sh [substrata-checkout] [glare-core-checkout]
#
# With no arguments, clones both upstream repositories into a temporary folder. Copies a
# selection of upstream .bmesh test meshes into
# Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures/bmesh, and next to each one
# writes <name>.json: what upstream BatchedMesh::readFromData decoded from it. Also writes
# animation fixtures (Fixtures/anim): see the end of this script.
# Needs g++ or clang++ and python3. Tested on Linux x86_64 (the glare-core maths uses SSE4.1).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
OUT="$REPO/Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures/bmesh"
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

# The meshes: every read path (plain, zstd, meshopt per attribute, meshopt interleaved and
# quantised), every index type, animation chunks, and fuzzer crash cases.
MESHES=(
  "$G/testfiles/bmesh/Cube_obj_11907297875084081315.bmesh"
  "$G/testfiles/bmesh/Fox_glb_3500729461392160556.bmesh"
  "$G/testfiles/bmesh/chunk_128_0_0_no_mesh_opt.bmesh"
  "$G/testfiles/bmesh/chunk_128_0_2.bmesh"
  "$G/testfiles/bmesh/float_uv_0_meshopt.bmesh"
  "$G/testfiles/bmesh/image_cube_12956189774619553609.bmesh"
  "$G/testfiles/bmesh/uint8_indices.bmesh"
  "$G/testfiles/bmesh/uint8_indices_meshopt.bmesh"
  "$G/testfiles/bmesh/uint16_indices.bmesh"
  "$G/testfiles/bmesh/uint16_indices_meshopt.bmesh"
  "$G/testfiles/bmesh/uint32_indices.bmesh"
  "$G/testfiles/bmesh/uint32_indices_meshopt.bmesh"
  "$G/testfiles/bmesh/crash-1397c795a85df6b9a878fb195366bb98bbb8c701"
  "$G/testfiles/bmesh/crash-b3f4213fe9600cb20e3718a9d1cc12c0e4890e19"
  "$S/resources/Capsule_obj_7611321750126528672.bmesh"
  "$S/resources/Quad_obj_17249492137259942610.bmesh"
  "$S/resources/portal.bmesh"
  "$S/resources/spotlight5.bmesh"
  "$S/resources/xbot.bmesh"
)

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

CC="${CC:-cc}"
CXX="${CXX:-c++}"
FLAGS=(-std=c++17 -msse4.1 -O1 -w -ffunction-sections -fdata-sections -I"$G" -I"$G/utils" -I"$G/maths" -I"$WORK/stub" -I"$G/zstd/lib" -I"$G/zstd/lib/common")
mkdir -p "$WORK/obj"
for f in "$G"/zstd/lib/common/*.c "$G"/zstd/lib/compress/*.c "$G"/zstd/lib/decompress/*.c; do
  "$CC" -c -O1 -w -DZSTD_DISABLE_ASM=1 -I"$G/zstd/lib" "$f" -o "$WORK/obj/zstd_$(basename "$f" .c).o"
done
# MESHOPTIMIZER_NO_SIMD: the SSE octahedral normal filter uses an approximate reciprocal square
# root, so it differs from ARM in the last bit. The scalar filter is exact, and is what
# BatchedMesh.decode uses (see decodeFilterOct8 there).
for f in "$G"/meshoptimizer/src/*.cpp; do
  "$CXX" -c -O1 -w -DMESHOPTIMIZER_NO_SIMD "$f" -o "$WORK/obj/meshopt_$(basename "$f" .cpp).o"
done
SOURCES=(
  graphics/BatchedMesh graphics/AnimationData maths/Matrix4f
  dll/IndigoAllocation dll/IndigoMesh dll/IndigoStringUtils
  utils/BufferViewInStream utils/InStream utils/OutStream utils/FileInStream utils/FileOutStream
  utils/MemAlloc utils/RuntimeCheck utils/StringUtils utils/Clock utils/MemMappedFile utils/FileUtils
  utils/Exception utils/ConPrint utils/Lock utils/Mutex utils/PlatformUtils
  graphics/FormatDecoderGLTF utils/JSONParser utils/Base64 utils/Parser utils/UTF8Utils
)
for f in "$G"/double-conversion/*.cc; do
  "$CXX" -c -O1 -w -I"$G" "$f" -o "$WORK/obj/dc_$(basename "$f" .cc).o"
done
for s in "${SOURCES[@]}"; do
  "$CXX" "${FLAGS[@]}" -c "$G/$s.cpp" -o "$WORK/obj/$(echo "$s" | tr / _).o"
done
"$CXX" "${FLAGS[@]}" -c "$HERE/dump_bmesh.cpp" -o "$WORK/dump_bmesh.o"
"$CXX" "${FLAGS[@]}" -c "$HERE/dump_anim.cpp" -o "$WORK/dump_anim.o"
"$CXX" "${FLAGS[@]}" -c "$HERE/dump_pose.cpp" -o "$WORK/dump_pose.o"
"$CXX" "${FLAGS[@]}" -c "$HERE/dump_retarget.cpp" -o "$WORK/dump_retarget.o"
"$CXX" "${FLAGS[@]}" -c "$HERE/dump_gltf.cpp" -o "$WORK/dump_gltf.o"
"$CXX" -Wl,--gc-sections "$WORK"/obj/*.o "$WORK/dump_bmesh.o" -lpthread -o "$WORK/dump_bmesh"
"$CXX" -Wl,--gc-sections "$WORK"/obj/*.o "$WORK/dump_anim.o" -lpthread -o "$WORK/dump_anim"
"$CXX" -Wl,--gc-sections "$WORK"/obj/*.o "$WORK/dump_pose.o" -lpthread -o "$WORK/dump_pose"
"$CXX" -Wl,--gc-sections "$WORK"/obj/*.o "$WORK/dump_retarget.o" -lpthread -o "$WORK/dump_retarget"
"$CXX" -Wl,--gc-sections "$WORK"/obj/*.o "$WORK/dump_gltf.o" -lpthread -o "$WORK/dump_gltf"

rm -rf "$OUT"
mkdir -p "$OUT"
for m in "${MESHES[@]}"; do
  name="$(basename "$m" .bmesh)"
  cp "$m" "$OUT/$name.bmesh"
  "$WORK/dump_bmesh" "$WORK/$name.decoded" "$m"
  python3 "$HERE/summarise_bmesh.py" "$WORK/$name.decoded" "$OUT/$name.json"
done
echo "Wrote ${#MESHES[@]} meshes to $OUT"

# Animation data (skeletons and animations), read with upstream AnimationData::readFromStream:
# the avatar meshes above, and shared movement and gesture animations (.subanim).
ANIM_OUT="$REPO/Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures/anim"
rm -rf "$ANIM_OUT"
mkdir -p "$ANIM_OUT"
ANIMS=(
  "$S/resources/animations/Idle.subanim"
  "$S/resources/animations/Walking.subanim"
  "$S/resources/animations/Floating.subanim"
  "$S/server_dist_resources/Waving 1.subanim"
)
for a in "${ANIMS[@]}"; do
  name="$(basename "$a" .subanim | tr ' ' '_')"
  cp "$a" "$ANIM_OUT/$name.subanim"
  "$WORK/dump_anim" "$ANIM_OUT/$name.json" "$a"
done
for m in xbot Fox_glb_3500729461392160556; do
  "$WORK/dump_anim" "$ANIM_OUT/$m.json" "$OUT/$m.bmesh"
done
# Poses at a few times (dump_pose.cpp), to check playback.
"$WORK/dump_pose" "$ANIM_OUT/Walking.pose.json" "$S/resources/animations/Walking.subanim"
"$WORK/dump_pose" "$ANIM_OUT/Fox_glb_3500729461392160556.pose.json" "$OUT/Fox_glb_3500729461392160556.bmesh"
# Shared animations retargeted onto avatars (dump_retarget.cpp): Idle first, then others
# appended, as the desktop client sets up an avatar. The Fox shares no bone names with them.
A="$S/resources/animations"
"$WORK/dump_retarget" "$ANIM_OUT/xbot.retarget.json" "$OUT/xbot.bmesh" "$A/Idle.subanim" "$A/Walking.subanim" "$A/Floating.subanim"
"$WORK/dump_retarget" "$ANIM_OUT/Fox_glb_3500729461392160556.retarget.json" "$OUT/Fox_glb_3500729461392160556.bmesh" "$A/Idle.subanim"
echo "Wrote animation fixtures to $ANIM_OUT"

# glTF and VRM files imported with upstream FormatDecoderGLTF, then sanitised and (for VRM)
# turned round as the desktop client does before uploading an avatar (dump_gltf.cpp): skinned,
# animated, static node transforms, vertex colours, interleaved buffers and several materials.
GLTF_OUT="$REPO/Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures/gltf"
rm -rf "$GLTF_OUT"
mkdir -p "$GLTF_OUT"
GLTFS=(
  "$G/testfiles/VRMs/meebit_09842_t_solid.vrm"
  "$G/testfiles/gltf/RiggedSimple.glb"
  "$G/testfiles/gltf/CesiumMan.glb"
  "$G/testfiles/gltf/Fox.glb"
  "$G/testfiles/gltf/BoxTextured.glb"
  "$G/testfiles/gltf/BoxVertexColors.glb"
  "$G/testfiles/gltf/BoxInterleaved.glb"
  "$G/testfiles/gltf/OrientationTest.glb"
  "$G/testfiles/gltf/BoxAnimated.glb"
)
for g in "${GLTFS[@]}"; do
  name="$(basename "$g")"
  name="${name%.*}"
  cp "$g" "$GLTF_OUT/$name.glb"
  if [[ "$g" == *.vrm ]]; then
    # An avatar: also where the desktop's avatar settings stand it (<name>.placement.json).
    "$WORK/dump_gltf" "$GLTF_OUT/$name" "$g" "$A/Idle.subanim"
  else
    "$WORK/dump_gltf" "$GLTF_OUT/$name" "$g"
  fi
done
echo "Wrote glTF fixtures to $GLTF_OUT"
