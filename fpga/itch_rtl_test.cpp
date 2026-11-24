// Runs the Verilated itch_parser on a BinaryFILE stream and checks every message it emits
// against lobiq::itch::dispatch, plus the per-type counters against the number of messages fed.
// It also reports throughput in frames per cycle over the full-rate random stream and the
// frame latency in cycles, both at a nominal clock recorded in docs/results/rtl-throughput.md.
// Usage: itch_rtl_test [file]; without a file, one message of every type then a random stream.

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iterator>
#include <random>
#include <vector>

#include "Vitch_parser.h"
#include "feed/itch.hpp"

namespace itch = lobiq::itch;

// Counter bank order of itch_parser.sv: index i+1 is kTypeOrder[i], index 0 is unknown.
constexpr int kTypeCount = 23;
constexpr char kTypeOrder[] = "SRHYLVWKJhAFECXDUPQBINO";

static int index_of(std::uint8_t t) {
    for (int i = 0; i < kTypeCount; ++i)
        if (static_cast<std::uint8_t>(kTypeOrder[i]) == t) return i + 1;
    return 0;
}

struct Msg {
    int status = 0;
    std::uint8_t type = 0, side = 0, flag = 0;
    std::uint16_t locate = 0, tracking = 0;
    std::uint64_t ts = 0, ref = 0, new_ref = 0, match = 0, shares = 0, stock = 0;
    std::uint32_t price = 0;
    bool operator==(const Msg&) const = default;
};

static std::uint64_t stock_of(const char (&s)[8]) {
    std::uint64_t v;
    std::memcpy(&v, s, 8);
    return v;
}

static std::uint32_t be32(const std::uint8_t* p) {
    std::uint32_t v = 0;
    for (int i = 0; i < 4; ++i) v = (v << 8) | p[i];
    return v;
}

// Symbols are reported as 8 stream bytes with the first byte lowest, like stock_of above.
static std::uint64_t le64(const std::uint8_t* p) {
    std::uint64_t v;
    std::memcpy(&v, p, 8);
    return v;
}

// Extra fields for the types dispatch only passes as a Header: body starts at p + 11.
static void extras(Msg& m, const std::uint8_t* p) {
    const std::uint8_t* b = p + 11;
    switch (m.type) {
        case 'Y': m.stock = le64(b), m.flag = b[8]; break;
        case 'L': m.stock = le64(b + 4), m.flag = b[14]; break;
        case 'V': m.flag = b[0]; break;
        case 'W': m.flag = b[0]; break;
        case 'K': m.stock = le64(b), m.price = be32(b + 13); break;
        case 'J': m.stock = le64(b), m.price = be32(b + 8); break;
        case 'h': m.stock = le64(b), m.flag = b[9]; break;
        case 'N': m.stock = le64(b), m.flag = b[8]; break;
        case 'O': m.stock = le64(b); break;
        default: break;
    }
}

struct Expect {
    Msg m;
    const std::uint8_t* p = nullptr;
    void operator()(const itch::Header& h) {
        m.type = static_cast<std::uint8_t>(h.type);
        m.locate = h.locate, m.tracking = h.tracking, m.ts = h.timestamp;
    }
    template <class T>
    void operator()(const T& x) { (*this)(x.h); }
    void operator()(const itch::SystemEvent& x) { (*this)(x.h), m.flag = x.event; }
    void operator()(const itch::StockDirectory& x) { (*this)(x.h), m.stock = stock_of(x.stock); }
    void operator()(const itch::TradingAction& x) {
        (*this)(x.h), m.stock = stock_of(x.stock), m.flag = x.state;
    }
    void operator()(const itch::AddOrder& x) {
        (*this)(x.h);
        m.ref = x.ref, m.side = x.side, m.shares = x.shares, m.stock = stock_of(x.stock), m.price = x.price;
    }
    void operator()(const itch::Trade& x) {
        (*this)(x.h);
        m.ref = x.ref, m.side = x.side, m.shares = x.shares, m.stock = stock_of(x.stock), m.price = x.price;
        m.match = x.match;
    }
    void operator()(const itch::OrderExecuted& x) {
        (*this)(x.h);
        m.ref = x.ref, m.shares = x.shares, m.match = x.match;
    }
    void operator()(const itch::OrderExecutedPrice& x) {
        (*this)(x.h);
        m.ref = x.ref, m.shares = x.shares, m.match = x.match, m.flag = x.printable, m.price = x.price;
    }
    void operator()(const itch::OrderCancel& x) {
        (*this)(x.h);
        m.ref = x.ref, m.shares = x.cancelled;
    }
    void operator()(const itch::OrderDelete& x) {
        (*this)(x.h);
        m.ref = x.ref;
    }
    void operator()(const itch::OrderReplace& x) {
        (*this)(x.h);
        m.ref = x.orig_ref, m.new_ref = x.new_ref, m.shares = x.shares, m.price = x.price;
    }
    void operator()(const itch::CrossTrade& x) {
        (*this)(x.h);
        m.shares = x.shares, m.stock = stock_of(x.stock), m.price = x.price, m.match = x.match;
        m.flag = x.cross_type;
    }
    void operator()(const itch::BrokenTrade& x) {
        (*this)(x.h);
        m.match = x.match;
    }
    void operator()(const itch::Imbalance& x) {
        (*this)(x.h);
        m.shares = x.imbalance, m.stock = stock_of(x.stock), m.price = x.ref_price;
        m.flag = x.direction;
    }
    Msg done() {
        if (p) extras(m, p);
        return m;
    }
};

