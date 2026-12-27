#!/bin/bash
# Downloads the art and sounds this app needs but doesn't include, from the public Substrata
# repositories, into the places the build expects them. Run it once after cloning, before
# opening the project:
#
#   scripts/fetch-assets.sh
#
# These files aren't in this repository because they aren't ours to give out: some come from
# Mixamo and ZapSplat, whose terms don't allow passing the files on, and others we couldn't
# confirm. See THIRD_PARTY_ASSETS.md. Each file is pinned to a commit and checked against its
# SHA-256. Files already in place are left alone, so it is safe to run again.
set -euo pipefail

SUBSTRATA=https://raw.githubusercontent.com/glaretechnologies/substrata/636259d12407824a17fc760da1f88367911fa617
GLARE_CORE=https://raw.githubusercontent.com/glaretechnologies/glare-core/41683287cefab4c9b65d65b0d525689de156054e

SOURCES="$(cd "$(dirname "$0")/.." && pwd)/Packages/SubstrataKit/Sources"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

sha256() {
  if command -v shasum >/dev/null; then shasum -a 256 "$1"; else sha256sum "$1"; fi | cut -d ' ' -f 1
}

fetched=0
kept=0
# Columns: SHA-256, repository, path there (spaces as %20), path under Packages/SubstrataKit/Sources.
while read -r sum repo from to; do
  dest="$SOURCES/$to"
  if [ -f "$dest" ] && [ "$(sha256 "$dest")" = "$sum" ]; then
    kept=$((kept + 1))
    continue
  fi
  case "$repo" in
    substrata) url="$SUBSTRATA/$from" ;;
    glare-core) url="$GLARE_CORE/$from" ;;
  esac
  echo "$to"
  curl --fail --silent --show-error --location --retry 3 --output "$TMP/file" "$url" </dev/null
  if [ "$(sha256 "$TMP/file")" != "$sum" ]; then
    echo "error: $url isn't the file expected (wrong SHA-256)" >&2
    exit 1
  fi
  mkdir -p "$(dirname "$dest")"
  cp "$TMP/file" "$dest"
  fetched=$((fetched + 1))
