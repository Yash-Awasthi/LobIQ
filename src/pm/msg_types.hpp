#pragma once

// The shapes of the exchange's market-channel messages: what a decoded event is made of. Kept apart from
// the decoder because most code that handles an event never parses text — the engine reads Events and
// holds a TokenIndex, and neither needs the five hundred lines of JSON handling in pm/msg.hpp.

#include <charconv>
#include <cstdint>
#include <span>
#include <string_view>

namespace lobiq::pm {

// Leading decimal number of `s`, 0 if there is none (strtod without its exotic forms).
inline double parse_size(std::string_view s) {
    // digits[.digits] with at most 15 digits: mantissa and power of ten are exact doubles, so
    // one division rounds correctly, as from_chars does.
    static constexpr double kPow10[] = {1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15};
    std::uint64_t m = 0;
    int digits = 0, frac = -1;
    for (const char c : s) {
        if (c >= '0' && c <= '9') m = m * 10 + static_cast<std::uint64_t>(c - '0'), ++digits;
        else if (c == '.' && frac < 0) frac = digits;
        else digits = 99;
    }
    if (digits > 0 && digits <= 15 && frac != digits && s[0] != '.')
        return static_cast<double>(m) / kPow10[frac < 0 ? 0 : digits - frac];
    double v = 0;
    const char* b = s.data() + (!s.empty() && s[0] == '+');
    const auto r = std::from_chars(b, s.data() + s.size(), v);
    return r.ptr == b ? 0.0 : v;
}

enum class Kind : std::uint8_t { Book, PriceChange, Trade, Other, TickChange, Resolved };

struct Level {
    std::int32_t px;
    double size;
};

struct Change {
    std::string_view asset;
    std::int32_t px;
    double size;
    bool buy;
    std::string_view best_bid, best_ask;  // the exchange's best prices after the message
};

struct Event {
    Kind kind = Kind::Other;
    std::string_view type, asset;
    std::span<const Level> bids, asks;     // Book
    std::int32_t tick = -1;                // Book: tick_size; TickChange: new_tick_size; -1 if absent
    std::span<const Change> changes;       // PriceChange
    bool has_changes = false;              // PriceChange carried a price_changes list
    std::int32_t px = -1;                  // Trade
    std::string_view price;                // Trade: price as sent
    double size = 0;                       // Trade
    bool buy = false;                      // Trade: the aggressor bought
    std::int64_t exch_ms = 0;              // exchange timestamp, ms since epoch, 0 if absent
    std::int32_t conn = -1;                // control records ("_heartbeat", "_reconnect"): connection
    std::span<const std::string_view> assets;  // Resolved: the market's outcome tokens; asset is the winner
};

}  // namespace lobiq::pm
