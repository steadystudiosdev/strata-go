// Runs upstream's lightmap UV unwrapping over voxel groups and writes what it produces, for
// build_unwrap.sh. Upstream's client and its lightmapper bot both mesh a voxel group with
// VoxelMeshBuilding::makeIndigoMeshForVoxelGroup, pick a lightmap size with
// WorldObject::getLightMapSideResForAABBWS, and lay out lightmap UVs with
// UVUnwrapper::build (glare-core), whose ShelfPack is compiled here with MSVC's std::sort
// (msvc_sort.h), as the bot on Windows has it.
//
// For each group (upstream's test voxel files, plus a few made here) writes into the output
// folder:
//   <name>.voxels   the voxels compressed as a server sends them;
//   <name>.unwrap   for each transform: a header line, then the object-to-world matrix
//                   (16 float32, column-major) and the lightmap UV of each triangle corner
//                   (float32 u, v), triangles in mesh order.
#include "shared/WorldObject.h"
#include "shared/VoxelMeshBuilding.h"
#include "dll/include/IndigoMesh.h"
#include "indigo/UVUnwrapper.h"
#include "physics/jscol_aabbox.h"
#include "maths/Matrix4f.h"
#include "utils/StandardPrintOutput.h"
#include "utils/Exception.h"
#include "utils/Sort.h"
#include "utils/BufferInStream.h"
#include <zstd.h>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

// WorldObject::compressVoxelGroup, decompressVoxelGroup, obToWorldMatrix and
// getLightMapSideResForAABBWS, copied verbatim by build_unwrap.sh.
#include "upstream_unwrap.inc"

static std::vector<unsigned char> readFile(const std::string& path) {
    std::ifstream f(path, std::ios::binary);
    return std::vector<unsigned char>(std::istreambuf_iterator<char>(f), {});
}

struct Transform { const char* name; double px, py, pz; float ax, ay, az, angle, sx, sy, sz; };

static const Transform transforms[] = {
    { "identity", 0, 0, 0, 0, 0, 1, 0, 1, 1, 1 },
    { "placed", 123.25, -87.5, 3.0, 0, 0, 1, 0, 0.5f, 0.5f, 0.5f },
    { "rotated", -40.0, 210.75, 1.5, 0.3f, -0.2f, 0.9f, 0.7f, 0.25f, 0.4f, 0.3f },
};

static void dump(const std::string& out, const std::string& name, VoxelGroup& group) {
    Reference<glare::SharedImmutableArray<uint8> > compressed = WorldObject::compressVoxelGroup(group);
    FILE* c = std::fopen((out + "/" + name + ".voxels").c_str(), "wb");
    std::fwrite(compressed->data(), 1, compressed->size(), c);
    std::fclose(c);

    VoxelGroup decompressed;
    WorldObject::decompressVoxelGroup(compressed->data(), compressed->size(), nullptr, decompressed);

    FILE* f = std::fopen((out + "/" + name + ".unwrap").c_str(), "wb");
    for (const Transform& t : transforms) {
        js::Vector<bool, 16> transparent;
        Reference<Indigo::Mesh> mesh = VoxelMeshBuilding::makeIndigoMeshForVoxelGroup(decompressed, 1, transparent, nullptr);

        const Matrix4f ob_to_world = obToWorldMatrix(Vec3d(t.px, t.py, t.pz), Vec3f(t.ax, t.ay, t.az), t.angle, Vec3f(t.sx, t.sy, t.sz));

        // As ModelLoading::makeModelForVoxelGroup does.
        const js::AABBox aabb_os(
            Vec4f(mesh->aabb_os.bound[0].x, mesh->aabb_os.bound[0].y, mesh->aabb_os.bound[0].z, 1.f),
            Vec4f(mesh->aabb_os.bound[1].x, mesh->aabb_os.bound[1].y, mesh->aabb_os.bound[1].z, 1.f));
        const js::AABBox aabb_ws = aabb_os.transformedAABB(ob_to_world);
        const int side_res = WorldObject::getLightMapSideResForAABBWS(aabb_ws);
        const float normed_margin = 2.f / side_res;

        StandardPrintOutput print_output;
        const UVUnwrapper::Results results = UVUnwrapper::build(*mesh, ob_to_world, print_output, normed_margin);

        const unsigned int sets = mesh->num_uv_mappings;
        std::fprintf(f, "transform %s %.17g %.17g %.17g %.9g %.9g %.9g %.9g %.9g %.9g %.9g side_res %d patches %zu triangles %zu\n",
                     t.name, t.px, t.py, t.pz, t.ax, t.ay, t.az, t.angle, t.sx, t.sy, t.sz, side_res, results.num_patches, mesh->triangles.size());
        for (int col = 0; col < 4; ++col) {
            const Vec4f c = ob_to_world.getColumn(col);
            std::fwrite(&c.x[0], 4, 4, f);
        }
        for (const Indigo::Triangle& tri : mesh->triangles) {
            for (int v = 0; v < 3; ++v) {
                const Indigo::Vec2f uv = mesh->uv_pairs[tri.uv_indices[v] * sets + (sets - 1)];
                std::fwrite(&uv.x, 4, 2, f);
            }
        }
    }
    std::fclose(f);
}