// Nine in ten frames are well formed with random fields; the rest have a random length and type.
static std::vector<std::uint8_t> random_stream(std::size_t frames, std::uint64_t seed) {
    std::mt19937_64 rng(seed);
    std::vector<std::uint8_t> s;
    for (std::size_t i = 0; i < frames; ++i) {
        const bool good = rng() % 10 != 0;
        const char t = kTypeOrder[rng() % kTypeCount];
        const std::size_t len = good ? itch::length_of(t) : rng() % 4 == 0 ? rng() % 3 : rng() % 300;
        s.push_back(static_cast<std::uint8_t>(len >> 8));
        s.push_back(static_cast<std::uint8_t>(len));
        for (std::size_t j = 0; j < len; ++j) s.push_back(static_cast<std::uint8_t>(rng()));
        if (good) s[s.size() - len] = static_cast<std::uint8_t>(t);
    }
    return s;
}

// One exact-length frame per known type, with deterministic filler.
static std::vector<std::uint8_t> stream_of_every_type() {
    std::uint32_t seed = 0x1234'5678u;
    auto rnd = [&seed] {
        seed = seed * 1'664'525u + 1'013'904'223u;
        return static_cast<std::uint8_t>(seed >> 24);
    };
    std::vector<std::uint8_t> s;
    for (int i = 0; i < kTypeCount; ++i) {
        const std::size_t len = itch::length_of(kTypeOrder[i]);
        s.push_back(static_cast<std::uint8_t>(len >> 8));
        s.push_back(static_cast<std::uint8_t>(len));
        for (std::size_t j = 0; j < len; ++j) s.push_back(rnd());
        s[s.size() - len] = static_cast<std::uint8_t>(kTypeOrder[i]);
    }
    return s;
}

struct Result {
    std::size_t frames = 0, ok = 0, cycles = 0, stalls = 0, lat_min = ~std::size_t{0}, lat_max = 0;
    std::uint64_t lat_sum = 0;
    std::array<std::uint32_t, 24> counts{};
    std::uint32_t types_seen = 0, types_mixed = 0;
    bool pass = true;
    double lat_mean() const { return ok ? double(lat_sum) / double(ok) : 0.0; }
};

