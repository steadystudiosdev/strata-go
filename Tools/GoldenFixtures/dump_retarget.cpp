// Retargets shared animations onto an avatar's skeleton with upstream glare-core
// AnimationData::loadAndRetargetAnim and appendAnimationData, the way gui_client/GUIClient.cpp
// sets up an avatar (Idle first, then the other movement animations appended), and writes the
// result as JSON: the nodes, joints and per-animation channels, and each animation's posed
// joint matrices at a few times. The pose loop is dump_pose.cpp's, reading each animation's own
// keyframe times and values as OpenGLEngine.cpp does once prepareForMultipleUse has moved them.
//
//   dump_retarget <out.json> <avatar.bmesh> <first.subanim> [more.subanim ...]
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

static std::vector<uint8_t> readFile(const char* path)
{
	std::ifstream in(path, std::ios::binary);
	return std::vector<uint8_t>((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
}

// As gui_client/AnimationManager.cpp loadAnimFromStream.
static AnimationData* loadSubanim(const char* path)
{
	std::vector<uint8_t> data = readFile(path);
	BufferViewInStream stream(ArrayRef<uint8>(data.data(), data.size()));
	char magic[4];
	stream.readData(magic, 4);
	AnimationData* anim = new AnimationData();
	anim->readFromStream(stream);
	anim->prepareForMultipleUse();
	return anim;
}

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

static void writeMatrix(FILE* f, const Matrix4f& m)
{
	fprintf(f, "[");
	for(int c=0; c<16; ++c) fprintf(f, "%s%.9g", c ? "," : "", m.e[c]);
	fprintf(f, "]");
}

static void writeVec(FILE* f, const Vec4f& v)
{
	fprintf(f, "[%.9g,%.9g,%.9g,%.9g]", v[0], v[1], v[2], v[3]);
}

int main(int argc, char** argv)
{
	Clock::init();
	std::vector<uint8_t> mesh_data = readFile(argv[2]);
	AnimationData anim = BatchedMesh::readFromData(mesh_data.data(), mesh_data.size(), nullptr)->animation_data;

	std::vector<AnimationData*> loaded;
	for(int i=3; i<argc; ++i)
		loaded.push_back(loadSubanim(argv[i]));
	anim.loadAndRetargetAnim(*loaded[0]);
	for(size_t i=1; i<loaded.size(); ++i)
		anim.appendAnimationData(*loaded[i]);

	FILE* f = fopen(argv[1], "wb");
	fprintf(f, "{\n\"nodes\": [\n");
	for(size_t i=0; i<anim.nodes.size(); ++i)
	{
		const AnimationNodeData& n = anim.nodes[i];
		fprintf(f, "%s{\"name\": \"%s\", \"parent\": %d, \"translation\": ", i ? ",\n" : "", n.name.c_str(), n.parent_index);
		writeVec(f, n.trans);
		fprintf(f, ", \"rotation\": ");
		writeVec(f, n.rot.v);
		fprintf(f, ", \"scale\": ");
		writeVec(f, n.scale);
		fprintf(f, ", \"inverse_bind_matrix\": ");
		writeMatrix(f, n.inverse_bind_matrix);
		fprintf(f, ", \"retarget_adjustment\": ");
		writeMatrix(f, n.retarget_adjustment);
		fprintf(f, "}");
	}
	fprintf(f, "\n],\n\"sorted_nodes\": [");
	for(size_t i=0; i<anim.sorted_nodes.size(); ++i) fprintf(f, "%s%d", i ? "," : "", anim.sorted_nodes[i]);
	fprintf(f, "],\n\"joint_nodes\": [");
	for(size_t i=0; i<anim.joint_nodes.size(); ++i) fprintf(f, "%s%d", i ? "," : "", anim.joint_nodes[i]);
	fprintf(f, "],\n\"animations\": [\n");

	const float times[] = { 0.f, 0.37f, 1.1f, 5.3f };
	for(size_t a=0; a<anim.animations.size(); ++a)
	{
		const AnimationDatum& datum = *anim.animations[a];
		const std::vector<PerAnimationNodeData>& node_data_a = anim.per_anim_node_data[a];
		const js::Vector<KeyFrameTimeInfo>& keyframe_times = !datum.m_keyframe_times.empty() ? datum.m_keyframe_times : anim.keyframe_times;
		const js::Vector<js::Vector<Vec4f, 16> >& output_data = !datum.m_output_data.empty() ? datum.m_output_data : anim.output_data;

		fprintf(f, "%s{\"name\": \"%s\", \"length\": %.9g, \"channels\": [", a ? ",\n" : "", datum.name.c_str(), datum.anim_len);
		for(size_t i=0; i<node_data_a.size(); ++i)
		{
			const PerAnimationNodeData& c = node_data_a[i];
			fprintf(f, "%s[%d,%d,%d,%d,%d,%d]", i ? "," : "", c.translation_input_accessor, c.translation_output_accessor,
				c.rotation_input_accessor, c.rotation_output_accessor, c.scale_input_accessor, c.scale_output_accessor);
		}
		fprintf(f, "],\n \"poses\": [");

		for(size_t ti=0; ti<sizeof(times)/sizeof(times[0]); ++ti)
		{
			const float time = times[ti];
			const float t = Maths::floatMod(time, datum.anim_len);
			std::vector<AnimationKeyFrameLocation> locs(keyframe_times.size());
			for(int input : datum.used_input_accessor_indices)
				locate(keyframe_times[input], t, datum.anim_len, locs[input]);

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
					trans = Maths::lerp(output_data[node_a.translation_output_accessor][l.i_0], output_data[node_a.translation_output_accessor][l.i_1], l.frac);
				}
				if(node_a.rotation_input_accessor >= 0)
				{
					const AnimationKeyFrameLocation& l = locs[node_a.rotation_input_accessor];
					rot = Quatf::nlerp(Quatf(output_data[node_a.rotation_output_accessor][l.i_0]), Quatf(output_data[node_a.rotation_output_accessor][l.i_1]), l.frac);
				}
				if(node_a.scale_input_accessor >= 0)
				{
					const AnimationKeyFrameLocation& l = locs[node_a.scale_input_accessor];
					scale = Maths::lerp(output_data[node_a.scale_output_accessor][l.i_0], output_data[node_a.scale_output_accessor][l.i_1], l.frac);
				}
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

			fprintf(f, "%s{\"time\": %.9g, \"joints\": [", ti ? ",\n  " : "\n  ", time);
			for(size_t j=0; j<anim.joint_nodes.size(); ++j)
			{
				const int node_i = anim.joint_nodes[j];
				if(j) fprintf(f, ",");
				writeMatrix(f, node_matrices[node_i] * anim.nodes[node_i].inverse_bind_matrix);
			}
			fprintf(f, "]}");
		}
		fprintf(f, "]}");
	}
	fprintf(f, "\n]\n}\n");
	fclose(f);
	printf("%s: %zu nodes, %zu joints, %zu animations\n", argv[2], anim.nodes.size(), anim.joint_nodes.size(), anim.animations.size());
	return 0;
}
