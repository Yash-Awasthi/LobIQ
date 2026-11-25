#pragma once

// What the backtest tools share: locating a symbol in a store, and the venue, latency and risk
// settings from the key=value arguments (apps/itch_backtest.cpp, apps/itch_latency.cpp).

#include <algorithm>
#include <cstdint>
#include <filesystem>
#include <stdexcept>
#include <string>

#include "backtest/registry.hpp"
#include "data/store.hpp"
#include "feed/itch.hpp"
#include "core/error.hpp"

namespace lobiq::app {

namespace detail {

struct Name {
    std::string& out;
    void operator()(const itch::StockDirectory& m) {
        out.assign(m.stock, 8);
        out.erase(out.find_last_not_of(' ') + 1);
    }
    template <class T>
    void operator()(const T&) {}
};

}  // namespace detail

// Locate of a ticker: the stock directory message is among the first records of a symbol.
inline std::uint16_t find_locate(const std::filesystem::path& store, const std::string& sym) {
    if (!sym.empty() && std::all_of(sym.begin(), sym.end(), [](char c) { return c >= '0' && c <= '9'; }))
        return static_cast<std::uint16_t>(std::stoul(sym));
    if (const auto m = data::read_symbols(store); m.contains(sym)) return m.at(sym);
    for (const auto& e : std::filesystem::directory_iterator(store)) {
        if (e.path().extension() != ".idx") continue;
        const auto loc = static_cast<std::uint16_t>(std::stoul(e.path().stem().string()));
        data::SymbolReader rd(store, loc);
        data::Record rec{};
        std::string name;
        detail::Name h{name};
        for (int i = 0; i < 8 && name.empty() && rd.next(rec); ++i)
            if (rec.data[0] == 'R') itch::dispatch(rec.data, rec.len, h);
        if (name == sym) return loc;
    }
    throw lobiq::Error(lobiq::Layer::Apps, "symbol " + sym + " not in store");
}

// Venue, latency and risk settings from the key=value arguments.
inline void configure(backtest::RunSpec& r, const backtest::Params& p) {
    backtest::Config& c = r.config;
    c = backtest::Config{};
    c.exchange.tick = static_cast<std::uint32_t>(p.get("tick", 100));
    c.exchange.maker_rebate = static_cast<std::int64_t>(p.get("maker_rebate", 0));
    c.exchange.taker_fee = static_cast<std::int64_t>(p.get("taker_fee", 0));
    c.fill_rule = p.get("fill_rule", 0) != 0 ? engine::FillRule::TradeThrough : engine::FillRule::Queue;
    c.market_data_ns = static_cast<std::uint64_t>(p.get("market_data_ns", 0));
    c.order_entry_ns = static_cast<std::uint64_t>(p.get("order_entry_ns", 0));
    c.processing_ns = static_cast<std::uint64_t>(p.get("processing_ns", 0));
    c.start_ns = static_cast<std::uint64_t>(p.get("start_ns", static_cast<double>(c.start_ns)));
    c.stop_ns = static_cast<std::uint64_t>(p.get("stop_ns", static_cast<double>(c.stop_ns)));
    c.end_ns = static_cast<std::uint64_t>(p.get("end_ns", static_cast<double>(c.end_ns)));
    c.sec_fee_per_million = static_cast<std::int64_t>(p.get("sec_fee_per_million", 0));
    c.taf_per_share = static_cast<std::int64_t>(p.get("taf_per_share", 0));
    c.taf_max = static_cast<std::int64_t>(p.get("taf_max", 0));
    c.risk.max_position = static_cast<std::int64_t>(p.get("max_position", 1000));
    c.risk.max_order = static_cast<std::uint32_t>(p.get("max_order", 500));
    c.risk.collar_ticks = static_cast<std::uint32_t>(p.get("collar_ticks", 20));
    // A parent order is a position by construction, so the loss kill switch is a key: the $5,000
    // default stops a 20,000-share parent on any day that moves against it (docs/STRATEGIES.md).
    c.risk.kill_loss = static_cast<std::int64_t>(p.get("kill_loss", 5'000'000'000.0));
    r.hysteresis = static_cast<std::uint32_t>(p.get("hysteresis_ticks", 0));
}

}  // namespace lobiq::app
