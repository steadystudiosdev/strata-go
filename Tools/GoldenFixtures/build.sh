#!/usr/bin/env bash
# Rebuilds the golden wire-format fixtures from the upstream Substrata C++ code.
#
#   Tools/GoldenFixtures/build.sh [substrata-checkout] [glare-core-checkout]
#
# With no arguments, clones both upstream repositories into a temporary folder.
# Writes the fixtures to Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures.
# Needs a C++17 compiler (clang++ from Xcode, or g++). Tested on macOS and Linux (x86_64).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
OUT="$REPO/Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures"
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

# WorldObject.cpp, WorldMaterial.cpp, Parcel.cpp, Avatar.cpp, GearItem.cpp and GestureSettings.cpp pull in the OpenGL engine, physics and
# scripting, so they can't be compiled here. Instead the network writers are copied out of
# them verbatim, and make_fixtures.cpp compiles them against small stand-in structs with the
# same field names. If upstream changes a writer, the copy changes with it.
extract() { # file, start of the function's first line
  awk -v sig="$2" 'index($0, sig) == 1 { p = 1 } p { print } p && /^}/ { exit }' "$1"
}
{
  grep '^static const uint32 WORLD_MATERIAL_SERIALISATION_VERSION' "$S/shared/WorldMaterial.cpp"
  extract "$S/shared/WorldMaterial.cpp" "static void writeToStream(OutStream& stream, const Colour3f& col)"
  extract "$S/shared/WorldMaterial.cpp" "void writeScalarValToStream("
  extract "$S/shared/WorldMaterial.cpp" "void writeWorldMaterialToStream("
  extract "$S/shared/WorldObject.cpp" "static void writeWorldObjectPerTypeData("
  extract "$S/shared/WorldObject.cpp" "void WorldObject::writeToNetworkStream("
  extract "$S/shared/Parcel.cpp" "static void writeToStreamCommon("
  extract "$S/shared/Parcel.cpp" "void writeParcelToNetworkStream("
  grep '^static const uint32 GEAR_ITEMS_SERIALISATION_VERSION' "$S/shared/GearItem.cpp"
  extract "$S/shared/GearItem.cpp" "void GearItems::writeToStream("
  grep '^static const uint32 SINGLE_GESTURE_SETTINGS_SERIALISATION_VERSION' "$S/shared/GestureSettings.cpp"
  grep '^static const uint32 GESTURE_SETTINGS_SERIALISATION_VERSION' "$S/shared/GestureSettings.cpp"
  extract "$S/shared/GestureSettings.cpp" "void SingleGestureSettings::writeToStream("
  extract "$S/shared/GestureSettings.cpp" "void GestureSettings::writeToStream("
  extract "$S/shared/Avatar.cpp" "void writeAvatarSettingsToStream("
  extract "$S/shared/Avatar.cpp" "void writeAvatarToNetworkStream("
} > "$WORK/upstream_writers.inc"
for f in writeWorldMaterialToStream writeScalarValToStream writeWorldObjectPerTypeData WorldObject::writeToNetworkStream writeToStreamCommon writeParcelToNetworkStream GearItems::writeToStream SingleGestureSettings::writeToStream GestureSettings::writeToStream writeAvatarSettingsToStream writeAvatarToNetworkStream; do
  grep -q "$f(" "$WORK/upstream_writers.inc" || { echo "could not find $f upstream" >&2; exit 1; }
done

# zstd, to compress the ObjectInitialSendCompressed and ParcelInitialSendCompressed fixtures
# the way the server does (glare-core vendors it).
CC="${CC:-cc}"
mkdir -p "$WORK/zstd"
for f in "$G"/zstd/lib/common/*.c "$G"/zstd/lib/compress/*.c "$G"/zstd/lib/decompress/*.c; do
  "$CC" -c -O1 -w -DZSTD_DISABLE_ASM=1 -I"$G/zstd/lib" "$f" -o "$WORK/zstd/$(basename "$f" .c).o"
done

CXX="${CXX:-c++}"
ARCH_FLAGS=()
if [[ "$(uname -m)" == "x86_64" ]]; then ARCH_FLAGS=(-msse4.1); fi

"$CXX" -std=c++17 -O0 -w "${ARCH_FLAGS[@]}" \
  -I"$WORK" -I"$S" -I"$S/shared" -I"$G" -I"$G/utils" -I"$G/maths" -I"$G/networking" -I"$G/zstd/lib" \
  "$HERE/make_fixtures.cpp" \
  "$G"/utils/{SocketBufferOutStream,BufferOutStream,BufferInStream,OutStream,InStream,TimeStamp,StringUtils,RuntimeCheck,MemAlloc,Clock,ConPrint,ArenaAllocator,Lock,Mutex}.cpp \
  "$G"/double-conversion/*.cc \
  "$S/shared/WorldSettings.cpp" "$S/shared/WorldDetails.cpp" \
  "$WORK"/zstd/*.o \
  -lpthread -o "$WORK/make_fixtures"

mkdir -p "$OUT"
"$WORK/make_fixtures" "$OUT"
echo "Fixtures written to $OUT"
