"""Turns a .decoded file from dump_voxels into the JSON the Swift tests read."""
import hashlib, json, struct, sys

src, dst = sys.argv[1], sys.argv[2]
data = open(src, "rb").read()
pos = 0

def line():
    global pos
    end = data.index(b"\n", pos)
    text = data[pos:end].decode()
    pos = end + 1
    return text

def take(n):
    global pos
    chunk = data[pos:pos + n]
    pos += n
    return chunk

out = {}
head = line()
if head == "empty":
    out["voxelCount"] = 0
else:
    count = int(head.split()[1])
    voxels = take(16 * count)
    out["voxelCount"] = count
    out["voxelsSHA256"] = hashlib.sha256(voxels).hexdigest()
    mats = [struct.unpack_from("<i", voxels, 16 * i + 12)[0] for i in range(count)]
    out["materialCount"] = max(mats) + 1
    meshes = []
    while pos < len(data):
        parts = line().split(" ", 3)
        if parts[0] == "error":
            meshes.append({"subsample": int(parts[1]), "transparent0": parts[2] == "1", "error": parts[3]})
            continue
        f = line_parts = parts[0:3] + parts[3].split()
        sub, tr, nv, nt = int(f[1]), f[2] == "1", int(f[3]), int(f[4])
        aabb = [float(x) for x in f[5:11]]
        positions = take(12 * nv)
        tris = take(16 * nt)
        meshes.append({
            "subsample": sub, "transparent0": tr,
            "vertexCount": nv, "triangleCount": nt,
            "aabbMin": aabb[0:3], "aabbMax": aabb[3:6],
            "positionsSHA256": hashlib.sha256(positions).hexdigest(),
            "trianglesSHA256": hashlib.sha256(tris).hexdigest(),
        })
    out["meshes"] = meshes

json.dump(out, open(dst, "w"), indent=1, sort_keys=True)
open(dst, "a").write("\n")
