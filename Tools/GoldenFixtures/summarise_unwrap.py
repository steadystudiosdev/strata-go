"""Turns a .unwrap file from dump_unwrap into the JSON the Swift tests read."""
import hashlib, json, struct, sys

src, dst = sys.argv[1], sys.argv[2]
data = open(src, "rb").read()
pos = 0
cases = []
while pos < len(data):
    end = data.index(b"\n", pos)
    f = data[pos:end].decode().split()
    pos = end + 1
    # transform name px py pz ax ay az angle sx sy sz side_res N patches N triangles N
    name = f[1]
    nums = [float(x) for x in f[2:12]]
    side_res, patches, triangles = int(f[13]), int(f[15]), int(f[17])
    matrix = list(struct.unpack_from("<16I", data, pos))
    pos += 64
    uvs = data[pos:pos + triangles * 3 * 8]
    pos += triangles * 3 * 8
    first = list(struct.unpack_from("<%dI" % min(24, triangles * 6), uvs, 0))
    cases.append({
        "transform": name,
        "position": nums[0:3], "axis": nums[3:6], "angle": nums[6], "scale": nums[7:10],
        "sideRes": side_res, "patches": patches, "triangleCount": triangles,
        "matrixBits": matrix,
        "uvsSHA256": hashlib.sha256(uvs).hexdigest(),
        "firstUVBits": first,
    })
json.dump({"cases": cases}, open(dst, "w"), indent=1, sort_keys=True)
