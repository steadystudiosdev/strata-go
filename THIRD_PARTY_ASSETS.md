# Third-party art, sounds and test files

The MIT licence in `LICENSE` covers this project's own code and files. It does not cover what is listed here.

## Downloaded, not included

`scripts/fetch-assets.sh` downloads these from the public [Substrata](https://github.com/glaretechnologies/substrata) and [glare-core](https://github.com/glaretechnologies/glare-core) repositories. They are not in this repository, and `.gitignore` keeps them out of commits. Please don't add them.

Downloading them from there doesn't give you any extra rights to them. If you ship a build of your own, check that you are allowed to include each one, or replace it.

| Files | Where they come from | What we know |
| --- | --- | --- |
| Default avatar (`xbot.bmesh`) and movement animations (`Avatars/*.subanim`, and copies in the tests) | [Mixamo](https://www.mixamo.com), by way of Substrata | Adobe's [Mixamo FAQ](https://community.adobe.com/questions-696/mixamo-faq-licensing-royalties-ownership-eula-and-tos-589400) allows use in apps, but not passing on the raw files |
| Motorbike engine sounds (`Sounds/bike_engine_*.mp3`) | [ZapSplat](https://www.zapsplat.com), as Substrata's licence notes say | ZapSplat's [licence](https://www.zapsplat.com/license-agreement) allows use in apps, with credit for free accounts, but not passing on the sounds |
| Tyre squeal (`Sounds/tyre_squeal.mp3`) | [OpenGameArt](https://opengameart.org/content/car-tire-squeal-skid-loop), by audible-edge (Tom Haigh) | Licence not confirmed; check its page |
| Elm tree model and pictures (`Trees/`) | Substrata's `resources` | Original author not confirmed |
| Test files: a Meebit avatar, `porsche.gif`, and animated textures made from GIFs (`Mn6q_gif...basis`, `anim_bc*.ktx2`) | glare-core's `testfiles` | Original authors not confirmed. Used only in tests, never in the app |

## Included, for tests only

These are in `Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures` and never ship in the app.

**Sample models** (`gltf/`, and `bmesh/Fox_glb_...`). The `.glb` files are from the Khronos [glTF sample models](https://github.com/KhronosGroup/glTF-Sample-Assets), by way of glare-core. The `.bmesh` files are the same models converted to Substrata's format.

| Model | Licence |
| --- | --- |
| BoxAnimated, BoxInterleaved, BoxTextured, CesiumMan, RiggedSimple | Cesium, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The Cesium name and logo are trademarks and aren't covered by it |
| BoxVertexColors | [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) |
| Fox | Model by PixelMannen, CC0 1.0. Rigging and animation by @tomkranis, and conversion to glTF by @AsoboStudio and @scurest, both CC BY 4.0 |
| OrientationTest | Copyright 2018 Analytical Graphics, Inc., by Ed Mackey, CC BY 4.0 |

**Other files.** The remaining meshes, textures, voxels and EXR images are test files from Substrata and glare-core, published there under the MIT licence (`THIRD_PARTY_LICENSES-substrata.txt`), or were made by the scripts in `Tools/GoldenFixtures`. The `.json` files record what upstream's code read from each file, including those that are downloaded.

## Included in the app

- **Vehicle scripts and materials** (`SubstrataWorld/Vehicles`): Substrata's, MIT, except the hoverboard, which is ours. See the `LICENCE.txt` beside them.
- **Loading pictures** (`LoadingShot1` to `LoadingShot5`): screenshots of the public world on substrata.info, which show things its users built.
