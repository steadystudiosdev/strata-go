// Loads a .glb or .vrm file with upstream glare-core FormatDecoderGLTF::loadGLBFileFromData, then
// sanitises it and turns VRM models round as the desktop client does (gui_client/ModelLoading.cpp),
// and writes what came out, for the Swift GLTFImport tests:
//
//   <out>.bmesh       the mesh, written by BatchedMesh::writeToFile (lossless zstd)
//   <out>.anim.json   its skeleton and animations, as dump_anim.cpp writes them
//   <out>.json        the materials and images
//   <out>.placement.json  with an Idle animation given: where the desktop's avatar settings
//                     stand the model (foot height after retargeting, pre_ob_to_world_matrix)
//
//   dump_gltf <out> <in.glb> [Idle.subanim]
#include "graphics/BatchedMesh.h"
#include "graphics/AnimationData.h"
#include "graphics/FormatDecoderGLTF.h"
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
static uint64_t fnv(const void* data, size_t n)
{
	const uint8_t* p = (const uint8_t*)data;
	uint64_t h = 0xcbf29ce484222325ull;
	for(size_t i=0; i<n; ++i) { h ^= p[i]; h *= 0x100000001b3ull; }
	return h;
}

// Desktop gui_client/ModelLoading.cpp rotateVRMMesh.
static void rotateVRMMesh(BatchedMesh& mesh)
{
	const BatchedMesh::VertAttribute& pos = mesh.getAttribute(BatchedMesh::VertAttribute_Position);
	if(pos.component_type != BatchedMesh::ComponentType_Float)
		throw glare::Exception("unhandled pos component type in rotateVRMMesh()");
	const size_t num_verts = mesh.numVerts();
	const size_t vert_stride_B = mesh.vertexSize();
	js::AABBox new_aabb_os = js::AABBox::emptyAABBox();
	for(size_t i=0; i<num_verts; ++i)
	{
		Vec3f v;
		std::memcpy(&v, &mesh.vertex_data[vert_stride_B * i + pos.offset_B], sizeof(Vec3f));
		const Vec3f new_v(-v.x, v.y, -v.z);
		std::memcpy(&mesh.vertex_data[vert_stride_B * i + pos.offset_B], &new_v, sizeof(Vec3f));
		new_aabb_os.enlargeToHoldPoint(new_v.toVec4fPoint());
	}
	const BatchedMesh::VertAttribute* normal_attr = mesh.findAttribute(BatchedMesh::VertAttribute_Normal);
	if(normal_attr)
	{
		if(normal_attr->component_type != BatchedMesh::ComponentType_PackedNormal)
			throw glare::Exception("unhandled normal component type in rotateVRMMesh()");
		for(size_t i=0; i<num_verts; ++i)
		{
			uint32 packed_normal;
			std::memcpy(&packed_normal, &mesh.vertex_data[vert_stride_B * i + normal_attr->offset_B], sizeof(uint32));
			Vec4f n = batchedMeshUnpackNormal(packed_normal);
			Vec4f new_n(-n[0], n[1], -n[2], 0);
			const uint32 new_packed_normal = batchedMeshPackNormal(new_n);
			std::memcpy(&mesh.vertex_data[vert_stride_B * i + normal_attr->offset_B], &new_packed_normal, sizeof(uint32));
		}
	}
	for(size_t i=0; i<mesh.animation_data.nodes.size(); ++i)
	{
		mesh.animation_data.nodes[i].inverse_bind_matrix.e[12] *= -1.f;
		mesh.animation_data.nodes[i].inverse_bind_matrix.e[14] *= -1.f;
		mesh.animation_data.nodes[i].trans = Vec4f(-mesh.animation_data.nodes[i].trans[0], mesh.animation_data.nodes[i].trans[1], -mesh.animation_data.nodes[i].trans[2], 0);
	}
	mesh.aabb_os = new_aabb_os;
}

static void writeAnim(const AnimationData& anim)
{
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
	fprintf(f, "\n],\n\"vrm\": %s", anim.vrm_data.nonNull() ? "true" : "false");
	if(anim.vrm_data.nonNull())
	{
		fprintf(f, ",\n\"vrmBones\": {");
		bool first = true;
		for(auto& it : anim.vrm_data->human_bones) { fprintf(f, "%s", first ? "" : ", "); str(it.first); fprintf(f, ": %d", it.second.node_index); first = false; }
		fprintf(f, "}");
	}
	fprintf(f, "\n}\n");
}

// Upstream names a GLB's image <base>_<hash>.<ext> in the temp folder: keep <base> and <ext>.
static void imagePath(const std::string& path)
{
	if(path.empty()) { fprintf(f, "null"); return; }
	std::string file = path.substr(path.find_last_of('/') + 1);
	const size_t dot = file.find_last_of('.');
	const std::string ext = dot == std::string::npos ? "" : file.substr(dot + 1);
	std::string base = file.substr(0, dot);
	const size_t underscore = base.find_last_of('_');
	if(underscore != std::string::npos) base = base.substr(0, underscore);
	fprintf(f, "{\"name\": "); str(base); fprintf(f, ", \"extension\": "); str(ext); fprintf(f, "}");
}

static void col3(const Colour3f& c) { fprintf(f, "["); bits(c.r); fprintf(f, ","); bits(c.g); fprintf(f, ","); bits(c.b); fprintf(f, "]"); }