// Latency: r.cycles counts rising edges driven since reset. taken[i] is the edge at which the
// accepted bytes first covered frame i's last byte; the decoded fields are read after the edge
// where out_valid is high, so the sample is out_valid_edge - last_byte_edge.
// gaps: random beat sizes and idle cycles; otherwise 8 bytes offered every clock.
static Result run(const std::vector<std::uint8_t>& s, bool gaps, std::uint64_t seed) {
    std::vector<Msg> want;
    std::vector<std::size_t> ends;  // offset one past each frame's last byte
    std::array<std::uint32_t, 24> fed{};
    for (std::size_t at = 0;;) {
        itch::Frame f;
        const std::size_t used = itch::next_frame(s.data() + at, s.size() - at, f);
        if (used == 0) break;
        Expect e;
        e.p = f.data;
        const auto st = itch::dispatch(f.data, f.size, e);
        if (st == itch::Status::Ok) {
            want.push_back(e.done());
            ++fed[index_of(static_cast<std::uint8_t>(f.data[0]))];
        } else {
            want.push_back(Msg{.status = static_cast<int>(st)});
            if (st == itch::Status::UnknownType) ++fed[0];
        }
        at += used;
        ends.push_back(at);
    }

    Result r;
    r.frames = want.size();
    std::mt19937_64 rng(seed);
    Vitch_parser top;
    top.rst = 1;
    top.clk = 0;
    top.eval();
    top.clk = 1;
    top.eval();
    top.rst = 0;

    std::vector<std::size_t> taken(ends.size());
    std::size_t pos = 0, next_end = 0, got = 0, idle = 0;
    while (got < want.size() && idle < 1000) {
        top.clk = 0;
        std::size_t n = std::min<std::size_t>(gaps ? rng() % 9 : 8, s.size() - pos);
        top.in_valid = n > 0;
        top.in_bytes = static_cast<std::uint8_t>(n);
        std::uint64_t d = 0;
        std::memcpy(&d, s.data() + pos, n);
        top.in_data = d;
        top.eval();
        if (!top.in_ready) n = 0, r.stalls += top.in_valid;
        top.clk = 1;
        top.eval();
        ++r.cycles;
        pos += n;
        while (next_end < ends.size() && ends[next_end] <= pos) taken[next_end++] = r.cycles;
        if (!top.out_valid) {
            ++idle;
            continue;
        }
        idle = 0;
        Msg m{.status = top.out_status};
        if (m.status == 0) {
            m.type = top.out_type, m.side = top.out_side, m.flag = top.out_flag;
            m.locate = top.out_locate, m.tracking = top.out_tracking, m.ts = top.out_ts;
            m.ref = top.out_ref, m.new_ref = top.out_new_ref, m.match = top.out_match;
            m.shares = top.out_shares, m.stock = top.out_stock, m.price = top.out_price;
            ++r.ok;
        }
        if (!(m == want[got])) {
            std::fprintf(stderr,
                         "frame %zu differs: rtl status %d type %c locate %u tracking %u ts %llu ref %llu "
                         "new %llu match %llu shares %llu price %u side %c flag %u stock %016llx\n",
                         got, m.status, m.type, m.locate, m.tracking, (unsigned long long)m.ts,
                         (unsigned long long)m.ref, (unsigned long long)m.new_ref, (unsigned long long)m.match,
                         (unsigned long long)m.shares, m.price, m.side, m.flag, (unsigned long long)m.stock);
            std::fprintf(stderr,
                         "            want status %d type %c locate %u tracking %u ts %llu ref %llu "
                         "new %llu match %llu shares %llu price %u side %c flag %u stock %016llx\n",
                         want[got].status, want[got].type, want[got].locate, want[got].tracking,
                         (unsigned long long)want[got].ts, (unsigned long long)want[got].ref,
                         (unsigned long long)want[got].new_ref, (unsigned long long)want[got].match,
                         (unsigned long long)want[got].shares, want[got].price, want[got].side,
                         want[got].flag, (unsigned long long)want[got].stock);
            r.pass = false;
            return r;
        }
        if (m.status == 0) {  // oversized frames are reported before their last byte arrives
            const std::size_t lat = r.cycles - taken[got];
            r.lat_min = std::min(r.lat_min, lat), r.lat_max = std::max(r.lat_max, lat);
            r.lat_sum += lat;
        }
        ++got;
    }
    if (got != want.size()) {
        std::fprintf(stderr, "rtl emitted %zu of %zu frames\n", got, want.size());
        r.pass = false;
    }

    for (int i = 0; i < 24; ++i) r.counts[i] = top.out_counts[i];
    r.types_seen = top.out_types_seen;
    for (int i = 1; i < 24; ++i)
        if (fed[i] != 0) ++r.types_mixed;
    for (int i = 0; i < 24; ++i) {
        if (r.counts[i] != fed[i]) {
            if (i)
                std::fprintf(stderr, "counter %c = %u, fed %u\n", kTypeOrder[i - 1], r.counts[i], fed[i]);
            else
                std::fprintf(stderr, "counter unknown = %u, fed %u\n", r.counts[i], fed[i]);
            r.pass = false;
        }
    }
    return r;
}

