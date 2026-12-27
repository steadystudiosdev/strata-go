// Runs upstream KTXDecoder over KTX and KTX2 files and writes what it decoded, for
// build_ktx.sh: a header line (or "error <message>"), then the texture bytes.
// Files ending .ktx2 (any case) go through decodeKTX2FromBuffer, others decodeFromBuffer,
// as upstream's image loading does.
#include "graphics/KTXDecoder.h"
#include "graphics/CompressedImage.h"
#include "graphics/TextureData.h"
#include "utils/Exception.h"
#include <algorithm>
#include <cstdio>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

int main(int argc, char** argv) {
    if (argc != 3) { std::fprintf(stderr, "usage: dump_ktx out.decoded file\n"); return 1; }
    std::ifstream f(argv[2], std::ios::binary);
    std::vector<unsigned char> bytes((std::istreambuf_iterator<char>(f)), {});
    std::string path = argv[2];
    std::string lower = path;
    std::transform(lower.begin(), lower.end(), lower.begin(), ::tolower);
    const bool ktx2 = lower.size() >= 5 && lower.compare(lower.size() - 5, 5, ".ktx2") == 0;

    FILE* out = std::fopen(argv[1], "wb");
    try {
        Reference<Map2D> map = ktx2 ? KTXDecoder::decodeKTX2FromBuffer(bytes.data(), bytes.size(), nullptr)
                                    : KTXDecoder::decodeFromBuffer(bytes.data(), bytes.size(), nullptr);
        CompressedImage* image = dynamic_cast<CompressedImage*>(map.ptr());
        const TextureData& t = *image->texture_data;
        const double duration = t.num_frames > 1 ? 1.0 / t.recip_frame_duration : 0.0;
        std::fprintf(out, "ok %d %zu %zu %zu %.17g %zu %zu", (int)t.format, t.W, t.H, t.num_frames, duration, t.frame_size_B, t.mipmap_data.size());
        for (const auto& l : t.level_offsets) std::fprintf(out, " %zu:%zu", l.offset, l.level_size);
        std::fprintf(out, "\n");
        std::fwrite(t.mipmap_data.data(), 1, t.mipmap_data.size(), out);
    } catch (glare::Exception& e) {
        std::fprintf(out, "error %s\n", e.what().c_str());
    }
    std::fclose(out);
    return 0;
}
