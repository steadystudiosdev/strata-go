#!/usr/bin/env bash
# Rebuilds the .basis texture fixtures with the upstream glare-core decoder.
#
#   Tools/GoldenFixtures/build_basis.sh [substrata-checkout] [glare-core-checkout]
#
# With no arguments, clones both upstream repositories into a temporary folder. Copies a
# selection of upstream .basis textures into
# Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures/basis, and next to each one
# writes <name>.json: what upstream BasisDecoder::decodeFromBuffer produced with ETC output
# (its mobile path), with the transcoded data as a SHA-256 hash.
# Needs g++ or clang++ and python3. Tested on Linux x86_64 (the glare-core maths uses SSE4.1).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
OUT="$REPO/Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures/basis"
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

# Opaque, alpha, an animated gif (video frames), two array textures, and a fuzzer file that
# upstream rejects.
TEXTURES=(
  "$G/testfiles/basis/Fencing_Iron.basis"
  "$G/testfiles/basis/Mn6q_gif_6064408626532220094_lod1.basis"
  "$G/testfiles/basis/chunk_basis_array_texture.basis"
  "$G/testfiles/basis/miptest_array_texture.basis"
  "$G/testfiles/basis/oom-54ab7fceffe5d9d5f1a1be076b311ddfce6c20fa"
  "$S/resources/processing.basis"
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
FLAGS=(-std=c++17 -msse4.1 -O1 -w -ffunction-sections -fdata-sections -DBUILD_TESTS=0
  -I"$G" -I"$G/utils" -I"$G/maths" -I"$G/opengl" -I"$G/basis_universal" -I"$WORK/stub" -I"$G/zstd/lib" -I"$G/zstd/lib/common")
mkdir -p "$WORK/obj"
for f in "$G"/zstd/lib/common/*.c "$G"/zstd/lib/decompress/*.c; do
  "$CC" -c -O1 -w -DZSTD_DISABLE_ASM=1 -I"$G/zstd/lib" "$f" -o "$WORK/obj/zstd_$(basename "$f" .c).o"
done
SOURCES=(
  graphics/BasisDecoder graphics/CompressedImage graphics/TextureData graphics/Map2D
  basis_universal/transcoder/basisu_transcoder
  dll/IndigoAllocation
  utils/BufferViewInStream utils/InStream utils/OutStream utils/FileInStream utils/FileOutStream
  utils/MemAlloc utils/RuntimeCheck utils/StringUtils utils/Clock utils/MemMappedFile utils/FileUtils
  utils/Exception utils/ConPrint utils/Lock utils/Mutex utils/PlatformUtils
)
for s in "${SOURCES[@]}"; do
  "$CXX" "${FLAGS[@]}" -c "$G/$s.cpp" -o "$WORK/obj/$(echo "$s" | tr / _).o"
done
"$CXX" "${FLAGS[@]}" -c "$HERE/dump_basis.cpp" -o "$WORK/obj/dump_basis.o"
"$CXX" -Wl,--gc-sections "$WORK"/obj/*.o -lpthread -o "$WORK/dump_basis"

rm -rf "$OUT"
mkdir -p "$OUT"
for t in "${TEXTURES[@]}"; do
  name="$(basename "$t" .basis)"
  cp "$t" "$OUT/$name.basis"
  "$WORK/dump_basis" "$t" "$WORK/$name.json" "$WORK/$name.raw"
  python3 - "$WORK/$name.json" "$WORK/$name.raw" "$OUT/$name.json" <<'PY'
import hashlib, json, os, sys
info = json.load(open(sys.argv[1]))
if info["ok"]:
    info["dataSHA256"] = hashlib.sha256(open(sys.argv[2], "rb").read()).hexdigest()
with open(sys.argv[3], "w") as f:
    json.dump(info, f, indent=1)
    f.write("\n")
PY
done
echo "Wrote ${#TEXTURES[@]} textures to $OUT"
