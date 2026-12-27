"""Writes the EXR fixtures and what the reference OpenEXR library decodes from them.

    python3 -m venv venv && venv/bin/pip install OpenEXR numpy
    venv/bin/python Tools/GoldenFixtures/make_exr.py <glare-core-checkout>

Copies a real Substrata lightmap and a sky map from glare-core, writes small synthetic images
with the compressions lightmaps and textures use, and next to each writes <name>.json: size,
compression, and the RGBA mean and sample pixels OpenEXR decodes. DWA decoding uses SIMD where it
can, so values can differ from other builds in the last bit of a half: tests compare loosely.
"""
import json, os, shutil, sys

import numpy as np
import OpenEXR

GLARE = sys.argv[1]
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "../../Packages/SubstrataKit/Sources/SubstrataTestFixtures/Fixtures/exr")
os.makedirs(OUT, exist_ok=True)


def write(name, channels, compression):
    with OpenEXR.File({"compression": compression}, channels) as f:
        f.write(os.path.join(OUT, name + ".exr"))


h, w = 300, 40
y, x = np.mgrid[0:h, 0:w]
rgb = np.stack([np.sin(x * 0.3) * 3 + 3, y / h * 5, (x * y % 7) / 7.0], axis=-1).astype(np.float32)
# Float RGB, as the lightmapper writes: DWAB (2 chunks of 256 lines) and DWAA (3 chunks of 32).
write("lightmap_dwab", {"RGB": rgb}, OpenEXR.DWAB_COMPRESSION)
write("lightmap_dwaa", {"RGB": rgb[:70]}, OpenEXR.DWAA_COMPRESSION)
# Half-float variants and the lossless compressions.
write("half_dwab", {"RGB": rgb[:16, :16].astype(np.float16)}, OpenEXR.DWAB_COMPRESSION)
write("lightmap_zip", {"RGB": rgb[:32, :32].astype(np.float16)}, OpenEXR.ZIP_COMPRESSION)
write("lightmap_piz", {"RGB": rgb[:20, :24].astype(np.float16)}, OpenEXR.PIZ_COMPRESSION)
rgba = np.concatenate([rgb[:8, :8], np.full((8, 8, 1), 0.5, np.float32)], axis=-1).astype(np.float16)
write("rgba_none", {"RGBA": rgba}, OpenEXR.NO_COMPRESSION)
write("grey_rle", {"Y": (rgb[:10, :12, 0] / 6).astype(np.float16)}, OpenEXR.RLE_COMPRESSION)
for src, name in [("testfiles/EXRs/ob_163088_lightmap.exr", "ob_163088_lightmap"),
                  ("opengl/gl_data/sky/diffuse_sky_no_sun_58_1.exr", "sky_dwab")]:
    shutil.copy(os.path.join(GLARE, src), os.path.join(OUT, name + ".exr"))

for file in sorted(os.listdir(OUT)):
    if not file.endswith(".exr"):
        continue
    path = os.path.join(OUT, file)
    with OpenEXR.File(path, separate_channels=True) as f:
        channels = {k: v.pixels.astype(np.float32) for k, v in f.channels().items()}
        compression = int(f.header()["compression"].value)
    height, width = next(iter(channels.values())).shape
    out = np.zeros((height, width, 4), np.float32)
    out[..., 3] = 1
    for i, n in enumerate("RGBA"):
        if n in channels:
            out[..., i] = channels[n]
        elif n != "A" and "Y" in channels:
            out[..., i] = channels["Y"]
    samples = []
    for k in range(12):
        sx, sy = (k * 7919) % width, (k * 104729) % height
        samples.append([sx, sy] + [float(v) for v in out[sy, sx]])
    info = {"width": width, "height": height, "compression": compression, "hasAlpha": "A" in channels,
            "mean": [float(v) for v in out.reshape(-1, 4).mean(axis=0)], "samples": samples}
    with open(path[:-4] + ".json", "w") as f:
        json.dump(info, f, indent=1)
    print(file, width, height, compression)
