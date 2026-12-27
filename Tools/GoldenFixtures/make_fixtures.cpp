/*=====================================================================
make_fixtures.cpp
-----------------
Writes golden wire-format fixtures using the upstream Substrata and
glare-core serialisation code, so the Swift codec can be checked
byte for byte against the real C++ implementation.

This tool is the only place upstream C++ is compiled. Nothing here
ships in the app. See README.md in this folder for how to build it.

Every fixture mirrors how the upstream client (gui_client/ClientThread.cpp)
or server (server/WorkerThread.cpp) writes the same bytes.
=====================================================================*/
#include <cstring> // MessageUtils.h uses std::memcpy without including it.
#include <shared/Protocol.h>
#include <shared/MessageUtils.h>
#include <shared/WorldSettings.h>
#include <shared/WorldDetails.h>
#include <shared/UID.h>
#include <shared/UserID.h>
#include <shared/ProtocolStructs.h>
#include <utils/SocketBufferOutStream.h>
#include <utils/TimeStamp.h>
#include <maths/vec3.h>

#include <cstdio>
#include <string>
#include <vector>

#include <shared/ParcelID.h>
#include <utils/RandomAccessOutStream.h>
#include <maths/vec2.h>
#include <maths/Matrix2.h>
#include <graphics/colour3.h>
#include <memory>
#include <zstd.h>


// ---- Stand-ins for WorldMaterial, WorldObject and Parcel ----
// Only the fields the network writers use, with upstream's names and types. The writers
// themselves are copied verbatim from upstream into upstream_writers.inc by build.sh.
// URLString comes from shared/URLString.h.


struct ScalarVal
{
	ScalarVal() : val(0.f) {}
	explicit ScalarVal(float v) : val(v) {}
	float val;
	URLString texture_url;
};

struct WorldMaterial
{
	Colour3f colour_rgb = Colour3f(0.85f);
	URLString colour_texture_url;
	Colour3f emission_rgb = Colour3f(0.f);
	URLString emission_texture_url;
	URLString normal_map_url;
	ScalarVal roughness = ScalarVal(0.5f);
	ScalarVal metallic_fraction = ScalarVal(0.f);
	ScalarVal opacity = ScalarVal(1.f);
	Matrix2f tex_matrix = Matrix2f(1, 0, 0, -1);
	float emission_lum_flux_or_lum = 0;
	uint32 flags = 0;
};

struct StubVec4f { float x[4]; };
struct StubAABBox { StubVec4f min_, max_; };

struct StubCompressedVoxels
{
	std::vector<uint8> bytes;
	size_t size() const { return bytes.size(); }
	const uint8* data() const { return bytes.data(); }
	size_t dataSizeBytes() const { return bytes.size(); }
};

struct WorldObject
{
	enum ObjectType
	{
		ObjectType_Generic = 0, ObjectType_Hypercard = 1, ObjectType_VoxelGroup = 2, ObjectType_Spotlight = 3,
		ObjectType_WebView = 4, ObjectType_Video = 5, ObjectType_Text = 6, ObjectType_Portal = 7,
		ObjectType_Seat = 8, ObjectType_GearItem = 9, ObjectType_Splat = 10
	};

	struct SpotLightTypeData { float cone_start_angle; float cone_end_angle; };
	struct SeatTypeData { float upper_leg_angle; float lower_leg_angle; float upper_arm_angle; float lower_arm_angle; };
	struct GearItemTypeData { uint64 gear_item_id; };
	union TypeData
	{
		SpotLightTypeData spotlight_data;
		SeatTypeData seat_data;
		GearItemTypeData gear_item_data;
		TypeData() noexcept : spotlight_data() {}
	} type_data;

