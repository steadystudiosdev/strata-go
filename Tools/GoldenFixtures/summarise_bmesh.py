"""Turns dump_bmesh output into the JSON the Swift BatchedMesh tests compare against.

    python3 summarise_bmesh.py <in.decoded> <out.json>

The vertex and index data are recorded as SHA-256 hashes, to keep the fixtures small.
"""
import hashlib, json, struct, sys

def summarise(b):
    o = 0
    def take(fmt):
        nonlocal o
        v = struct.unpack_from(fmt, b, o); o += struct.calcsize(fmt)
        return v if len(v) > 1 else v[0]
    def blob():
        nonlocal o
        n = take('<Q'); d = b[o:o + n]; o += n
        return d
    if take('<I') == 0:
        return {"ok": False}
    attributes = [dict(zip(("type", "componentType", "offset"), take('<3I'))) for _ in range(take('<I'))]
    batches = [dict(zip(("indicesStart", "numIndices", "materialIndex"), take('<3I'))) for _ in range(take('<I'))]
    index_type = take('<I')
    index_data, vertex_data = blob(), blob()
    aabb_min, aabb_max = list(take('<3f')), list(take('<3f'))
    uv0_scale, uv1_scale = take('<2f')
    nodes, animations = take('<2I')
    valid = take('<I') != 0
    return dict(ok=True, attributes=attributes, batches=batches, indexType=index_type,
                indexDataSize=len(index_data), indexDataSHA256=hashlib.sha256(index_data).hexdigest(),
                vertexDataSize=len(vertex_data), vertexDataSHA256=hashlib.sha256(vertex_data).hexdigest(),
                aabbMin=aabb_min, aabbMax=aabb_max, uv0Scale=uv0_scale, uv1Scale=uv1_scale,
                hasAnimation=nodes > 0 or animations > 0, valid=valid)

with open(sys.argv[1], 'rb') as f:
    result = summarise(f.read())
with open(sys.argv[2], 'w') as f:
    json.dump(result, f, indent=1)
    f.write('\n')
