# How the Substrata iOS client uses RealityKit

Written December 2026. Measurements are from an iPhone 14 Pro Max unless it says otherwise.

## Contents

1. [Overview](#overview)
2. [RealityView setup and the frame loop](#realityview-setup-and-the-frame-loop)
3. [Entity and component tree](#entity-and-component-tree)
4. [Meshes](#meshes)
5. [Textures](#textures)
6. [Materials](#materials)
7. [Lighting, shadows and sky](#lighting-shadows-and-sky)
8. [Keeping entities and draws down](#keeping-entities-and-draws-down)
9. [Heat: baked light and resolution steps](#heat-baked-light-and-resolution-steps)
10. [Far city, terrain, trees and snow](#far-city-terrain-trees-and-snow)
11. [Avatars](#avatars)
12. [AR mode](#ar-mode)
13. [RealityKit limits we hit](#realitykit-limits-we-hit)
14. [Where the work runs, and open items](#where-the-work-runs-and-open-items)

## Overview

The client draws the Substrata world entirely through RealityKit, with no hand-written Metal render loop. RealityKit owns culling, the shadow pass, skinning, PBR shading and presentation. Our Swift code turns the server's data into RealityKit meshes, textures, materials and entities, and decides each frame what should be in the scene.

Most of the code lives in `Packages/SubstrataKit/Sources/SubstrataRender/` and `SubstrataClient/Views/World3DView.swift`.

| Layer | Who does it | Where |
| --- | --- | --- |
| Networking, object list, world settings | Our code | `WorldSession`, `SubstrataNet`, `SubstrataProtocol` |
| Decoding meshes (.bmesh, voxels, LOD chunks) and textures (Basis, KTX, EXR) | Our code, background tasks | `SubstrataAssets`, `ModelSource` |
| Building GPU resources | Our code, through RealityKit's low-level APIs | `RealityMesh` (`LowLevelMesh`), `RealityTexture` (`LowLevelTexture`) |
| Choosing what is in the scene, LOD, materials | Our code, main actor | `WorldRenderer`, `ChunkLayer`, `TerrainRenderer`, `TreeRenderer`, `AvatarRenderer` |
| Culling, shadows, shading, skinning, tone mapping, drawing | RealityKit | `RealityView` |
| Snow particle simulation | Our Metal compute kernel writing into a `LowLevelMesh` | `PrecipitationGPU` |

Metal is used directly in only three places: texture uploads (blits into `LowLevelTexture`), the snow compute kernel, and one experimental `CustomMaterial` surface shader that is not used by default.

## RealityView setup and the frame loop

One SwiftUI `RealityView` hosts both the 3D view and AR. Its `make` closure sets `content.camera = .virtual`, adds the scene's root entity, and subscribes to `SceneEvents.Update`. Its `update` closure swaps the root for the AR anchor, and `.virtual` for `.spatialTracking`, when AR is switched on.

**Camera.** A `PerspectiveCamera` entity with a 60° field of view, near plane 0.1 m and far plane 40 km, so the 20 km sky dome fits. It orbits a focus point (yaw, pitch, distance), or follows the avatar when walking.

**Coordinates.** Substrata is Z up in metres; RealityKit is Y up. `SceneSpace` maps (x, y, z) to (x, z, −y), a pure rotation, so triangle winding survives. Meshes keep their Substrata coordinates and each entity's transform turns them upright, so one `MeshResource` can be shared by many objects. Positions are `Double` in the world and `Float` in the scene, so everything is placed relative to an origin fixed where the scene first opens. A new connection starts a new scene.

**Per frame.** The `SceneEvents.Update` callback runs on the main thread, in this order:

1. Count the frame and feed the heat controller (`AdaptiveRenderScale`).
2. Spin the camera in benchmark mode.
3. Pose avatars (`AvatarRenderer.animate`).
4. Move scripted and path objects (`WorldRenderer.animate`), before walking, so a rider on the monorail moves with it.
5. Step walking and vehicles.
6. Step snow (`PrecipitationRenderer.update`, which dispatches the compute kernel).
7. Update trees (`TreeRenderer.update`, which rebuilds only after the camera moves 4 m).

Object selection is not per frame. `WorldRenderer.update` runs when the camera or focus moves, when objects arrive from the server, and when a chunk group finishes loading (`scheduleObjectsUpdate`). Everything else RealityKit does itself after the callback returns: transform propagation, culling, the shadow pass, skinning, shading, post-processing and presentation.

**Render effects.** The defaults are kept: antialiasing, HDR, tone mapping. A debug switch (`-SubstrataEffectsOff aa,hdr,blur,grain,dof`) turns them off through `content.renderingEffects`. Turning them off made no measurable difference on a hot phone.

## Entity and component tree

Everything hangs off one root entity, and the world objects make up most of it. Each subsystem owns a root entity of its own and adds or removes children under it.

```mermaid
flowchart LR
    root["Scene root<br/>World3DScene.root, added to the RealityView"]
    root --> camera["Camera<br/>PerspectiveCamera<br/>60° FOV, near 0.1 m, far 40 km"]
    root --> sun["Sun<br/>DirectionalLight<br/>4,000 lux, fixed 200 m shadow box"]
    root --> skylight["Sky light<br/>ImageBasedLightComponent<br/>ambient light for objects, chunks, terrain, near trees"]
    root --> dome["Sky dome<br/>ModelEntity, UnlitMaterial<br/>clouds painted once, tone mapping off"]
    root --> terrain["Terrain<br/>TerrainRenderer.root<br/>3 ground levels + water sheet with its own sky light"]
    root --> world["World objects<br/>WorldRenderer.root<br/>a ModelEntity per object (up to 1,500),<br/>instanced batches, ~20 chunk group entities"]
    root --> avatars["Avatars<br/>AvatarRenderer.root<br/>skinned ModelEntity, name tag, chat bubble"]
    root --> trees["Trees<br/>TreeRenderer.root<br/>near elms (shadows) + one far picture mesh"]
    root --> snow["Snow and rain<br/>PrecipitationRenderer<br/>one LowLevelMesh written by a compute kernel"]
    style world stroke-width:3px
```

The app uses only RealityKit's built-in components; there are no custom ECS `System`s. The ones that matter:

| Component | Used for |
| --- | --- |
| `ModelComponent` (via `ModelEntity`) | Every drawn thing: mesh plus one material per part. `boundsMargin` is raised on shadow casters (below). |
| `MeshInstancesComponent` + `LowLevelInstanceData` | GPU instancing of identical objects (iOS 26). |
| `DirectionalLightComponent` + `Shadow` | The sun and its shadow map. |
| `DynamicLightShadowComponent` | Turns shadow casting on or off per object. |
| `ImageBasedLightComponent` / `ImageBasedLightReceiverComponent` | The sky's ambient light, and a separate one for water. |
| `BillboardComponent` | Name tags and chat bubbles face the camera. |
| Skeleton in `MeshResource` + `ModelEntity.jointTransforms` | Avatar skinning. |

There is no `CollisionComponent` or physics. Tapping and walking use our own triangle collision world (`CollisionWorld`), filled from the same mesh data as the entities.

## Meshes

World meshes go through `LowLevelMesh`, which lets us copy a prepared vertex buffer straight in and change a mesh's parts later without rebuilding it. Only avatars use the higher-level `MeshResource.Contents` path, because RealityKit's skinning needs it.

**Vertex layout** (`RealityMesh.lowLevelMesh`), one interleaved buffer, 32 to 56 bytes a vertex:

| Offset | Attribute | Format | When |
| --- | --- | --- | --- |
| 0 | position | float3 | always |
| 12 | normal | float3 | always |
| 24 | uv0 | float2 | always |
| 32 | color | float4 | meshes with vertex colours (linearised on the CPU, as upstream's shader does) |
| 32 or 48 | uv1 | float2 | lightmapped meshes |

Indices are always `uint32`. Each `LowLevelMesh.Part` is one material's index range, with the mesh's bounds.

**Getting a mesh in:**

1. A background task decodes the `.bmesh` (zstd, quantised positions, octahedral normals), or meshes the voxels and unwraps their lightmap UVs.
2. Still in the background, `MeshData.onePartPerMaterial` regroups triangles so each material is one part, and `packVertices` interleaves the buffer.
3. On the main actor, `LowLevelMesh(descriptor:)`, then `withUnsafeMutableBytes` and `withUnsafeMutableIndices` are plain memory copies, then `MeshResource(from:)`.

**Sharing.** `MeshResource`s are cached by URL with a user count, so every copy of a model shares one GPU mesh. When the last user goes, the resource and the decoded CPU copy are released.

**Skinned objects.** Some world objects are skinned `.bmesh` files whose root bones scale by 0.01. They are posed once at load (`MeshData.posed`, animation 0 at t = 0) so they draw at the right size. Before that fix they were the giant slabs near parcel 1400.

**Changing parts at run time.** `LowLevelMesh.parts.replaceAll` is how chunk groups hide near squares and switch far squares to their thinned triangles, and how the tree pictures and snow meshes say how many quads to draw. No vertex or index data is rewritten for any of these.

**Writing vertices on the GPU.** The snow mesh is filled by a compute pass through `LowLevelMesh.replace(bufferIndex:using:)`, which hands a Metal command buffer the mesh's own `MTLBuffer`. The CPU never touches those vertices.

## Textures

Textures reach the GPU already compressed, through `LowLevelTexture` and one Metal blit per mip level, so RealityKit never decodes or re-encodes an image. `RealityTexture.resource` builds a `LowLevelTexture.Descriptor` for the format, gets a target with `low.replace(using: commandBuffer)`, blits each mip level from one `MTLBuffer`, commits, and wraps it with `TextureResource(from:)`.

| Source | Decoded to | Pixel format | Notes |
| --- | --- | --- | --- |
| Object colour textures (ETC1S `.basis`) | ASTC 4x4, by the Basis transcoder on a background task | `astc_4x4_srgb` | RGBA8 is the fallback. Mips come from the file. |
| Lightmaps (`.exr`) | Half float | `rgba16Float` | Linear, not sRGB. |
| Lightmaps (`.ktx`) | Kept as BC6H | `bc6H_rgbuFloat` | Only where the GPU supports BC, as upstream. |
| Terrain detail textures | Capped at 1,024 px | via `TextureResource.generate` | Generated from decoded images. |
| Chunk texture arrays (`.basis`, 64 x 64 layers) | RGBA8, read on the CPU only | not uploaded | Averaged into vertex colours (see chunks). |
| Avatar pictures | ASTC, others capped at 1,024 px | `astc_4x4_srgb` | Your own avatar stays full size. |

**Sampler.** Repeat in both directions, trilinear, anisotropy 4, matching upstream. Texture coordinates are flipped through the material's `textureCoordinateTransform`, not by rewriting UVs.

**Size caps.** `GPUTexture.limited(toSide:)` drops the mip levels above the cap before upload, so a 4,096 px picture capped to 1,024 px uses a sixteenth of the memory. One visitor's avatar had 13 pictures at 4,096 px, 277 MB on the GPU; capped it takes 17 MB. Object textures follow the object's LOD level (`_lod1`, `_lod2` URLs), falling back to lower levels when a file is missing.

**Lifetime.** Textures are cached by URL with a user count. When the last object using one goes, the materials that hold it are dropped from the material cache so the `TextureResource` can actually be freed. Loads for objects that left before the texture arrived are cancelled and their decoded copy is let go.

## Materials

Material choice is where most of the GPU time goes. On a cool phone every option holds 60 fps. On a throttled phone, lit PBR, every shader graph, and `CustomMaterial` all cost per pixel; only RealityKit's built-in `UnlitMaterial` stays cheap (device A/B runs, Dec 5). So the full look uses PBR and shader graphs, and the warm-phone fallback swaps to `UnlitMaterial`.

| Material | Used on | Why this one |
| --- | --- | --- |
| `PhysicallyBasedMaterial` | Most object parts, avatars, water, near-tree bark and leaves | Upstream's look: sun with shadows, sky light, gloss, emission. Built by `RealityMesh.material` from the world material's colour, roughness, metal, opacity and emission. |
| `ShaderGraphMaterial`: Lightmap.usda | Objects with a lightmap | Lit PBR surface with the lightmap as the sky's light, so the sun still lights and shadows the object. |
| `ShaderGraphMaterial`: VertexColour.usda | Meshes with vertex colours, and the far-city chunks | RealityKit's built-in materials ignore vertex colours. |
| `ShaderGraphMaterial`: Terrain.usda | The ground | Mixes sediment, grass and sand textures by weights stored in the vertex colours. |
| `ShaderGraphMaterial`: Snow.usda | Object parts that partly face up, in a world with snow on the ground | PBR look with snow over whatever faces up, by each pixel's normal. |
| `UnlitMaterial` | Sky dome, far tree pictures, snow, name tags, bubbles, and every object part when baked light is on | The only material that stays cheap when the phone is hot. Tone mapping is turned off on the sky, snow and bot badge so they show their colours exactly. |
| `CustomMaterial` | Not used by default; a measuring experiment (`-SubstrataSimpleLightCustom`) | Built for lightmaps first, but any `CustomMaterial` went over iOS's 31 texture bindings. As an unlit surface shader it was as slow as PBR. |

**How a part's material is picked** (`WorldRenderer.makeMaterial`), first match wins:

1. Baked light is on, and the part is opaque and not coloured by its vertices: `UnlitMaterial` tinted by the part's shade. Under snow cover, a part that nearly all faces up is plain white, and one that partly does takes the Snow graph.
2. The object has a lightmap and the lightmap graph has loaded: the Lightmap graph.
3. The mesh has vertex colours, not used for wind: the VertexColour graph.
4. Snow cover is on and some of the part faces up: the Snow graph (not for glowing parts).
5. Otherwise: `PhysicallyBasedMaterial`.

Glass and holograms always keep their own blended material. Alpha-cut textures (leaves, fences) use `.transparent` blending with `opacityThreshold = 0.5`, matching upstream's alpha test.

**Keeping material creation cheap.** Each property set on a new `PhysicallyBasedMaterial` makes RealityKit work out its shader again, about a third of a millisecond on a phone. So:

- New PBR materials start as a copy of a cached one with the same roughness and metal, and only the colour and texture are set.
- Finished materials are cached by look and texture, because the world reuses a few looks thousands of times.
- Shader graphs load once from the bundled `.usda` as templates and are copied per look with `setParameter`.
- A model with hundreds of parts gets materials for 4 ms, then the rest start plain and are filled in over the next frames.

**Emission.** RealityKit does not multiply an emissive colour by an emissive texture: white plus a texture glows flat white. Signs whose emission texture is their colour texture get the texture alone, which is exact for white emission. The strength is upstream's luminance times a gain of 5, matched on the McDonald's sign against desktop.

## Lighting, shadows and sky

The world is lit by one shadowed sun plus one image-based sky light that replaces RealityKit's default lighting. Both are calibrated against screenshots from the desktop client on the main world's plaza.

**Sun.** A `DirectionalLight` entity at 4,000 lux, pointed from the world settings' sun angles (theta from straight up, phi round the vertical). It sits 300 m above the focus point and looks at it, so the shadow box stays centred on the player.

**Shadows.** `DirectionalLightComponent.Shadow` with `maximumDistance` 120 m, depth bias 2, and `shadowProjection = .fixed(zNear: 1, zFar: 600, orthographicScale: 200)`. Left to fit the view, RealityKit refits the box as the camera turns and shadow edges flicker while orbiting. A fixed 200 m box doesn't.

Which objects cast is decided per entity with `DynamicLightShadowComponent`:

- Only objects at least 5 m long and within 60 m of the focus cast. Measured orbiting 1,428 objects: everything casting gave 41 fps, these limits 54.5, no shadows 56.9.
- Glass, holograms and decals never cast, as upstream.
- Chunks, far trees and instanced batches never cast. RealityKit's shadow pass ignores instance transforms, so a batch would cast one stray shadow at its origin.
- Casters get `ModelComponent.boundsMargin` of 2 km. RealityKit drops off-screen entities from the shadow pass too, so without the margin a building just out of view had its shadow blink on and off.

**Sky light.** One entity carries `ImageBasedLightComponent(source: .single(sky))`, and every lit entity gets an `ImageBasedLightReceiverComponent` pointing at it. The image is a 512 x 256 equirectangular `EnvironmentResource` we generate (`SkyLighting.skyImage`):

- The upper half is a sky less blue than it looks, matched to desktop's marble in shadow.
- The lower half is sunlit ground (bounce 2x), standing in for upstream's irradiance probes. Without it, walls facing away from the sun came out nearly black.
- It is built as BGRX, because RealityKit's conversion rejects RGBA pixel buffers.

**Sky you see.** `SkyDome` is a 20 km half-sphere drawn with `UnlitMaterial(applyPostProcessToneMap: false)`. Its 2048 x 512 picture of the sky and clouds is painted once on a background task, from upstream's cloud noise and the sun direction. Tone mapping is off, otherwise RealityKit dims an unlit white to about 0.88.

**Water reflection.** The water sheet doesn't use the world's sky light. It gets its own `ImageBasedLightComponent` built from the painted sky picture, so it mirrors the actual clouds.

## Keeping entities and draws down

RealityKit's cost on a phone is mostly per entity and per draw, not per triangle, so most of the renderer's work is about having fewer of both. A profile facing the city from parcel 1400 was draw-bound, not triangle-bound.

| Technique | What it does | Measured effect |
| --- | --- | --- |
| Object budget | At most 1,500 objects within 200 m of the focus, the nearest first | The base limit everything else sits under |
| One part per material | Merges a mesh's index ranges by material at load | Bad apple sculpture: 3,773 draws to 14; orbit frames over 25 ms down from 55 to 12 in 1,193 |
| GPU instancing | Identical objects share one entity with `MeshInstancesComponent` | Fewer entities wherever the world repeats a model |
| Server LOD chunks | Squares beyond 150 m are one merged model instead of their objects | The whole world on screen: a few hundred chunks instead of tens of thousands of objects |
| Chunk groups | 3 x 3 chunks per entity | About 20 entities instead of 125 |
| Thinned far chunks | Squares beyond 300 m draw about 20% of their triangles | World centre: 1.4 million chunk triangles was 33 fps |
| Shadow limits | Only big, near objects cast | 41 to 54.5 fps orbiting 1,428 objects |

**Instancing (iOS 26).** Objects with the same model URL and LOD level, the same materials, and the same textures arrived are grouped (`BatchKey`). Lightmapped, animated, path-driven, vehicle and shadow-casting objects keep their own entity.

For each group of two or more:

1. The objects' own entities leave the scene but are kept; their transforms say where each instance goes.
2. One batch entity takes the first member's mesh and materials.
3. `LowLevelInstanceData(instanceCount:)` is filled through `withMutableTransforms`.
4. Explicit bounds over every instance are set. Without them the batch is culled by one mesh's bounds at its origin and the objects blink out as the camera turns.

Groups are rebuilt at most twice a second, so a burst of loads is one pass.

**Level of detail.** Upstream picks a level from each object's distance to the camera. Our camera orbits a point, which would swap models on every turn. So the distance is taken as if the camera sat straight above the focus: the square root of (object to focus)² + (camera to focus)². A level only changes once the distance is 15% past the boundary. The old entity stays on screen until the new level's mesh and textures arrive.

**Main-thread time limits.** Turning loaded models into entities runs for 4 ms, then yields a frame. Finding objects in range runs on the main thread, but the sort by distance runs in the background. Switching every object's materials, for baked light, is also spread over frames: done at once it was a 140 ms frame.

## Heat: baked light and resolution steps

A cool iPhone 14 Pro Max holds 60 fps with the full look; the slowdowns come from thermal throttling, a few minutes after the phone reaches Serious. `AdaptiveRenderScale` reacts only when the phone is warm **and** slow, then gives back the full look once it cools. That follows Steady's rule (Dec 5): no frame-rate-only trigger.

**Rules.** Every frame feeds the controller, and the thermal state is read twice a second.

- It steps down when the thermal state is above Nominal and a 3-second window averages under 54 fps.
- It waits 6 s after a step, so the next window measures the new setting and not the resize hitch.
- It steps back up after 20 s cool, last step first.
- Frames over 0.5 s (the app paused) restart the window.

**The steps, in order:**

1. **Baked light at full resolution.** Every object part's material becomes an `UnlitMaterial` tinted by one of 9 shades. The shade is worked out at load on a background task (`BakedLight.shade`): the area-weighted average of how squarely its triangles face the sun, times sky 0.45 plus sun 0.75, gain 1.8. Meshes stay shared, instancing keeps working (the shade joins the batch key), and the swap runs about 4 ms a frame. Worth 9 to 12 fps when throttled.
2. **75% resolution.**
3. **60% resolution.**

Trees and snow have their own warm settings, on the same thermal signal. Near trees reach 40 m instead of 60, far trees 1.1 km instead of 2.2, and half the snowflakes are drawn.

**What baked light gives up.** Shadows on objects, reflections and gloss, and the difference between a part's sunny and shaded sides. Glass, holograms and meshes coloured by their vertices keep their lit material, because `UnlitMaterial` reads no vertex colours.

**How resolution is lowered.** RealityKit sizes its drawable itself, at the screen's native scale, so setting the Metal view's content scale does nothing. `RenderScaleModifier` lays the `RealityView` out at 75% or 60% of its space and scales it back up to fill the screen. RealityKit then draws that share of the pixels each way. Touches still arrive in full-size coordinates. AR always draws at full resolution.

**Measured** (Dec 5, thermal Serious, all at the plaza): defaults about 29 still / 34 orbit; baked light alone 35.7 / 43.0; resolution alone 35.8 / 44.4; both together 39.8 / 50.5 and 41.0 / 54.6. A cool run stayed at 60.0 / 60.0 and never switched.

## Far city, terrain, trees and snow

Each of these is a small number of large `LowLevelMesh` entities that our code rewrites or re-parts as the camera moves, rather than many small entities.

### Far city: server LOD chunks

- **What arrives.** On connect, the server sends every 128 m square of the world as one merged `.bmesh` in world coordinates. Each vertex carries a material index; the textures come as one `.basis` 2D array of 64 x 64 layers.
- **The RealityKit problem.** RealityKit can't sample texture arrays, and a chunk can use hundreds of materials. So `ChunkMesh` gives each vertex its material's colour times the average colour of its texture layer, read from the smallest mip level. The whole chunk is one opaque part, drawn with the VertexColour shader graph. From 150 m away it reads close to the real textures.
- **Grouping.** Nine chunks (3 x 3) are merged into one `LowLevelMesh` with each chunk's index range recorded. The coarse copy of each chunk (meshoptimizer's simplifier, keep 20%, at most 1.5 m error) is appended to the same index buffer over the same vertices.
- **Per update.** `parts.replaceAll` picks which index ranges to draw: full or coarse per chunk, and none for chunks within 150 m, whose objects are drawn instead. Neighbouring ranges are joined, so a whole far group is one draw.
- **No popping.** A square's objects go only after its group has loaded, and a chunk lingers briefly as you approach, while its objects load.
- Chunk entities never cast shadows. They use the sky light unless the experimental baked chunk mode is on.

### Terrain and water

- Three square grids cover the ground, finest first: 8 m quads for 1 km round the focus, 32 m for 4 km, and 128 m (or coarser) over the whole world. Each is a `ModelEntity` whose mesh leaves a hole for the finer grid and hangs a skirt to hide cracks. A grid moves only in steps of four of the next grid's squares, so they always meet.
- Heights come from the world's EXR height maps. The vegetation, sand and wetness weights go in the vertex colours, and the Terrain shader graph mixes three 1,024 px detail textures by them.
- Water is a flat `PhysicallyBasedMaterial` sheet at the world's water level, blue at opacity 0.92, receiving the separate sky-picture light so it mirrors the clouds.

### Trees

- Positions come from a port of upstream's `TerrainScattering`: same PCG random numbers, seeds and order, so trees match desktop tree for tree.
- **Near trees** (60 m; 40 m warm): the elm model, simplified, one `ModelEntity` each so they can cast shadows. The materials are lit `PhysicallyBasedMaterial` with alpha-cut leaves in 8 colour variants, with `UnlitMaterial` twins used while baked light is on.
- **Far trees** (to 2.2 km; 1.1 km warm): one `LowLevelMesh` of camera-facing quads (position plus uv, 20 bytes a vertex), with alpha-cut `UnlitMaterial` per colour group as separate parts. Each quad shows whichever of upstream's 4 pre-lit pictures suits the sun and view. The mesh is rewritten only after the camera moves 4 m; capacity grows 1.5x when needed.

### Snow and rain

- The simulation is upstream's particle field: a cube round the camera that particles wrap through, falling under gravity, buoyancy and drag. The phone uses a 24 m cube, at most 6,000 particles; default snow is about 2,200.
- A Metal compute kernel, compiled from source on first use, steps the particles and writes each flake's vertices straight into the mesh's buffer with `LowLevelMesh.replace(bufferIndex:using:)`. The main thread only fills a uniform block and commits.
- Flakes are octagons, not squares: 40% fewer blended pixels for the same look. The fade over a flake's life is a strip of pre-faded blobs in the texture, because `UnlitMaterial` has one opacity per mesh.
- The fade texture's alpha is stored un-premultiplied, because RealityKit divides premultiplied colour by alpha on load, which turned every flake into a solid disc.

### Snow on the ground (snow cover)

- A world switches it on with upstream's `SNOW_COVER_FLAG` (world settings flags, 4), separately from falling snow. `-SubstrataSnowCover always|off` and the Tuning picker override it.
- As upstream's `phong_frag_shader`, snow lies where the normal's upwards part passes 0.56 to 0.6. Moving objects, avatars, glass, holograms and decals have none.
- **Objects.** `SnowCover.lie` works out at load how much of each part faces up. Walls keep their usual material and cost nothing more; the rest use Snow.usda. The lightmap, vertex colour and terrain graphs have a `SnowAmount` input.
- **Far city.** `SnowCover.lay` whitens the chunks' vertex colours before the light is baked in, so it costs nothing to draw. Switching snow on or off builds the chunks again.
- **Drifts.** Upstream bends the normal by a noise height field. Our meshes have no tangents for that, so `SnowCover.picture` bakes the drifts' light and shade into one 24 m picture, read by world position.
- **Spray.** Riding a snowboard throws up snow (`SnowSprayEntity`), see [Snowboard.md](Snowboard.md).
- **Not drawn:** snow on trees, tracks behind snowboards, footprints, and upstream's snow sounds. Glowing parts of objects stay clear.

## Avatars

Avatars use RealityKit's own GPU skinning: we build a skinned `MeshResource` once per model, and each frame the CPU works out joint poses and hands them over through `ModelEntity.jointTransforms`.

**Building the mesh** (`SkinnedAvatar.meshResource`):

- A `MeshResource.Skeleton` holds joint names (paths from the root, as USD names them), inverse bind matrices, rest poses and parent indices.
- One `MeshResource.Part` per material carries positions, normals, uv0, indices and `JointInfluences` at 4 per vertex, tied to the skeleton by id. Each part gets its own copy of the vertices it uses.
- `MeshResource.generate(from: Contents)` builds it. This is the one place the low-level mesh API isn't used, because skinning needs the skeleton in `Contents`.
- Materials are the same `PhysicallyBasedMaterial` path as objects, from the avatar's world materials and textures.

**Per frame** (`AvatarRenderer.animate`):

1. Each avatar glides towards its latest server position and heading, and snaps once close enough so settled avatars cost nothing.
2. `AvatarAnimator` picks and blends the movement animation (idle, walk, run, fly; turning on the spot is not played yet) from movement and the server's animation flags, or plays a gesture.
3. Joint poses are sampled on the CPU. Posing runs every frame within 15 m, 20 times a second out to 40 m, and 8 times a second beyond.
4. Riders are posed seated, with the hips placed on the seat and the hands moved to the handlebars.
5. The poses go to `jointTransforms`, and RealityKit deforms the mesh on the GPU.

**Memory.** Your own avatar keeps full-size pictures. Other people's pictures are capped at 1,024 px. Beyond 150 m (back within 120 m) another person is drawn as the default xbot, and their own model and pictures are let go. Until a model loads, a stand-in figure built from generated box and sphere meshes shows.

**Tags and bubbles.** Names and chat use `MeshResource.generateText` on a plate, with `UnlitMaterial`, and `BillboardComponent` keeps them facing the camera. Bots get a small robot badge beside the name, a shared textured quad with tone mapping off.

## AR mode

AR runs inside the same `RealityView` as the 3D view, not a separate `ARView`. Switching swaps the content's root entity for an AR anchor and its camera from `.virtual` to `.spatialTracking`. Running AR as its own view crashed on the way in and out.

**Tracking.** Before switching, the app runs a `SpatialTrackingSession` configured for plane tracking only, with no scene understanding. Left to itself RealityKit also runs LiDAR scene reconstruction on phones that have it, which AR here doesn't use and which keeps more of the camera system busy. On close the session is stopped explicitly, so ARKit is paused rather than dropped while running.

**Scene.** `ARWorldScene` builds its own small world under the anchor:

- `AnchorEntity(.plane(.horizontal, classification: .any, minimumBounds: 15 cm, or 40 cm at life size))`. Any level surface counts, because waiting for ARKit to classify a floor took too long.
- Under it, a `table` entity that pinch and drag scale and turn, and a `world` entity raised so the lowest ground in the area stands on the surface.
- A separate `WorldRenderer` (up to 1,000 objects on a table, 600 at life size, within the area's radius), a separate `AvatarRenderer`, and the area's ground as a round slab of real terrain (`TerrainRenderer.patch`), or a plain plinth in a world without terrain.
- No sky light of our own: the AR world takes RealityKit's camera-based lighting.

**Modes.** Tabletop shows the parcel, streets or district around you as a round model on its slab. Life size stands the world round you at 1:1 on the floor. Real walls and furniture hide most of it, so it needs a large open space.

AR always draws at full resolution. Objects and avatars update at most twice a second, and everyone in the model moves live.

**A trap found on the phone.** A black camera feed was not our bug: Xcode's Device Hub screen sharing (`dtremotedisplayd`) takes the iPhone camera away system-wide. Keep it off while testing AR.

## RealityKit limits we hit

Most of the renderer's odd-looking choices are workarounds for one of these. Each was found on the device or in CI and is noted in the code where it applies.

| Area | What RealityKit does | What we do instead |
| --- | --- | --- |
| Custom shaders | Any `CustomMaterial` on iOS went over the 31 texture bindings ("Texture count [34] exceeds limit [31]") | Shader graphs (`.usda`), which build only what they use and also run on visionOS |
| Simulator | The lightmap graph needs 33 buffer bindings; the Simulator allows 31 | Lightmaps off in the Simulator; measure on the phone |
| Cost per pixel | When throttled, shader graphs and `CustomMaterial` cost as much as lit PBR; only `UnlitMaterial` is cheap | Baked unlit light when warm |
| Vertex colours | Built-in materials ignore them | VertexColour graph; baked light leaves those parts lit |
| Texture arrays | Materials can't sample them | Chunk textures averaged into vertex colours |
| Emission | Emissive colour is not multiplied by the emissive texture; white plus a texture glows flat white | Pass the texture alone (exact for white emission) |
| Tone mapping | `UnlitMaterial` is tone mapped by default; white draws about 0.88 | `applyPostProcessToneMap: false` on the sky, snow and badges |
| Skybox | `.skybox(EnvironmentResource(equirectangular:))` showed no sky | A dome entity, plus an `ImageBasedLightComponent` for lighting |
| Environment images | RGBA pixel buffers are rejected (error -6680) | Build the image as BGRX |
| Opacity textures | Premultiplied pixels are divided by alpha on load | Store opacity un-premultiplied |
| Shadows and instancing | The shadow pass ignores instance transforms: one stray shadow at the batch origin | Shadow casters are never instanced |
| Shadow culling | Off-screen casters are dropped from the shadow pass, so shadows blink | 2 km `boundsMargin` on casters |
| Shadow fitting | The automatic shadow box refits as the camera turns; edges flicker | Fixed 200 m orthographic projection |
| Instance culling | A batch is culled by one mesh's bounds at its origin | Explicit bounds over every instance |
| Drawable size | RealityKit sizes the drawable at native scale and ignores content scale | Lay the view out smaller and scale it up |
| Material creation | Each property set reworks the shader, about 0.33 ms on a phone | Copy cached starts; cache finished materials |
| AR tracking | Runs LiDAR scene reconstruction by default | Explicit plane-only `SpatialTrackingSession` |
| Instancing API | `MeshInstancesComponent` needs iOS 26 | Older systems keep one entity per object |
| Texture rows | `LowLevelMesh` texture coordinates read rows from the bottom | v = 1 − row fraction in generated meshes |

## Where the work runs, and open items

All decoding and heavy preparation runs on background tasks; the main thread only chooses, copies buffers in, and places entities; the GPU does the drawing. On a cool phone the main thread limits flying through new areas. On a hot phone the per-pixel shading is the limit.

```mermaid
flowchart TB
    subgraph server["Server"]
        s1["Object stream<br/>objects, avatars, chat,<br/>world settings, chunk list"]
        s2["Resources<br/>.bmesh models, .basis textures,<br/>lightmaps, height maps"]
        s3["LOD chunks<br/>merged 128 m squares<br/>with 64 x 64 texture arrays"]
    end
    subgraph background["Background tasks (CPU)"]
        b1["Decode<br/>meshes, voxels, chunks<br/>one part per material"]
        b2["Textures<br/>Basis to ASTC, EXR, KTX<br/>mips over the cap dropped"]
        b3["Prepare<br/>pack vertices, baked shades,<br/>thin chunks, paint clouds"]
    end
    subgraph main["Main thread (CPU)"]
        m1["Choose<br/>objects in range, LOD,<br/>chunk parts near or far"]
        m2["Build<br/>LowLevelMesh, textures,<br/>entities, 4 ms a frame"]
        m3["Animate<br/>avatar joints, scripts,<br/>trees, heat controller"]
    end
    subgraph gpu["GPU"]
        g1["RealityKit<br/>culling, shadow map,<br/>skinning, instancing"]
        g2["Shading<br/>PBR, shader graphs, unlit,<br/>tone mapping, upscaling"]
        g3["Our compute<br/>snow kernel writes flakes<br/>straight into a mesh buffer"]
    end
    server --> background --> main --> gpu
    style g2 stroke-width:3px
```

Open items in the renderer, as of this commit:

- `processUpdatingComponents` inside RealityKit took about 25% of main-thread time in the whole-world profile; the cause is unknown.
- Lightmapped meshes can't also use vertex colours; the lightmap graph doesn't read them yet.
- Tinted emission with a texture loses its tint, and separate emission textures aren't loaded yet.
- Water is a flat sheet with a sky reflection, not upstream's refraction and absorption.
- Snow ignores the sun and sky light, colour change over a particle's life, and per-world particle textures.
- Far trees pick the nearest of the 4 pre-lit pictures per tree, where upstream blends two per pixel.
- iPad layout is on hold until there is a test iPad; visionOS would need shader graphs only (already the case) and its own scene setup.