	UID uid;
	ObjectType object_type = ObjectType_Generic;
	URLString model_url;
	std::vector<std::shared_ptr<WorldMaterial>> materials;
	URLString lightmap_url;
	std::string script;
	std::string content;
	URLString target_url;
	URLString audio_source_url;
	float audio_volume = 1;
	Vec3d pos = Vec3d(0.0);
	Vec3f axis = Vec3f(0, 0, 1);
	float angle = 0;
	Vec3f scale = Vec3f(1.f);
	TimeStamp created_time;
	TimeStamp last_modified_time;
	UserID creator_id;
	uint32 flags = 0;
	std::string creator_name;
	StubAABBox aabb_os = { {{0, 0, 0, 1}}, {{1, 1, 1, 1}} };
	int max_model_lod_level = 0;
	std::shared_ptr<StubCompressedVoxels> compressed_voxels;
	float mass = 50, friction = 0.5f, restitution = 0.2f;
	uint32 physics_owner_id = std::numeric_limits<uint32>::max();
	double last_physics_ownership_change_global_time = 0;
	Vec3f centre_of_mass_offset_os = Vec3f(0.f);
	uint32 chunk_batch0_start = 0, chunk_batch0_end = 0, chunk_batch1_start = 0, chunk_batch1_end = 0;
	UID group_id = UID::invalidUID();

	void writeToNetworkStream(RandomAccessOutStream& stream) const;
};

struct Parcel
{
	ParcelID id;
	UserID owner_id;
	TimeStamp created_time;
	std::string description;
	std::vector<UserID> admin_ids;
	std::vector<UserID> writer_ids;
	std::vector<ParcelID> child_parcel_ids;
	bool all_writeable = false;
	Vec2d verts[4];
	Vec2d zbounds;
	std::vector<uint32> parcel_auction_ids;
	uint32 flags = 0;
	Vec3d spawn_point = Vec3d(0.0);
	std::string title;
	std::string owner_name;
	std::vector<std::string> admin_names;
	std::vector<std::string> writer_names;
};

// Avatar (shared/Avatar.h) and GearItems (shared/GearItem.h). A GearItem's own fields are not
// decoded by the Swift client: it keeps equipped gear as the raw length-prefixed block, so the
// stand-in writes a few arbitrary bytes per item.
struct StubMatrix4f { float e[16]; };

struct AvatarSettings
{
	URLString model_url;
	std::vector<std::shared_ptr<WorldMaterial>> materials;
	StubMatrix4f pre_ob_to_world_matrix = {{1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1}};
};

struct GearItem
{
	uint64 id = 0;
	void writeToStream(RandomAccessOutStream& stream) const { stream.writeUInt64(id); stream.writeStringLengthFirst(std::string("hat")); }
};

struct GearItems
{
	std::vector<std::shared_ptr<GearItem>> items;
	void writeToStream(RandomAccessOutStream& stream) const;
};

struct SingleGestureSettings
{
	std::string friendly_name;
	URLString anim_URL;
	uint32 flags = 0;
	float anim_duration = 0;
	void writeToStream(RandomAccessOutStream& stream) const;
};

struct GestureSettings
{
	std::vector<SingleGestureSettings> gesture_settings;
	void writeToStream(RandomAccessOutStream& stream) const;
};

struct Avatar
{
	UID uid;
	std::string name;
	Vec3d pos = Vec3d(0.0);
	Vec3f rotation = Vec3f(0.f);
	AvatarSettings avatar_settings;
	uint32 flags = 0;
	GearItems equipped_gear;
};

#include "upstream_writers.inc"


