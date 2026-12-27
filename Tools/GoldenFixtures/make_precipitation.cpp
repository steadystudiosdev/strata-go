// Writes upstream WorldSettings records with precipitation (serialisation version 9), with
// upstream's own WorldSettings.cpp and ParticleParams serialisation. See build_precipitation.sh.
#include <shared/WorldSettings.h>
#include <utils/BufferOutStream.h>
#include <cstdio>
#include <string>

static void writeFile(const std::string& dir, const char* name, const BufferOutStream& s)
{
	const std::string path = dir + "/" + name;
	FILE* f = std::fopen(path.c_str(), "wb");
	if(!f) { std::perror(path.c_str()); std::exit(1); }
	std::fwrite(s.buf.data(), 1, s.buf.size(), f);
	std::fclose(f);
}

int main(int argc, char** argv)
{
	if(argc < 2) { std::fprintf(stderr, "usage: make_precipitation <out dir>\n"); return 1; }
	const std::string out = argv[1];
	{
		// Upstream's default precipitation (light snow), switched on.
		WorldSettings ws;
		ws.flags = WorldSettings::PRECIPITATION_ENABLED_FLAG;
		BufferOutStream s;
		ws.writeToStream(s);
		writeFile(out, "world_settings_snow_default.bin", s);
	}
	{
		// Rain-like settings with every field away from its default, and a texture.
		WorldSettings ws;
		ws.flags = WorldSettings::PRECIPITATION_ENABLED_FLAG | WorldSettings::USE_SPAWN_POINT_FLAG;
		ws.spawn_point = Vec3d(1, 2, 3);
		ParticleParams& p = ws.precipitation_particle_params;
		p.num_particles = 50000;
		p.emit_radius = 15.f;
		p.velocity = Vec3f(0.5f, -0.25f, -8.f);
		p.velocity_spread = 0.1f;
		p.buoyancy = 0.2f;
		p.drag = 0.5f;
		p.min_life = 2.f;
		p.max_life = 4.f;
		p.start_radius = 0.01f;
		p.end_radius = 0.03f;
		p.start_albedo = Vec3f(0.6f, 0.7f, 0.8f);
		p.end_albedo = Vec3f(0.5f, 0.6f, 0.7f);
		p.start_alpha = 0.5f;
		p.end_alpha = 0.25f;
		p.start_emission_colour = Vec3f(0.1f, 0.2f, 0.3f);
		p.end_emission_colour = Vec3f(0.f, 0.f, 0.1f);
		p.start_luminance = 100.f;
		p.end_luminance = 10.f;
		p.texture_url = "raindrop_png_123.png";
		BufferOutStream s;
		ws.writeToStream(s);
		writeFile(out, "world_settings_rain.bin", s);
	}
	return 0;
}