done <<'FILES'
aba292ba2e38505929af0e7f9957fcdd4d8ae147e5a4fe57a78086ddd930d02d substrata resources/animations/Floating.subanim SubstrataRender/Avatars/Floating.subanim
2dbccb627171c07bfbb3a20c8bc558fd7e6336702f6a13e029d7121fa3f5afcd substrata resources/animations/Flying.subanim SubstrataRender/Avatars/Flying.subanim
1dc32b3363541a3de7dd0b097dd7ed2346de0634b8eba8d2d8444019f3113f62 substrata resources/animations/Idle.subanim SubstrataRender/Avatars/Idle.subanim
b9f2f692b3028ccf4854a0b28e8904edced8b4228b0c55e43137cca245fc9087 substrata resources/animations/Left%20Turn.subanim SubstrataRender/Avatars/Left_Turn.subanim
bd99b16baadd48eb316eeabe00b273bc35801e52bf854b9872035e650eaf4a08 substrata resources/animations/Right%20Turn.subanim SubstrataRender/Avatars/Right_Turn.subanim
407a66b1310059f5b08c3e5b95f4c1ba074cc675637055649a1d58e754ffa95d substrata resources/animations/Running.subanim SubstrataRender/Avatars/Running.subanim
e35d21c2edda45d87aff253e33164d01e6e2b2fa4c1b8815f1270d31d620ca6e substrata resources/animations/Running%20Backward.subanim SubstrataRender/Avatars/Running_Backward.subanim
a0165df17b031e573c82166638e1acfcfca88442e5603ae3a53a524b4805d14d substrata resources/animations/Walking.subanim SubstrataRender/Avatars/Walking.subanim
9eee8064e55928ec5fefa8aabca529fe5e5bcb32c78351e6bd7f589156cf14c3 substrata resources/animations/Walking%20Backward.subanim SubstrataRender/Avatars/Walking_Backward.subanim
c6850dd6530e68223388c86a88749e5593e00e104658f12409e561a60d82af80 substrata resources/xbot.bmesh SubstrataRender/Avatars/xbot.bmesh
0c916526fcf3cb1676c0b1bdfd72fac7a127d8fbe1b97e26bc9591148656dc05 substrata resources/sounds/smartsound_TRANSPORTATION_MOTORCYCLE_Engine_High_Speed_Steady_01_44100hz_mono.mp3 SubstrataRender/Sounds/bike_engine_high.mp3
18145d572c2e99181f7b7e89b6e83812126d6d79e98bf10992d62f2dfca73335 substrata resources/sounds/smartsound_TRANSPORTATION_MOTORCYCLE_Engine_Slow_Idle_Steady_01_44100_hz_mono.mp3 SubstrataRender/Sounds/bike_engine_low.mp3
650672db05d50a63c4f5acefd0e8a68035b0d76fd2fe5a02427e8d3f45f183e6 substrata resources/sounds/smartsound_TRANSPORTATION_MOTORCYCLE_Engine_Medium_Speed_Steady_01_44100hz_mono.mp3 SubstrataRender/Sounds/bike_engine_mid.mp3
920a0e597b1185f64f2e5be44df8f298008f88e85835480403de1bb34cb557aa substrata resources/sounds/tires_squeal_loop_44100.mp3 SubstrataRender/Sounds/tyre_squeal.mp3
e72bcaf8e9897c9f0efc0eabc4fd6be4488e5cf0597055cb16d7e5e5137238e6 substrata resources/elm_RT_glb_3393252396927074015.bmesh SubstrataRender/Trees/elm.bmesh
f28cdf990b4adf56caf2342e2310f8a677c36d11a5b7cabe3e7a42709e72e543 substrata resources/elm_bark_11255090336016867094.jpg SubstrataRender/Trees/elm_bark.jpg
19bc1c89a42dc1e03d8f108d83383f6b997e62d58bfc9978ebc5351203cd020e substrata resources/imposters/elm_imposters.png SubstrataRender/Trees/elm_imposters.png
7e18e3a8b69a9f38238614b1f640c2a4bf350e10870d918c977e04de97e6653c substrata resources/elm_leaf_backface.png SubstrataRender/Trees/elm_leaf.png
aba292ba2e38505929af0e7f9957fcdd4d8ae147e5a4fe57a78086ddd930d02d substrata resources/animations/Floating.subanim SubstrataTestFixtures/Fixtures/anim/Floating.subanim
1dc32b3363541a3de7dd0b097dd7ed2346de0634b8eba8d2d8444019f3113f62 substrata resources/animations/Idle.subanim SubstrataTestFixtures/Fixtures/anim/Idle.subanim
a0165df17b031e573c82166638e1acfcfca88442e5603ae3a53a524b4805d14d substrata resources/animations/Walking.subanim SubstrataTestFixtures/Fixtures/anim/Walking.subanim
5f3386e3faaecddb88ae7eb5897da380c0ec9c5c2047f43f2c68d4dab989299f substrata server_dist_resources/Waving%201.subanim SubstrataTestFixtures/Fixtures/anim/Waving_1.subanim
d8e438fe4f1d1f718314501d58d9dee92f90ee36afa9f1602aa94a9794f07da2 glare-core testfiles/basis/Mn6q_gif_6064408626532220094_lod1.basis SubstrataTestFixtures/Fixtures/basis/Mn6q_gif_6064408626532220094_lod1.basis
c6850dd6530e68223388c86a88749e5593e00e104658f12409e561a60d82af80 substrata resources/xbot.bmesh SubstrataTestFixtures/Fixtures/bmesh/xbot.bmesh
89866165680d27d12012f7a5d543eaf87da956091ec71c9b5f7135e11856076c glare-core testfiles/VRMs/meebit_09842_t_solid.vrm SubstrataTestFixtures/Fixtures/gltf/meebit_09842_t_solid.glb
06639f8cc87fd801625c9b22c602a47a7258c5c37f699b09c89f38643d90645e glare-core testfiles/gifs/porsche.gif SubstrataTestFixtures/Fixtures/images/porsche.gif
52e5e0bd479b6bde073b7ee103e9d2387774fe2790bd8f64e329cdcaca1946ab glare-core testfiles/ktx/anim_bc1_raw_mips.ktx2 SubstrataTestFixtures/Fixtures/ktx/anim_bc1_raw_mips_v2.ktx2
1153db324142fd1d5cf53de90883252b21ef2682604a7e631cf6e52312e28c7d glare-core testfiles/ktx/anim_bc1_raw_non_mult_4.ktx2 SubstrataTestFixtures/Fixtures/ktx/anim_bc1_raw_non_mult_4_v2.ktx2
37b04179ce0f22a4d92a8ded57a5d66679a238f9aca5db5c5602891bb1590d54 glare-core testfiles/ktx/anim_bc1_zstd_mips.ktx2 SubstrataTestFixtures/Fixtures/ktx/anim_bc1_zstd_mips_v2.ktx2
d1ae2a2222eced0a5f35d1d928d8d65b70570e34e895e1446ed7fd488128b69a glare-core testfiles/ktx/anim_bc1_zstd_non_square.ktx2 SubstrataTestFixtures/Fixtures/ktx/anim_bc1_zstd_non_square_v2.ktx2
0cd38fbc0493124a9d5ec1159c727ef7d4cc2e679ca2e7b1f2c7846a06af402d glare-core testfiles/ktx/anim_bc3_raw_no_mips.ktx2 SubstrataTestFixtures/Fixtures/ktx/anim_bc3_raw_no_mips_v2.ktx2
dba83eaaef1051385cbd672deb1bc78f099cc947d29624ef19d006edc35483f5 glare-core testfiles/ktx/anim_bc3_zstd_mips.ktx2 SubstrataTestFixtures/Fixtures/ktx/anim_bc3_zstd_mips_v2.ktx2
FILES
echo "Fetched $fetched files, $kept already in place."
