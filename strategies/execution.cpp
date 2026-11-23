// Execution algorithms (docs/STRATEGIES.md "Optimal execution", docs/METHODS.md): work a parent
// order over a window with child orders that cross the touch. TWAP on a straight line, Almgren-Chriss
// front-loaded by risk aversion, and POV at a share of the market's own printed volume. The parent is
// a net sell (side=-1, the default) or net buy, and the backtest reports implementation shortfall
// against the arrival mid and the window's VWAP for any run whose fills net out.

#include <algorithm>
#include <cmath>
#include <cstdint>

#include "backtest/execution.hpp"
#include "backtest/registry.hpp"

using namespace lobiq::backtest;

namespace {

// Shared plumbing: the parent order, the window and its slices, and the child orders.
struct Execution {
    int side = -1;  // -1 sells the parent, +1 buys it
    std::int64_t qty = 500;
    std::uint32_t lot = 500;        // most shares in one child
    std::uint32_t slip_ticks = 1;   // how far through the touch a child may reach
    std::uint32_t tick = 100;       // ITCH units in a tick
    std::uint64_t start_ns = 34'200'000'000'000, end_ns = 57'540'000'000'000;
    std::uint64_t slice_ns = 60'000'000'000;  // one child per slice, at most
    std::uint64_t next_slice = 0;             // the next slice's time
    std::uint64_t volume_open = 0;            // the market's printed volume when the window opened
    bool opened = false;

    void load(const Params& p) {
        side = p.get("side", -1) < 0 ? -1 : 1;
        qty = static_cast<std::int64_t>(std::max(0.0, p.get("qty", 500.0)));
        lot = static_cast<std::uint32_t>(std::clamp(p.get("lot", 500.0), 1.0, 1e9));
        slip_ticks = static_cast<std::uint32_t>(std::clamp(p.get("slip_ticks", 1.0), 0.0, 100.0));
        tick = static_cast<std::uint32_t>(std::clamp(p.get("tick", 100.0), 1.0, 1e9));
        start_ns = static_cast<std::uint64_t>(std::max(0.0, p.get("start_s", 34'200.0)) * 1e9);
        end_ns = static_cast<std::uint64_t>(std::max(0.0, p.get("end_s", 57'540.0)) * 1e9);
        slice_ns = static_cast<std::uint64_t>(std::clamp(p.get("slice_s", 60.0), 1.0, 3600.0) * 1e9);
        if (end_ns <= start_ns) end_ns = start_ns + slice_ns;
        // One child per slice is only enough if the window has as many slices as the parent needs
        // children. Shorten the slot (never below a second) so the schedule always fits; the
        // message-rate collar stays comfortable because a slot is never shorter than that.
        const std::int64_t children = std::max<std::int64_t>(1, (qty + lot - 1) / lot);
        const std::uint64_t need = static_cast<std::uint64_t>(end_ns - start_ns) /
                                   static_cast<std::uint64_t>(children);
        slice_ns = std::max<std::uint64_t>(1'000'000'000, std::min(slice_ns, need));
    }

    void open_window(const View& v) {
        if (opened) return;
        opened = true;
        volume_open = v.market_volume;
        next_slice = start_ns;
    }

    // Shares worked so far: filled, as our inventory shows, plus children still in flight.
    std::int64_t worked(const View& v) const {
        std::int64_t n = side * v.inventory;
        for (const Working& w : v.working)
            if (w.ioc && !w.cancel_sent) n += static_cast<std::int64_t>(w.open);
        return n;
    }

    // One child per slot while `target` shares should have been done. The slot is the slice, already
    // shortened in load() when the parent needs more children than the window has slices, so a
    // schedule that falls behind catches up at a bounded message rate instead of hammering: the
    // pre-trade throttle would reject a burst and those rejects would say nothing about the market.
    void work(const View& v, Desired& d, std::int64_t target) {
        if (!qty || v.now < start_ns || v.now >= end_ns) return;
        if (v.now < next_slice) return;
        next_slice = v.now + slice_ns;
        const std::int64_t done = worked(v);
        const std::int64_t want =
            std::min({target - done, qty - done, static_cast<std::int64_t>(lot)});
        if (want <= 0) return;
        const lobiq::book::Bbo b = v.book.bbo();
        if (!b.bid_px || !b.ask_px) return;
        const std::uint32_t slip = slip_ticks * tick;
        d.take_side = side;
        d.take_qty = static_cast<std::uint32_t>(want);
        // Sell children reach through the bid, buy children through the ask; never off the grid.
        d.take_limit = side < 0 ? (b.bid_px > slip ? b.bid_px - slip : tick) : b.ask_px + slip;
    }

    // The fraction of the window elapsed, clamped to [0, 1].
    double elapsed(const View& v) const {
        const double span = static_cast<double>(end_ns - start_ns);
        if (!(span > 0)) return 1.0;
        return std::clamp((static_cast<double>(v.now) - static_cast<double>(start_ns)) / span, 0.0, 1.0);
    }
};

struct Twap : Execution {
    void decide(const View& v, Desired& d) {
        open_window(v);
        work(v, d, std::llround(execution::linear_done(elapsed(v)) * static_cast<double>(qty)));
    }
};

struct Pov : Execution {
    double pov = 0.1;  // share of the market's printed volume to work along with
    void decide(const View& v, Desired& d) {
        open_window(v);
        const double share = execution::pov_done(static_cast<double>(v.market_volume - volume_open), pov);
        work(v, d, static_cast<std::int64_t>(share));
    }
};

struct AlmgrenChrissExec : Execution {
    execution::AlmgrenChriss ac;
    void decide(const View& v, Desired& d) {
        open_window(v);
        const double t = static_cast<double>(end_ns - start_ns) * elapsed(v) * 1e-9;
        const double window_s = static_cast<double>(end_ns - start_ns) * 1e-9;
        work(v, d, std::llround(ac.done(t, window_s) * static_cast<double>(qty)));
    }
};

LOBIQ_STRATEGY("twap", "execution: works a parent order on a straight line over the window; keys: qty side lot slice_s slip_ticks start_s end_s (set max_position >= qty)",
               [](const Params& p, const RunSpec&) {
                   Twap s;
                   s.load(p);
                   return s;
               });

LOBIQ_STRATEGY("pov", "execution: works a parent order at `pov` of the market's printed volume; keys: qty side lot pov slice_s slip_ticks start_s end_s",
               [](const Params& p, const RunSpec&) {
                   Pov s;
                   s.load(p);
                   s.pov = std::clamp(p.get("pov", 0.1), 0.0, 1.0);
                   return s;
               });

LOBIQ_STRATEGY("almgren_chriss", "execution: the Almgren-Chriss schedule, front-loaded by risk aversion lambda; keys: qty side lot sigma eta gamma lambda tau_s slice_s slip_ticks",
               [](const Params& p, const RunSpec&) {
                   AlmgrenChrissExec s;
                   s.load(p);
                   s.ac.sigma = std::max(0.0, p.get("sigma", s.ac.sigma));
                   s.ac.eta = p.get("eta", s.ac.eta);
                   s.ac.gamma = p.get("gamma", s.ac.gamma);
                   s.ac.lambda = std::max(0.0, p.get("lambda", s.ac.lambda));
                   s.ac.tau_s = std::max(1e-9, p.get("tau_s", s.ac.tau_s));
                   return s;
               });

}  // namespace