static Avatar sampleAvatar()
{
	Avatar a;
	a.uid = UID(42);
	a.name = "Zoë";
	a.pos = Vec3d(10.5, -20.25, 1.75);
	a.rotation = Vec3f(0.f, 0.25f, 1.5f);
	a.avatar_settings.model_url = "xbot_glb_3242545562312850498.bmesh";
	auto mat = std::make_shared<WorldMaterial>();
	mat->colour_rgb = Colour3f(0.2f, 0.4f, 0.6f);
	mat->colour_texture_url = "skin_png_123.png";
	a.avatar_settings.materials.push_back(mat);
	a.avatar_settings.materials.push_back(std::make_shared<WorldMaterial>());
	for(int i=0; i<16; ++i) a.avatar_settings.pre_ob_to_world_matrix.e[i] = 0.f;
	// Y-up to Z-up, as the default avatar uses.
	a.avatar_settings.pre_ob_to_world_matrix.e[0] = 1.f;
	a.avatar_settings.pre_ob_to_world_matrix.e[6] = 1.f;
	a.avatar_settings.pre_ob_to_world_matrix.e[9] = -1.f;
	a.avatar_settings.pre_ob_to_world_matrix.e[15] = 1.f;
	a.flags = 1; // CHATBOT_FLAG
	auto gear = std::make_shared<GearItem>();
	gear->id = 777;
	a.equipped_gear.items.push_back(gear);
	return a;
}


static std::string out_dir;


static void writeFile(const std::string& name, const SocketBufferOutStream& s)
{
	const std::string path = out_dir + "/" + name;
	FILE* f = std::fopen(path.c_str(), "wb");
	if(!f) { std::fprintf(stderr, "could not open %s\n", path.c_str()); std::exit(1); }
	if(!s.buf.empty())
		std::fwrite(s.buf.data(), 1, s.buf.size(), f);
	std::fclose(f);
	std::printf("wrote %s (%zu bytes)\n", name.c_str(), s.buf.size());
}


static SocketBufferOutStream newStream()
{
	return SocketBufferOutStream(SocketBufferOutStream::DontUseNetworkByteOrder);
}


