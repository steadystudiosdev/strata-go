"""Turns a .decoded file from dump_ktx into the JSON the Swift tests read."""
import hashlib, json, sys

src, dst = sys.argv[1], sys.argv[2]
data = open(src, "rb").read()
end = data.index(b"\n")
head = data[:end].decode().split(" ")
body = data[end + 1:]

# Upstream OpenGLTextureFormat values (graphics/TextureData.h).
FORMATS = {15: "bc1RGB", 16: "bc3RGBA", 17: "bc1RGBsRGB", 18: "bc3RGBAsRGB", 19: "bc6h"}

if head[0] == "error":
    out = {"ok": False, "error": " ".join(head[1:])}
else:
    fmt, w, h, frames, duration, frame_size, size = head[1:8]
    levels = [tuple(int(x) for x in l.split(":")) for l in head[8:]]
    out = {
        "ok": True,
        "format": FORMATS[int(fmt)],
        "width": int(w), "height": int(h),
        "frameCount": int(frames), "frameDuration": float(duration),
        "frameSize": int(frame_size), "dataSize": int(size),
        "levels": [{"offset": o, "size": s} for o, s in levels],
        "dataSHA256": hashlib.sha256(body).hexdigest(),
    }
json.dump(out, open(dst, "w"), indent=1, sort_keys=True)
open(dst, "a").write("\n")