static void addBox(VoxelGroup& g, int x0, int y0, int z0, int x1, int y1, int z1, int mat) {
    for (int x = x0; x <= x1; ++x) for (int y = y0; y <= y1; ++y) for (int z = z0; z <= z1; ++z)
        g.voxels.push_back(Voxel(Vec3<int>(x, y, z), mat));
}

int main(int argc, char** argv) {
    if (argc < 2) { std::fprintf(stderr, "usage: dump_unwrap out_dir file.voxdata...\n"); return 1; }
    const std::string out = argv[1];
    for (int a = 2; a < argc; ++a) {
        std::string path = argv[a];
        std::string name = path.substr(path.find_last_of('/') + 1);
        name = name.substr(0, name.rfind('.'));
        std::vector<unsigned char> raw = readFile(path);
        VoxelGroup group;
        group.voxels.resize(raw.size() / sizeof(Voxel));
        std::memcpy(group.voxels.data(), raw.data(), group.voxels.size() * sizeof(Voxel));
        if (!group.voxels.empty()) dump(out, name, group);
    }

    // Made here: many patches of equal area, which is where the sort order shows.
    {
        // A row of separate pillars of the same size: every face rectangle has a twin.
        VoxelGroup g;
        for (int i = 0; i < 24; ++i) addBox(g, i * 2, 0, 0, i * 2, 0, 2 + (i % 3), i % 4);
        dump(out, "pillars", g);
    }
    {
        // A small house: walls with a door and windows, a floor and a stepped roof.
        VoxelGroup g;
        addBox(g, 0, 0, 0, 9, 7, 0, 0); // floor
        addBox(g, 0, 0, 1, 9, 0, 4, 1); addBox(g, 0, 7, 1, 9, 7, 4, 1);
        addBox(g, 0, 1, 1, 0, 6, 4, 1); addBox(g, 9, 1, 1, 9, 6, 4, 1);
        for (int k = 0; k < 4; ++k) addBox(g, -1 + k, -1 + k, 5 + k, 10 - k, 8 - k, 5 + k, 2);
        // Openings: remove a door and two windows.
        std::vector<Voxel> kept;
        for (const Voxel& v : g.voxels) {
            const bool door = v.pos.y == 0 && v.pos.x >= 4 && v.pos.x <= 5 && v.pos.z >= 1 && v.pos.z <= 3;
            const bool window = v.pos.y == 7 && (v.pos.x == 2 || v.pos.x == 7) && v.pos.z == 3;
            if (!door && !window) kept.push_back(v);
        }
        g.voxels.clear();
        for (const Voxel& v : kept) g.voxels.push_back(v);
        dump(out, "house", g);
    }
    {
        // Scattered voxels from a fixed generator.
        VoxelGroup g;
        uint32_t s = 12345;
        auto next = [&]() { s = s * 1664525u + 1013904223u; return s >> 8; };
        for (int i = 0; i < 400; ++i) g.voxels.push_back(Voxel(Vec3<int>((int)(next() % 16), (int)(next() % 16), (int)(next() % 8)), (int)(next() % 3)));
        dump(out, "scatter", g);
    }
    return 0;
}