int main(int argc, char** argv)
{
	if(argc < 2) { std::fprintf(stderr, "usage: make_fixtures <out_dir>\n"); return 1; }
	out_dir = argv[1];

	// ---- Handshake: client to server (ClientThread::doRun) ----
	{
		SocketBufferOutStream s = newStream();
		s.writeUInt32(Protocol::CyberspaceHello);
		s.writeUInt32(Protocol::CyberspaceProtocolVersion);
		s.writeUInt32(Protocol::ConnectionTypeUpdates);
		s.writeStringLengthFirst(std::string(""));
		writeFile("client_hello_main_world.bin", s);
	}
	{
		SocketBufferOutStream s = newStream();
		s.writeUInt32(Protocol::CyberspaceHello);
		s.writeUInt32(Protocol::CyberspaceProtocolVersion);
		s.writeUInt32(Protocol::ConnectionTypeUpdates);
		s.writeStringLengthFirst(std::string("Zoë's world"));
		writeFile("client_hello_named_world.bin", s);
	}
	{
		SocketBufferOutStream s = newStream();
		s.writeUInt32(Protocol::STREAMING_COMPRESSED_OBJECT_SUPPORT | Protocol::SENDS_USER_MOVED_CHATBOT_MSGS);
		writeFile("client_capabilities.bin", s);
	}

	// ---- Handshake: server to client (WorkerThread::doRun) ----
	{
		SocketBufferOutStream s = newStream();
		s.writeUInt32(Protocol::CyberspaceHello);
		s.writeUInt32(Protocol::ClientProtocolOK);
		s.writeUInt32(Protocol::CyberspaceProtocolVersion);
		s.writeUInt32(Protocol::OBJECT_TEXTURE_BASISU_SUPPORT | Protocol::TERRAIN_DETAIL_MAPS_BASISU_SUPPORT | Protocol::OPTIMISED_MESH_SUPPORT | Protocol::TEXTURE_BC13_KTX2_SUPPORT);
		s.writeInt32(Protocol::OPTIMISED_MESH_VERSION);
		writeToStream(UID(1234567890123ull), s);
		writeFile("server_handshake_ok.bin", s);
	}
	{
		SocketBufferOutStream s = newStream();
		s.writeUInt32(Protocol::CyberspaceHello);
		s.writeUInt32(Protocol::ClientProtocolTooOld);
		s.writeStringLengthFirst(std::string("Sorry, your Substrata client is too old. Please download and install an updated client from https://substrata.info/."));
		writeFile("server_handshake_too_old.bin", s);
	}

	// ---- Framed messages (MessageUtils::initPacket / updatePacketLengthField) ----
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::TimeSyncMessage);
		s.writeDouble(1732867200.125);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_time_sync.bin", s);
	}
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::PingMessage);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_ping.bin", s);
	}
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::PongMessage);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_pong.bin", s);
	}
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::ChatMessageID);
		s.writeStringLengthFirst(std::string("Steady"));
		s.writeStringLengthFirst(std::string("hello from iOS 👋"));
		writeToStream(UID(42), s);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_chat.bin", s);
	}
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::InfoMessageID);
		s.writeStringLengthFirst(std::string("Welcome to Substrata"));
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_info.bin", s);
	}
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::ErrorMessageID);
		s.writeStringLengthFirst(std::string("Something went wrong"));
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_error.bin", s);
	}
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::ServerAdminMessageID);
		s.writeStringLengthFirst(std::string("Server going down for reboot in 5 minutes"));
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_server_admin.bin", s);
	}
	{
		WorldSettings ws;
		TerrainSpecSection a;
		a.x = 0; a.y = 0;
		a.heightmap_URL = "heightmap_0_0.exr";
		a.mask_map_URL = "mask_0_0.png";
		a.tree_mask_map_URL = "trees_0_0.png";
		TerrainSpecSection b;
		b.x = -1; b.y = 2;
		b.heightmap_URL = "heightmap_m1_2.exr";
		b.mask_map_URL = "";
		b.tree_mask_map_URL = "";
		ws.terrain_spec.section_specs.push_back(a);
		ws.terrain_spec.section_specs.push_back(b);
		for(int i=0; i<4; ++i)
		{
			ws.terrain_spec.detail_col_map_URLs[i] = "col_" + std::to_string(i) + ".png";
			ws.terrain_spec.detail_height_map_URLs[i] = (i == 3) ? "" : "height_" + std::to_string(i) + ".png";
			ws.terrain_spec.detail_normal_map_URLs[i] = "normal_" + std::to_string(i) + ".png";
		}
		ws.terrain_spec.terrain_section_width_m = 8192;
		ws.terrain_spec.water_z = -4.5f;
		ws.terrain_spec.flags = 1;
		ws.terrain_spec.default_terrain_z = -2.f;
		ws.terrain_spec.terrain_height_scale = 1.5f;
		ws.sun_theta = 0.75f;
		ws.sun_phi = 1.25f;
		ws.fog_settings.layer_0_A = 0.001f;
		ws.fog_settings.layer_0_scale_height = 300.f;
		ws.fog_settings.layer_1_A = 0.0005f;
		ws.fog_settings.layer_1_scale_height = 2000.f;
		ws.flags = 3;
		ws.spawn_point = Vec3d(10.5, -20.25, 1.75);

		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::WorldSettingsInitialSendMessage);
		ws.writeToStream(s);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_world_settings_initial.bin", s);
	}
	{
		WorldDetails d;
		d.owner_id = UserID(7);
		d.created_time = TimeStamp(1700000000ull);
		d.name = "Steady's world";
		d.description = "A test world.\nSecond line.";

		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::WorldDetailsInitialSendMessage);
		d.writeToNetworkStream(s);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_world_details_initial.bin", s);
	}
	{
		// AvatarTransformUpdate as the server sends it (see WorkerThread, AvatarTransformUpdate handling).
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::AvatarTransformUpdate);
		writeToStream(UID(99), s);
		writeToStream(Vec3d(1.0, 2.0, 3.0), s);
		writeToStream(Vec3f(0.1f, 0.2f, 0.3f), s);
		s.writeUInt32(5);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_avatar_transform_update.bin", s);
	}
	{
		// AvatarCreated, AvatarIsHere and AvatarFullUpdate all carry writeAvatarToNetworkStream.
		const uint32 types[] = { Protocol::AvatarCreated, Protocol::AvatarIsHere, Protocol::AvatarFullUpdate };
		const char* names[] = { "msg_avatar_created.bin", "msg_avatar_is_here.bin", "msg_avatar_full_update.bin" };
		for(int i=0; i<3; ++i)
		{
			SocketBufferOutStream s = newStream();
			MessageUtils::initPacket(s, types[i]);
			writeAvatarToNetworkStream(sampleAvatar(), s);
			MessageUtils::updatePacketLengthField(s);
			writeFile(names[i], s);
		}
	}
	{
		// An older server's AvatarCreated: no flags and no gear (upstream readers treat both as optional).
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::AvatarCreated);
		const Avatar a = sampleAvatar();
		writeToStream(a.uid, s);
		s.writeStringLengthFirst(a.name);
		writeToStream(a.pos, s);
		writeToStream(a.rotation, s);
		writeAvatarSettingsToStream(a.avatar_settings, s);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_avatar_created_old.bin", s);
	}
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::AvatarDestroyed);
		writeToStream(UID(42), s);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_avatar_destroyed.bin", s);
	}
	{
		// CreateAvatar as gui_client/GUIClient.cpp sends it on connect, before logging in:
		// a default Avatar with only uid, position and rotation set.
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::CreateAvatar);
		Avatar a;
		a.uid = UID(42);
		a.pos = Vec3d(1.0, 2.0, 3.5);
		a.rotation = Vec3f(0.f, 1.25f, 0.5f);
		writeAvatarToNetworkStream(a, s);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_create_avatar.bin", s);
	}
	{
		// The chat line a client sends (GUIClient::sendChatMessage): just the text.
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::ChatMessageID);
		s.writeStringLengthFirst(std::string("hello from the phone 👋"));
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_chat_send.bin", s);
	}

	// ---- Accounts (Phase 3). Client side as gui_client/GUIClient.cpp writes them,
	//      server side as server/WorkerThread.cpp writes them. ----
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::LogInMessage);
		s.writeStringLengthFirst(std::string("steady"));
		s.writeStringLengthFirst(std::string("p@ssw0rd é"));
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_log_in.bin", s);
	}
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::LogOutMessage);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_log_out.bin", s);
	}
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::SignUpMessage);
		s.writeStringLengthFirst(std::string("newuser"));
		s.writeStringLengthFirst(std::string("newuser@example.com"));
		s.writeStringLengthFirst(std::string("hunter22"));
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_sign_up.bin", s);
	}
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::LoggedOutMessageID);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_logged_out.bin", s);
	}
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::SignedUpMessageID);
		writeToStream(UserID(1234), s);
		s.writeStringLengthFirst(std::string("newuser"));
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_signed_up.bin", s);
	}
	{
		// LoggedInMessageID as server/WorkerThread.cpp writes it: user id, username, avatar
		// settings, user flags, gesture settings, equipped gear.
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::LoggedInMessageID);
		writeToStream(UserID(7), s);
		s.writeStringLengthFirst(std::string("steady"));
		const Avatar a = sampleAvatar();
		writeAvatarSettingsToStream(a.avatar_settings, s);
		s.writeUInt32(0x2); // user flags
		GestureSettings gestures;
		SingleGestureSettings wave;
		wave.friendly_name = "Wave";
		wave.anim_URL = "Waving_glb_123.subanim";
		wave.flags = 1;
		wave.anim_duration = 2.5f;
		gestures.gesture_settings.push_back(wave);
		gestures.writeToStream(s);
		a.equipped_gear.writeToStream(s);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_logged_in.bin", s);
	}

	// ---- World objects and parcels (Phase 4). Server side as server/Server.cpp and
	//      server/WorkerThread.cpp write them, client queries as gui_client/GUIClient.cpp does. ----
	auto material = [](Colour3f colour, const char* texture) {
		auto m = std::make_shared<WorldMaterial>();
		m->colour_rgb = colour;
		m->colour_texture_url = texture;
		return m;
	};

	WorldObject generic;
	generic.uid = UID(1001);
	generic.object_type = WorldObject::ObjectType_Generic;
	generic.model_url = "cube_bmesh_3423423.bmesh";
	generic.materials.push_back(material(Colour3f(0.8f, 0.2f, 0.1f), "brick_9876.jpg"));
	{
		auto m = material(Colour3f(0.1f, 0.3f, 0.9f), "");
		m->emission_rgb = Colour3f(1.f, 0.5f, 0.25f);
		m->emission_texture_url = "glow_1.png";
		m->normal_map_url = "normals_2.png";
		m->roughness = ScalarVal(0.3f);
		m->roughness.texture_url = "rough_3.png";
		m->metallic_fraction = ScalarVal(0.9f);
		m->opacity = ScalarVal(0.75f);
		m->tex_matrix = Matrix2f(2, 0, 0, -2);
		m->emission_lum_flux_or_lum = 1000.f;
		m->flags = 0x5;
		generic.materials.push_back(m);
	}
	generic.lightmap_url = "lightmap_55.ktx2";
	generic.script = "<script><rotation>0 0 1</rotation></script>";
	generic.content = "Hello, Substrata";
	generic.target_url = "sub://substrata.info/?x=1&y=2";
	generic.audio_source_url = "";
	generic.audio_volume = 0.8f;
	generic.pos = Vec3d(10.5, -20.25, 3.0);
	generic.axis = Vec3f(0, 0, 1);
	generic.angle = 0.5f;
	generic.scale = Vec3f(1.f, 2.f, 3.f);
	generic.created_time = TimeStamp(1700000000);
	generic.last_modified_time = TimeStamp(1700001000);
	generic.creator_id = UserID(7);
	generic.flags = 0x4;
	generic.creator_name = "steady";
	generic.aabb_os = { {{-0.5f, -0.5f, 0.f, 1}}, {{0.5f, 0.5f, 1.f, 1}} };
	generic.max_model_lod_level = 2;
	generic.mass = 10.f;
	generic.friction = 0.6f;
	generic.restitution = 0.3f;
	generic.physics_owner_id = 42;
	generic.last_physics_ownership_change_global_time = 12345.5;
	generic.centre_of_mass_offset_os = Vec3f(0.f, 0.f, 0.1f);
	generic.chunk_batch0_start = 1; generic.chunk_batch0_end = 2; generic.chunk_batch1_start = 3; generic.chunk_batch1_end = 4;
	generic.group_id = UID(77);
	{
		// The reply to QueryObjectsInAABB and QueryObjects (WorkerThread.cpp).
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::ObjectInitialSend);
		generic.writeToNetworkStream(s);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_object_initial_send_generic.bin", s);
	}
	{
		WorldObject voxels;
		voxels.uid = UID(1002);
		voxels.object_type = WorldObject::ObjectType_VoxelGroup;
		voxels.materials.push_back(material(Colour3f(0.5f, 0.5f, 0.5f), ""));
		voxels.pos = Vec3d(-100.0, 50.0, 0.0);
		voxels.created_time = TimeStamp(1600000000);
		voxels.last_modified_time = TimeStamp(1600000000);
		voxels.creator_id = UserID(3);
		voxels.creator_name = "builder";
		voxels.compressed_voxels = std::make_shared<StubCompressedVoxels>();
		voxels.compressed_voxels->bytes = { 0x28, 0xb5, 0x2f, 0xfd, 1, 2, 3, 4, 5, 6 };
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::ObjectCreated);
		voxels.writeToNetworkStream(s);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_object_created_voxels.bin", s);
	}
	{
		WorldObject light;
		light.uid = UID(1003);
		light.object_type = WorldObject::ObjectType_Spotlight;
		light.model_url = "spotlight_1.bmesh";
		light.pos = Vec3d(1.0, 2.0, 5.0);
		light.created_time = TimeStamp(1650000000);
		light.last_modified_time = TimeStamp(1650000500);
		light.creator_id = UserID(7);
		light.creator_name = "steady";
		light.type_data.spotlight_data.cone_start_angle = 0.25f;
		light.type_data.spotlight_data.cone_end_angle = 0.5f;
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::ObjectFullUpdate);
		light.writeToNetworkStream(s);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_object_full_update_spotlight.bin", s);
	}
	{
		WorldObject seat;
		seat.uid = UID(1004);
		seat.object_type = WorldObject::ObjectType_Seat;
		seat.model_url = "chair_9.bmesh";
		seat.created_time = TimeStamp(1650000000);
		seat.last_modified_time = TimeStamp(1650000000);
		seat.creator_id = UserID(8);
		seat.creator_name = "sitter";
		seat.type_data.seat_data = { 1.5f, 1.25f, 2.5f, 0.125f };
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::ObjectInitialSend);
		seat.writeToNetworkStream(s);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_object_initial_send_seat.bin", s);
	}
	{
		// Server.cpp, when an object is deleted.
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::ObjectDestroyed);
		writeToStream(UID(1001), s);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_object_destroyed.bin", s);
	}
	{
		// Server.cpp, when an object moves.
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::ObjectTransformUpdate);
		writeToStream(UID(1001), s);
		writeToStream(Vec3d(11.0, -21.0, 3.5), s);
		writeToStream(Vec3f(0, 1, 0), s);
		s.writeFloat(1.25f);
		writeToStream(Vec3f(2.f, 2.f, 2.f), s);
		s.writeUInt32(9); // last_transform_update_avatar_uid
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_object_transform_update.bin", s);
	}

	Parcel parcel;
	parcel.id = ParcelID(12);
	parcel.owner_id = UserID(7);
	parcel.created_time = TimeStamp(1600000000);
	parcel.description = "A parcel by the water.";
	parcel.admin_ids = { UserID(7), UserID(8) };
	parcel.writer_ids = { UserID(9) };
	parcel.child_parcel_ids = {};
	parcel.all_writeable = true;
	parcel.verts[0] = Vec2d(10, 20);
	parcel.verts[1] = Vec2d(30, 20);
	parcel.verts[2] = Vec2d(30, 50);
	parcel.verts[3] = Vec2d(10, 50);
	parcel.zbounds = Vec2d(-1, 10);
	parcel.parcel_auction_ids = { 3, 4 };
	parcel.flags = 0x1;
	parcel.spawn_point = Vec3d(20, 35, 1);
	parcel.title = "Waterfront";
	parcel.owner_name = "steady";
	parcel.admin_names = { "steady", "helper" };
	parcel.writer_names = { "writer" };

	Parcel plain;
	plain.id = ParcelID(13);
	plain.owner_id = UserID(1);
	plain.created_time = TimeStamp(1500000000);
	plain.verts[0] = Vec2d(-5.5, -5.5);
	plain.verts[1] = Vec2d(5.5, -5.5);
	plain.verts[2] = Vec2d(5.5, 5.5);
	plain.verts[3] = Vec2d(-5.5, 5.5);
	plain.zbounds = Vec2d(0, 20);
	plain.owner_name = "admin";
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::ParcelCreated);
		writeParcelToNetworkStream(parcel, s, Protocol::CyberspaceProtocolVersion);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_parcel_created.bin", s);
	}
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::ParcelFullUpdate);
		writeParcelToNetworkStream(plain, s, Protocol::CyberspaceProtocolVersion);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_parcel_full_update.bin", s);
	}
	{
		// The reply to QueryParcels (WorkerThread.cpp).
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::ParcelList);
		s.writeUInt64(2);
		writeParcelToNetworkStream(parcel, s, Protocol::CyberspaceProtocolVersion);
		writeParcelToNetworkStream(plain, s, Protocol::CyberspaceProtocolVersion);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_parcel_list.bin", s);
	}
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::ParcelDestroyed);
		writeToStream(ParcelID(12), s);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_parcel_destroyed.bin", s);
	}

	// Compressed initial sends. The server builds these from framed sub-messages and compresses
	// them with ZSTD_compress at the default level (WorkerThread.cpp compressWithZstd).
	auto zstdCompress = [](const SocketBufferOutStream& in) {
		std::vector<uint8> out(ZSTD_compressBound(in.buf.size()));
		const size_t n = ZSTD_compress(out.data(), out.size(), in.buf.data(), in.buf.size(), ZSTD_CLEVEL_DEFAULT);
		if(ZSTD_isError(n)) { std::fprintf(stderr, "zstd failed\n"); std::exit(1); }
		out.resize(n);
		return out;
	};
	{
		// ParcelInitialSendCompressed, sent on connect (WorkerThread::sendPerWorldInitialDataToClient):
		// zstd of framed ParcelCreated messages.
		SocketBufferOutStream subs = newStream();
		for(const Parcel* p : { &parcel, &plain })
		{
			SocketBufferOutStream m = newStream();
			MessageUtils::initPacket(m, Protocol::ParcelCreated);
			writeParcelToNetworkStream(*p, m, Protocol::CyberspaceProtocolVersion);
			MessageUtils::updatePacketLengthField(m);
			subs.writeData(m.buf.data(), m.buf.size());
		}
		const std::vector<uint8> compressed = zstdCompress(subs);
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::ParcelInitialSendCompressed);
		s.writeData(compressed.data(), compressed.size());
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_parcel_initial_send_compressed.bin", s);
	}
	{
		// ObjectInitialSendCompressed, the answer to QueryObjectsInAABB when the client has
		// STREAMING_COMPRESSED_OBJECT_SUPPORT: header, uint64 decompressed size, then zstd of
		// framed ObjectInitialSend messages.
		WorldObject seat2 = generic;
		seat2.uid = UID(1005);
		seat2.object_type = WorldObject::ObjectType_Seat;
		seat2.type_data.seat_data = { 1.f, 1.f, 2.f, 0.f };
		SocketBufferOutStream subs = newStream();
		for(const WorldObject* ob : { &generic, &seat2 })
		{
			SocketBufferOutStream m = newStream();
			MessageUtils::initPacket(m, Protocol::ObjectInitialSend);
			ob->writeToNetworkStream(m);
			MessageUtils::updatePacketLengthField(m);
			subs.writeData(m.buf.data(), m.buf.size());
		}
		const std::vector<uint8> compressed = zstdCompress(subs);
		SocketBufferOutStream s = newStream();
		const uint32 header[2] = { Protocol::ObjectInitialSendCompressed, (uint32)(8 + 8 + compressed.size()) };
		s.writeData(header, sizeof(header));
		s.writeUInt64(subs.buf.size());
		s.writeData(compressed.data(), compressed.size());
		writeFile("msg_object_initial_send_compressed.bin", s);
	}

	// Client queries, as GUIClient.cpp writes them.
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::QueryObjectsInAABB);
		writeToStream<double>(Vec3d(1.5, 2.5, 1.8), s); // camera position
		s.writeFloat(-400.f); s.writeFloat(-400.f); s.writeFloat(-400.f);
		s.writeFloat(600.f); s.writeFloat(600.f); s.writeFloat(600.f);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_query_objects_in_aabb.bin", s);
	}
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::QueryObjects);
		writeToStream<double>(Vec3d(250.0, -10.0, 2.0), s); // camera position
		s.writeUInt32(2); // number of cells
		s.writeInt32(1); s.writeInt32(-1); s.writeInt32(0);
		s.writeInt32(2); s.writeInt32(-1); s.writeInt32(0);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_query_objects.bin", s);
	}
	{
		SocketBufferOutStream s = newStream();
		MessageUtils::initPacket(s, Protocol::QueryParcels);
		MessageUtils::updatePacketLengthField(s);
		writeFile("msg_query_parcels.bin", s);
	}

	return 0;
}
