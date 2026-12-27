#!/usr/bin/env bash
# Rebuilds the precipitation (rain and snow) world settings fixtures with upstream's own code.
#
#   Tools/GoldenFixtures/build_precipitation.sh [substrata-checkout] [glare-core-checkout]
#
# Upstream added precipitation to WorldSettings (serialisation version 9) after the commit the
# other fixtures are pinned to, so this script has its own. It writes raw WorldSettings records
# (no message framing) into Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures:
#   world_settings_snow_default.bin  upstream's default precipitation (light snow), switched on;
#   world_settings_rain.bin          every precipitation field changed, with a texture URL.
# Needs g++ or clang++. Tested on Linux x86_64 (the glare-core maths uses SSE4.1).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
OUT="$REPO/Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures"
SUBSTRATA_COMMIT=539e899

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

# ParticleParams.cpp also has XML, JSON and resource code that needs most of the client, so
# copy out just its constructor and stream functions (and the clamping they use), verbatim.
extract() { # file, start of the function's first line
  awk -v sig="$2" 'index($0, sig) == 1 { p = 1 } p { print } p && /^}/ { exit }' "$1"
}
{
  echo '#include <shared/ParticleParams.h>'
  echo '#include <utils/Exception.h>'
  echo '#include <utils/RandomAccessInStream.h>'
  echo '#include <utils/RandomAccessOutStream.h>'
  echo '#include <utils/StringUtils.h>'
  echo '#include <maths/mathstypes.h>'
  echo '#include <cstring>'
  echo 'struct WorldObject { static const size_t MAX_URL_SIZE = 1000; };'
  awk '/^ParticleParams::ParticleParams\(\)/{p=1} p{print} p && /^\{\}/{exit}' "$S/shared/ParticleParams.cpp"
  extract "$S/shared/ParticleParams.cpp" "static float clampValue(float x"
  extract "$S/shared/ParticleParams.cpp" "static Vec3f clampValue("
  extract "$S/shared/ParticleParams.cpp" "void ParticleParams::clampToRanges("
  grep '^static const uint32 PARTICLE_PARAMS_SERIALISATION_VERSION' "$S/shared/ParticleParams.cpp"
  extract "$S/shared/ParticleParams.cpp" "void ParticleParams::writeToStream("
  extract "$S/shared/ParticleParams.cpp" "void ParticleParams::readFromStream("
} > "$WORK/particle_params.cpp"
for f in "ParticleParams::ParticleParams()" clampToRanges ParticleParams::writeToStream ParticleParams::readFromStream; do
  grep -q "$f" "$WORK/particle_params.cpp" || { echo "could not find $f upstream" >&2; exit 1; }
done

CXX="${CXX:-c++}"
ARCH_FLAGS=()
if [[ "$(uname -m)" == "x86_64" ]]; then ARCH_FLAGS=(-msse4.1); fi
"$CXX" -std=c++17 -O0 -w "${ARCH_FLAGS[@]}" \
  -I"$S" -I"$S/shared" -I"$G" -I"$G/utils" -I"$G/maths" \
  "$HERE/make_precipitation.cpp" "$WORK/particle_params.cpp" "$S/shared/WorldSettings.cpp" \
  "$G"/utils/{BufferOutStream,BufferInStream,OutStream,InStream,StringUtils,RuntimeCheck,MemAlloc,ConPrint,Lock,Mutex,ArenaAllocator,Clock,TimeStamp}.cpp \
  "$G"/double-conversion/*.cc \
  -lpthread -o "$WORK/make_precipitation"

mkdir -p "$OUT"
"$WORK/make_precipitation" "$OUT"
echo "Fixtures written to $OUT"
