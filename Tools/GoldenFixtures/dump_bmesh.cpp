// Reads a .bmesh file with upstream BatchedMesh::readFromData and writes what it decoded in a
// simple little-endian form, which summarise_bmesh.py turns into the JSON the Swift tests read.
//
//   dump_bmesh <out.decoded> <in.bmesh>
#include "graphics/BatchedMesh.h"
#include "utils/Exception.h"
#include "utils/Clock.h"
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iterator>
#include <vector>
#include <string>

static void u32(FILE* f, uint32_t v) { fwrite(&v, 4, 1, f); }
static void u64(FILE* f, uint64_t v) { fwrite(&v, 8, 1, f); }
static void f32(FILE* f, float v) { fwrite(&v, 4, 1, f); }

int main(int argc, char** argv)
{
	Clock::init();
	// argv: out_path in_path
	std::ifstream in(argv[2], std::ios::binary);
	std::vector<uint8_t> data((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
	FILE* f = fopen(argv[1], "wb");
	try
	{
		Reference<BatchedMesh> m = BatchedMesh::readFromData(data.data(), data.size(), nullptr);
		u32(f, 1); // ok
		u32(f, (uint32_t)m->vert_attributes.size());
		for(auto& a : m->vert_attributes) { u32(f, a.type); u32(f, a.component_type); u32(f, (uint32_t)a.offset_B); }
		u32(f, (uint32_t)m->batches.size());
		for(auto& b : m->batches) { u32(f, b.indices_start); u32(f, b.num_indices); u32(f, b.material_index); }
		u32(f, m->index_type);
		u64(f, m->index_data.size()); fwrite(m->index_data.data(), 1, m->index_data.size(), f);
		u64(f, m->vertex_data.size()); fwrite(m->vertex_data.data(), 1, m->vertex_data.size(), f);
		for(int c=0; c<3; ++c) f32(f, m->aabb_os.min_[c]);
		for(int c=0; c<3; ++c) f32(f, m->aabb_os.max_[c]);
		f32(f, m->uv0_scale); f32(f, m->uv1_scale);
		u32(f, (uint32_t)m->animation_data.nodes.size());
		u32(f, (uint32_t)m->animation_data.animations.size());
		// Upstream's own sanity check, run after the data is written since it may fix up weights.
		uint32_t valid = 1;
		try { m->checkValidAndSanitiseMesh(); } catch(glare::Exception&) { valid = 0; }
		u32(f, valid);
		printf("%s: ok, %zu verts, %zu indices, %zu anim nodes\n", argv[2], m->numVerts(), m->numIndices(), m->animation_data.nodes.size());
	}
	catch(glare::Exception& e)
	{
		u32(f, 0);
		printf("%s: error: %s\n", argv[2], e.what().c_str());
	}
	fclose(f);
	return 0;
}
