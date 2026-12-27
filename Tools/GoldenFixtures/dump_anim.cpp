// Reads animation data with upstream glare-core AnimationData::readFromStream and writes what it
// decoded as JSON, for the Swift AnimationData tests. Floats are written as their bit patterns
// (hex), so the comparison is exact.
//
//   dump_anim <out.json> <in.subanim | in.bmesh>
#include "graphics/BatchedMesh.h"
#include "graphics/AnimationData.h"
#include "utils/BufferViewInStream.h"
#include "utils/Exception.h"
#include "utils/Clock.h"
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iterator>
#include <vector>
#include <string>

static FILE* f;
static void bits(float v) { uint32_t b; std::memcpy(&b, &v, 4); fprintf(f, "\"%08x\"", b); }
static void vec4(const float* v) { fprintf(f, "["); for(int i=0; i<4; ++i) { if(i) fprintf(f, ","); bits(v[i]); } fprintf(f, "]"); }
static void str(const std::string& s)
{
	fputc('"', f);
	for(char c : s) { if(c == '"' || c == '\\') fputc('\\', f); fputc(c, f); }
	fputc('"', f);
}
// FNV-1a over the bytes of a float array.
static uint64_t fnv(const void* data, size_t n)
{
	const uint8_t* p = (const uint8_t*)data;
	uint64_t h = 0xcbf29ce484222325ull;
	for(size_t i=0; i<n; ++i) { h ^= p[i]; h *= 0x100000001b3ull; }
	return h;
}

int main(int argc, char** argv)
{
	Clock::init();
	std::ifstream in(argv[2], std::ios::binary);
	std::vector<uint8_t> data((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
	f = fopen(argv[1], "wb");
	AnimationData anim;
	try
	{
		const std::string path = argv[2];
		if(path.size() > 8 && path.substr(path.size() - 8) == ".subanim")
		{
			BufferViewInStream stream(ArrayRef<uint8>(data.data(), data.size()));
			char magic[4];
			stream.readData(magic, 4);
			if(std::memcmp(magic, "SUBA", 4) != 0) throw glare::Exception("bad magic");
			anim.readFromStream(stream);
		}
		else
		{
			Reference<BatchedMesh> m = BatchedMesh::readFromData(data.data(), data.size(), nullptr);
			anim = m->animation_data;
		}
	}
	catch(glare::Exception& e)
	{
		fprintf(f, "{\"error\": "); str(e.what()); fprintf(f, "}\n");
		fclose(f);
		printf("%s: error: %s\n", argv[2], e.what().c_str());
		return 0;
	}

	fprintf(f, "{\n\"nodes\": [\n");
	for(size_t i=0; i<anim.nodes.size(); ++i)
	{
		const AnimationNodeData& n = anim.nodes[i];
		fprintf(f, "%s{\"name\": ", i ? ",\n" : ""); str(n.name);
		fprintf(f, ", \"parent\": %d, \"translation\": ", n.parent_index); vec4(&n.trans.x[0]);
		fprintf(f, ", \"rotation\": "); vec4(&n.rot.v.x[0]);
		fprintf(f, ", \"scale\": "); vec4(&n.scale.x[0]);
		fprintf(f, ", \"inverseBind\": [");
		for(int c=0; c<16; ++c) { if(c) fprintf(f, ","); bits(n.inverse_bind_matrix.e[c]); }
		fprintf(f, "]}");
	}
	fprintf(f, "\n],\n\"sortedNodes\": [");
	for(size_t i=0; i<anim.sorted_nodes.size(); ++i) fprintf(f, "%s%d", i ? "," : "", anim.sorted_nodes[i]);
	fprintf(f, "],\n\"jointNodes\": [");
	for(size_t i=0; i<anim.joint_nodes.size(); ++i) fprintf(f, "%s%d", i ? "," : "", anim.joint_nodes[i]);
	fprintf(f, "],\n\"keyframeTimes\": [\n");
	for(size_t i=0; i<anim.keyframe_times.size(); ++i)
	{
		const KeyFrameTimeInfo& k = anim.keyframe_times[i];
		fprintf(f, "%s{\"count\": %zu, \"fnv\": \"%016llx\", \"equallySpaced\": %s", i ? ",\n" : "", k.times.size(),
			(unsigned long long)fnv(k.times.data(), k.times.size() * 4), k.equally_spaced ? "true" : "false");
		if(k.equally_spaced) { fprintf(f, ", \"spacing\": "); bits(k.spacing); fprintf(f, ", \"recipSpacing\": "); bits(k.recip_spacing); }
		fprintf(f, "}");
	}
	fprintf(f, "\n],\n\"outputData\": [\n");
	for(size_t i=0; i<anim.output_data.size(); ++i)
	{
		const auto& v = anim.output_data[i];
		fprintf(f, "%s{\"count\": %zu, \"fnv\": \"%016llx\"", i ? ",\n" : "", v.size(), (unsigned long long)fnv(v.data(), v.size() * 16));
		if(v.size() > 0) { fprintf(f, ", \"first\": "); vec4(&v[0].x[0]); }
		fprintf(f, "}");
	}
	fprintf(f, "\n],\n\"animations\": [\n");
	for(size_t i=0; i<anim.animations.size(); ++i)
	{
		const AnimationDatum& a = *anim.animations[i];
		fprintf(f, "%s{\"name\": ", i ? ",\n" : ""); str(a.name);
		fprintf(f, ", \"length\": "); bits(a.anim_len);
		fprintf(f, ", \"usedInputs\": [");
		for(size_t z=0; z<a.used_input_accessor_indices.size(); ++z) fprintf(f, "%s%d", z ? "," : "", a.used_input_accessor_indices[z]);
		fprintf(f, "], \"channels\": [");
		for(size_t z=0; z<a.raw_per_anim_node_data.size(); ++z)
		{
			const PerAnimationNodeData& c = a.raw_per_anim_node_data[z];
			fprintf(f, "%s[%d,%d,%d,%d,%d,%d]", z ? "," : "", c.translation_input_accessor, c.translation_output_accessor,
				c.rotation_input_accessor, c.rotation_output_accessor, c.scale_input_accessor, c.scale_output_accessor);
		}
		fprintf(f, "]}");
	}
	fprintf(f, "\n],\n\"vrm\": %s\n}\n", anim.vrm_data.nonNull() ? "true" : "false");
	fclose(f);
	printf("%s: %zu nodes, %zu animations\n", argv[2], anim.nodes.size(), anim.animations.size());
	return 0;
}
