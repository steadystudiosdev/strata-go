// Runs upstream voxel code over raw voxel files and writes what it produces, for
// build_voxels.sh. For each input <name>.voxdata (upstream's raw dump: x, y, z, material as
// int32s per voxel), writes into the output folder:
//   <name>.voxels   the voxels compressed by upstream WorldObject::compressVoxelGroup, as a
//                   server sends them in a world object;
//   <name>.decoded  for each case: a header line, then the mesh from upstream
//                   VoxelMeshBuilding::makeIndigoMeshForVoxelGroup (positions as float32 x, y,
//                   z; triangles as uint32 v0, v1, v2, material).
#include "shared/WorldObject.h"
#include "shared/VoxelMeshBuilding.h"
#include "dll/include/IndigoMesh.h"
#include "utils/Sort.h"
#include "utils/BufferInStream.h"
#include "utils/Exception.h"
#include <zstd.h>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

// WorldObject::compressVoxelGroup and decompressVoxelGroup, copied verbatim by build_voxels.sh.
#include "upstream_voxels.inc"

static std::vector<unsigned char> readFile(const std::string& path) {
    std::ifstream f(path, std::ios::binary);
    return std::vector<unsigned char>(std::istreambuf_iterator<char>(f), {});
}

int main(int argc, char** argv) {
    if (argc < 3) { std::fprintf(stderr, "usage: dump_voxels out_dir file.voxdata...\n"); return 1; }
    const std::string out = argv[1];
    for (int a = 2; a < argc; ++a) {
        std::string path = argv[a];
        std::string name = path.substr(path.find_last_of('/') + 1);
        name = name.substr(0, name.rfind('.'));
        std::vector<unsigned char> raw = readFile(path);

        VoxelGroup group;
        group.voxels.resize(raw.size() / sizeof(Voxel));
        std::memcpy(group.voxels.data(), raw.data(), group.voxels.size() * sizeof(Voxel));

        FILE* dec = std::fopen((out + "/" + name + ".decoded").c_str(), "wb");
        if (group.voxels.empty()) {
            std::fprintf(dec, "empty\n");
            std::fclose(dec);
            continue;
        }

        Reference<glare::SharedImmutableArray<uint8> > compressed = WorldObject::compressVoxelGroup(group);
        FILE* c = std::fopen((out + "/" + name + ".voxels").c_str(), "wb");
        std::fwrite(compressed->data(), 1, compressed->size(), c);
        std::fclose(c);

        VoxelGroup decompressed;
        WorldObject::decompressVoxelGroup(compressed->data(), compressed->size(), nullptr, decompressed);
        std::fprintf(dec, "voxels %zu\n", decompressed.voxels.size());
        std::fwrite(decompressed.voxels.data(), sizeof(Voxel), decompressed.voxels.size(), dec);

        struct Case { int subsample; bool transparent0; };
        const Case cases[] = { {1, false}, {2, false}, {4, false}, {1, true} };
        for (const Case& k : cases) {
            js::Vector<bool, 16> transparent;
            if (k.transparent0) transparent.push_back(true);
            try {
                Reference<Indigo::Mesh> mesh = VoxelMeshBuilding::makeIndigoMeshForVoxelGroup(decompressed, k.subsample, transparent, nullptr);
                std::fprintf(dec, "mesh %d %d %zu %zu %.9g %.9g %.9g %.9g %.9g %.9g\n", k.subsample, (int)k.transparent0,
                             mesh->vert_positions.size(), mesh->triangles.size(),
                             mesh->aabb_os.bound[0].x, mesh->aabb_os.bound[0].y, mesh->aabb_os.bound[0].z,
                             mesh->aabb_os.bound[1].x, mesh->aabb_os.bound[1].y, mesh->aabb_os.bound[1].z);
                for (const Indigo::Vec3f& v : mesh->vert_positions) std::fwrite(&v.x, 4, 3, dec);
                for (const Indigo::Triangle& t : mesh->triangles) {
                    uint32 w[4] = { t.vertex_indices[0], t.vertex_indices[1], t.vertex_indices[2], t.tri_mat_index };
                    std::fwrite(w, 4, 4, dec);
                }
            } catch (glare::Exception& e) {
                std::fprintf(dec, "error %d %d %s\n", k.subsample, (int)k.transparent0, e.what());
            }
        }
        std::fclose(dec);
    }
    return 0;
}