// An unknown type must surface as status 3 and land in the unknown bucket, not vanish.
static bool unknown_probe() {
    const std::uint8_t frame[] = {0x00, 0x05, 'z', 0x11, 0x22, 0x33, 0x44};
    Vitch_parser top;
    top.rst = 1;
    top.clk = 0;
    top.eval();
    top.clk = 1;
    top.eval();
    top.rst = 0;
    top.in_valid = 1;
    top.in_bytes = sizeof frame;
    std::uint64_t d = 0;
    std::memcpy(&d, frame, sizeof frame);
    top.in_data = d;
    top.clk = 0;
    top.eval();
    const bool ready = top.in_ready;
    top.clk = 1;
    top.eval();
    top.in_valid = 0;
    top.clk = 0;
    top.eval();
    top.clk = 1;
    top.eval();
    if (!ready) {
        std::fprintf(stderr, "unknown probe: parser was not ready\n");
        return false;
    }
    if (!top.out_valid || top.out_status != 3 || top.out_type != 'z') {
        std::fprintf(stderr, "unknown probe: out_valid %d status %d type %c\n", int(top.out_valid),
                     int(top.out_status), char(top.out_type));
        return false;
    }
    if (top.out_counts[0] != 1 || top.out_types_seen != 0) {
        std::fprintf(stderr, "unknown probe: unknown count %u, types seen %u\n", top.out_counts[0],
                     top.out_types_seen);
        return false;
    }
    return true;
}

int main(int argc, char** argv) {
    bool pass = true;

    const Result cov = run(stream_of_every_type(), false, 7);
    if (!cov.pass || cov.types_seen != kTypeCount) pass = false;
    std::printf("every type: frames %zu ok %zu, %s\n", cov.frames, cov.ok,
                cov.pass && cov.types_seen == kTypeCount ? "match" : "MISMATCH");
    std::printf("coverage: %u/%d types,", cov.types_seen, kTypeCount);
    for (int i = 0; i < kTypeCount; ++i) std::printf(" %c=%u", kTypeOrder[i], cov.counts[i + 1]);
    std::printf(", unknown=%u\n", cov.counts[0]);

    if (!unknown_probe()) pass = false;

    std::vector<std::uint8_t> s;
    if (argc > 1) {
        std::ifstream f(argv[1], std::ios::binary);
        s.assign(std::istreambuf_iterator<char>(f), {});
    } else {
        s = random_stream(200'000, 1);
    }
    Result full;
    for (const bool gaps : {true, false}) {
        const Result r = run(s, gaps, 2);
        std::printf("%s: frames %zu ok %zu, %zu bytes in %zu cycles (%.2f B/cycle), stalls %zu, latency %zu-%zu cycles, %s\n",
                    gaps ? "random beats" : "full rate", r.frames, r.ok, s.size(), r.cycles,
                    double(s.size()) / double(r.cycles), r.stalls, r.lat_min, r.lat_max, r.pass ? "match" : "MISMATCH");
        pass = pass && r.pass;
        if (!gaps) full = r;
    }

    // Nominal clock: 4.0 ns, 250 MHz. The stream offers 8 bytes per beat with no idle cycles;
    // in_ready is the only backpressure and stays high when no frame exceeds 51 bytes in flight.
    constexpr double kPeriodNs = 4.0;
    const double frames_per_cycle = full.cycles ? double(full.frames) / double(full.cycles) : 0.0;
    std::printf("throughput: %zu frames, %u/%d types mixed, 8-byte beats every clock, %zu in_ready stall cycles, "
                "%zu cycles -> %.4f frames/cycle, %.1f Mframes/s at 250 MHz (%.1f ns period)\n",
                full.frames, full.types_mixed, kTypeCount, full.stalls, full.cycles, frames_per_cycle,
                frames_per_cycle * 1e9 / kPeriodNs / 1e6, kPeriodNs);
    std::printf("latency: last accepted byte to out_valid high, %zu well-formed frames, min %zu mean %.3f max %zu cycles\n",
                full.ok, full.lat_min, full.lat_mean(), full.lat_max);
    return pass ? 0 : 1;
}
