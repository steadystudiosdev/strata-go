// Poses an animated skeleton at a few times, the way glare-core opengl/OpenGLEngine.cpp
// (ComputeAnimatedObJointMatricesTask) does for a single animation with no transition and no
// procedural changes, and writes each node's object-space transform as JSON. OpenGLEngine.cpp
// can't be compiled here, so its keyframe search and matrix build are copied below; the maths
// (Quatf::nlerp, toMatrix, Matrix4f, Maths::floatMod) is glare-core's own.
//
//   dump_pose <out.json> <in.subanim | in.bmesh>
#include "graphics/BatchedMesh.h"
#include "graphics/AnimationData.h"
#include "utils/BufferViewInStream.h"
#include "utils/Exception.h"
#include "utils/Clock.h"
#include "maths/mathstypes.h"
#include <algorithm>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iterator>
#include <vector>

static void locate(const KeyFrameTimeInfo& k, float t, float anim_len, AnimationKeyFrameLocation& loc)
{
	if(k.equally_spaced && (k.t_back == anim_len))
	{
		if(t < k.t_0) { loc.i_0 = 0; loc.i_1 = 0; loc.frac = 0; return; }
		const float t_minus_t_0 = t - k.t_0;
		int index = (int)(t_minus_t_0 * k.recip_spacing);
		const float frac = (t_minus_t_0 - (float)index * k.spacing) * k.recip_spacing;
		if(index >= k.times_size) index = 0;
		int next_index = index + 1;
		if(next_index >= k.times_size) next_index = 0;
		loc.i_0 = index; loc.i_1 = next_index; loc.frac = frac;
		return;
	}
	const std::vector<float>& time_vals = k.times;
	if(k.times_size <= 1) { loc.i_0 = 0; loc.i_1 = 0; loc.frac = 0; return; }
	auto res = std::upper_bound(time_vals.begin(), time_vals.end(), t);
	int next_index = (int)(res - time_vals.begin());
	int index = next_index - 1;
	next_index = myMin(next_index, k.times_size - 1);
	if(index < 0) { loc.i_0 = 0; loc.i_1 = 0; loc.frac = 0; return; }
	const float index_time = time_vals[index];
	float frac = (t - index_time) / (time_vals[next_index] - index_time);
	if(!(frac >= 0 && frac <= 1)) frac = 0;
	loc.i_0 = index; loc.i_1 = next_index; loc.frac = frac;
}

int main(int argc, char** argv)
{
	Clock::init();
	std::ifstream in(argv[2], std::ios::binary);
	std::vector<uint8_t> data((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
	AnimationData anim;
	const std::string path = argv[2];
	if(path.size() > 8 && path.substr(path.size() - 8) == ".subanim")
	{
		BufferViewInStream stream(ArrayRef<uint8>(data.data(), data.size()));
		char magic[4];
		stream.readData(magic, 4);
		anim.readFromStream(stream);
	}
	else
		anim = BatchedMesh::readFromData(data.data(), data.size(), nullptr)->animation_data;

	FILE* f = fopen(argv[1], "wb");
	fprintf(f, "[\n");
	const float times[] = { 0.f, 0.37f, 1.1f, 5.3f, -0.6f };
	bool first = true;
	for(size_t a=0; a<anim.animations.size(); ++a)
	for(float time : times)
	{
		const AnimationDatum& datum = *anim.animations[a];
		const std::vector<PerAnimationNodeData>& node_data_a = anim.per_anim_node_data[a];
		const float t = Maths::floatMod(time, datum.anim_len);
		std::vector<AnimationKeyFrameLocation> locs(anim.keyframe_times.size());
		for(int input : datum.used_input_accessor_indices)
			locate(anim.keyframe_times[input], t, datum.anim_len, locs[input]);

		std::vector<Matrix4f> node_matrices(anim.nodes.size());
		for(size_t n=0; n<anim.sorted_nodes.size(); ++n)
		{
			const int node_i = anim.sorted_nodes[n];
			const AnimationNodeData& node_data = anim.nodes[node_i];
			const PerAnimationNodeData& node_a = node_data_a[node_i];
			Vec4f trans = node_data.trans;
			Quatf rot = node_data.rot;
			Vec4f scale = node_data.scale;
			if(node_a.translation_input_accessor >= 0)
			{
				const AnimationKeyFrameLocation& l = locs[node_a.translation_input_accessor];
				trans = Maths::lerp(anim.output_data[node_a.translation_output_accessor][l.i_0], anim.output_data[node_a.translation_output_accessor][l.i_1], l.frac);
			}
			if(node_a.rotation_input_accessor >= 0)
			{
				const AnimationKeyFrameLocation& l = locs[node_a.rotation_input_accessor];
				rot = Quatf::nlerp(Quatf(anim.output_data[node_a.rotation_output_accessor][l.i_0]), Quatf(anim.output_data[node_a.rotation_output_accessor][l.i_1]), l.frac);
			}
			if(node_a.scale_input_accessor >= 0)
			{
				const AnimationKeyFrameLocation& l = locs[node_a.scale_input_accessor];
				scale = Maths::lerp(anim.output_data[node_a.scale_output_accessor][l.i_0], anim.output_data[node_a.scale_output_accessor][l.i_1], l.frac);
			}
			// The final blend with transition 0, as upstream does it.
			trans = Maths::lerp(trans, trans, 0.f);
			rot = Quatf::nlerp(rot, rot, 0.f);
			const Matrix4f rot_mat = rot.toMatrix();
			const Matrix4f TRS(
				rot_mat.getColumn(0) * copyToAll<0>(scale),
				rot_mat.getColumn(1) * copyToAll<1>(scale),
				rot_mat.getColumn(2) * copyToAll<2>(scale),
				setWToOne(trans));
			node_matrices[node_i] = (node_data.parent_index == -1) ? TRS : (node_matrices[node_data.parent_index] * node_data.retarget_adjustment * TRS);
		}

		fprintf(f, "%s{\"animation\": %zu, \"time\": %.9g, \"nodes\": [", first ? "" : ",\n", a, time);
		first = false;
		for(size_t i=0; i<node_matrices.size(); ++i)
		{
			fprintf(f, "%s[", i ? "," : "");
			for(int c=0; c<16; ++c) fprintf(f, "%s%.9g", c ? "," : "", node_matrices[i].e[c]);
			fprintf(f, "]");
		}
		fprintf(f, "]}");
	}
	fprintf(f, "\n]\n");
	fclose(f);
	printf("%s: posed %zu animations\n", argv[2], anim.animations.size());
	return 0;
}
