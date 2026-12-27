// Decodes a .basis texture with upstream glare-core BasisDecoder (ETC output, as on mobile) and
// writes what it produced: the dimensions and layout as JSON, and the transcoded blocks raw
// (build_basis.sh replaces those with their SHA-256 in the JSON).
//
//   dump_basis <in.basis> <out.json> <out.raw>
#include "graphics/BasisDecoder.h"
#include "graphics/CompressedImage.h"
#include "graphics/TextureData.h"
#include "graphics/ImageMap.h"
#include "utils/Exception.h"
#include "utils/Clock.h"
#include <fstream>
#include <iterator>
#include <vector>
#include <cstdio>
#include <string>

int main(int argc, char** argv)
{
	Clock::init();
	BasisDecoder::init();
	std::ifstream in(argv[1], std::ios::binary);
	std::vector<unsigned char> data((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
	FILE* f = fopen(argv[2], "w");
	try
	{
		BasisDecoder::BasisDecoderOptions options;
		options.ETC_support = true;
		Reference<Map2D> map = BasisDecoder::decodeFromBuffer(data.data(), data.size(), nullptr, options);
		CompressedImage* im = dynamic_cast<CompressedImage*>(map.ptr());
		const TextureData& t = *im->texture_data;
		const bool alpha = t.format == OpenGLTextureFormat::Format_Compressed_ETC2_SRGBA_Uint8;
		fprintf(f, "{\n \"ok\": true,\n \"width\": %zu,\n \"height\": %zu,\n \"depth\": %zu,\n \"numFrames\": %zu,\n \"numArrayImages\": %zu,\n \"hasAlpha\": %s,\n \"levels\": [",
			t.W, t.H, t.D, t.num_frames, t.num_array_images, alpha ? "true" : "false");
		for(size_t i=0; i<t.level_offsets.size(); ++i)
			fprintf(f, "%s{\"offset\": %zu, \"size\": %zu}", i ? ", " : "", t.level_offsets[i].offset, t.level_offsets[i].level_size);
		fprintf(f, "],\n \"frameSize\": %zu,\n \"dataSize\": %zu\n}\n", t.frame_size_B, t.mipmap_data.size());
		FILE* raw = fopen(argv[3], "wb");
		fwrite(t.mipmap_data.data(), 1, t.mipmap_data.size(), raw);
		fclose(raw);
		printf("%s: ok %zux%zu, %zu levels, %zu images\n", argv[1], t.W, t.H, t.level_offsets.size(), t.D);
	}
	catch(glare::Exception& e)
	{
		fprintf(f, "{\n \"ok\": false\n}\n");
		printf("%s: error: %s\n", argv[1], e.what().c_str());
	}
	fclose(f);
	return 0;
}