// As gui_client/AnimationManager.cpp loadAnimFromStream.
static AnimationData* loadSubanim(const char* path)
{
	std::ifstream in(path, std::ios::binary);
	std::vector<uint8_t> data((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
	BufferViewInStream stream(ArrayRef<uint8>(data.data(), data.size()));
	char magic[4];
	stream.readData(magic, 4);
	AnimationData* anim = new AnimationData();
	anim->readFromStream(stream);
	anim->prepareForMultipleUse();
	return anim;
}

// gui_client/AvatarSettingsDialog.cpp loadModelIntoPreview: where the toe is before and after
// retargeting Idle, the foot height, and pre_ob_to_world_matrix (with the glTF ob_to_world of
// ModelLoading.cpp, a quarter turn about x and getScaleForMesh, which is 1 for these files).
static void writePlacement(const std::string& path, AnimationData& anim, const char* idle_path)
{
	const Vec4f original_toe_pos = anim.getNodePositionModelSpace("LeftToe_End", /*use_retarget_adjustment=*/false);
	Reference<AnimationData> idle = loadSubanim(idle_path);
	anim.loadAndRetargetAnim(*idle);
	const Vec4f new_toe_pos = anim.getNodePositionModelSpace("LeftToe_End", /*use_retarget_adjustment=*/true);
	const float foot_bottom_height = new_toe_pos[1] - 0.03f;
	const Matrix4f ob_to_world = Matrix4f::rotationMatrix(normalise(Vec4f(1, 0, 0, 0)), Maths::pi_2<float>()) * Matrix4f::scaleMatrix(1, 1, 1);
	const Matrix4f pre = Matrix4f::translationMatrix(0, 0, -1.67f - foot_bottom_height) * ob_to_world;
	FILE* g = fopen(path.c_str(), "wb");
	fprintf(g, "{\"originalToeY\": %.9g, \"retargetedToeY\": %.9g, \"footBottomHeight\": %.9g, \"preObToWorld\": [",
		original_toe_pos[1], new_toe_pos[1], foot_bottom_height);
	for(int i=0; i<16; ++i)
		fprintf(g, "%s%.9g", i ? ", " : "", pre.e[i]);
	fprintf(g, "]}\n");
	fclose(g);
	printf("%s: foot bottom height %g\n", path.c_str(), foot_bottom_height);
}

int main(int argc, char** argv)
{
	Clock::init();
	const std::string out = argv[1];
	std::ifstream in(argv[2], std::ios::binary);
	std::vector<uint8_t> data((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
	f = fopen((out + ".json").c_str(), "wb");
	try
	{
		GLTFLoadedData loaded;
		Reference<BatchedMesh> mesh = FormatDecoderGLTF::loadGLBFileFromData(data.data(), data.size(), "/base", /*write_images_to_disk=*/false,
			/*restrict_uris_to_base_dir=*/true, loaded);
		mesh->checkValidAndSanitiseMesh();
		if(mesh->animation_data.vrm_data.nonNull())
			rotateVRMMesh(*mesh);

		fprintf(f, "{\"ok\": true, \"materials\": [\n");
		for(size_t i=0; i<loaded.materials.materials.size(); ++i)
		{
			const GLTFResultMaterial& m = loaded.materials.materials[i];
			fprintf(f, "%s{\"colour\": ", i ? ",\n" : ""); col3(m.colour_factor);
			fprintf(f, ", \"alpha\": "); bits(m.alpha);
			fprintf(f, ", \"roughness\": "); bits(m.roughness);
			fprintf(f, ", \"metallic\": "); bits(m.metallic);
			fprintf(f, ", \"emissive\": "); col3(m.emissive_factor);
			fprintf(f, ", \"doubleSided\": %s", m.double_sided ? "true" : "false");
			fprintf(f, ", \"colourTexture\": "); imagePath(m.diffuse_map.path);
			fprintf(f, ", \"metallicRoughnessTexture\": "); imagePath(m.metallic_roughness_map.path);
			fprintf(f, ", \"emissiveTexture\": "); imagePath(m.emissive_map.path);
			fprintf(f, ", \"normalTexture\": "); imagePath(m.normal_map.path);
			fprintf(f, "}");
		}
		fprintf(f, "\n]}\n");
		fclose(f);

		BatchedMesh::WriteOptions options;
		options.use_compression = true;
		options.use_meshopt = false;
		mesh->writeToFile(out + ".bmesh", options);

		f = fopen((out + ".anim.json").c_str(), "wb");
		writeAnim(mesh->animation_data);
		fclose(f);
		if(argc > 3)
			writePlacement(out + ".placement.json", mesh->animation_data, argv[3]);
		printf("%s: %zu verts, %zu indices, %zu nodes, %zu animations, %zu materials\n", argv[2], mesh->numVerts(), mesh->numIndices(),
			mesh->animation_data.nodes.size(), mesh->animation_data.animations.size(), loaded.materials.materials.size());
	}
	catch(glare::Exception& e)
	{
		fprintf(f, "{\"ok\": false, \"error\": "); str(e.what()); fprintf(f, "}\n");
		fclose(f);
		printf("%s: error: %s\n", argv[2], e.what().c_str());
	}
	return 0;
}
