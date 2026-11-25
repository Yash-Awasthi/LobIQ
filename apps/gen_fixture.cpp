// Writes a synthetic ITCH day as a zstd-compressed BinaryFILE stream, for test fixtures.
// Usage: gen_fixture <seed> <symbols> <messages> <out.zst>

#include <zstd.h>

#include <cstdio>
#include <cstdlib>
#include <vector>

#include "feed/itch.hpp"
#include "sources/random_flow.hpp"
#include "args.hpp"

int main(int argc, char** argv) {
    // The same shape as every other tool: an unknown option is refused by name (scripts/apps_shape.sh).
    constexpr const char* usage = "usage: gen_fixture <seed> <symbols> <messages> <out.zst>";
    if (!lobiq::app::known_options(argc, argv, {}, usage)) return 2;
    if (argc != 5) {
        std::fprintf(stderr, "usage: gen_fixture <seed> <symbols> <messages> <out.zst>\n");
        return 2;
    }
    std::vector<std::uint8_t> raw;
    lobiq::sources::RandomFlow flow(std::strtoull(argv[1], nullptr, 10),
                                  static_cast<std::uint16_t>(std::atoi(argv[2])));
    flow.day(std::strtoull(argv[3], nullptr, 10), raw);
    std::vector<std::uint8_t> comp(ZSTD_compressBound(raw.size()));
    const std::size_t n = ZSTD_compress(comp.data(), comp.size(), raw.data(), raw.size(), 19);
    if (ZSTD_isError(n)) return 1;
    std::FILE* f = std::fopen(argv[4], "wb");
    if (!f || std::fwrite(comp.data(), 1, n, f) != n) return 1;
    std::fclose(f);
    // The message count is not the event count that was asked for: the day opens with system and
    // book-building messages. Reporting it is what lets a fixture test assert a count whose source is
    // a command and not a memory.
    std::size_t messages = 0;
    lobiq::itch::Frame frame{};
    for (std::size_t pos = 0, k; (k = lobiq::itch::next_frame(raw.data() + pos, raw.size() - pos, frame)) != 0;
         pos += k)
        ++messages;
    std::printf("%zu messages, %zu raw bytes, %zu compressed\n", messages, raw.size(), n);
    return 0;
}
