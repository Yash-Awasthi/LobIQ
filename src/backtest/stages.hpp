#pragma once

// Opt-in per-stage wall-clock histograms for one backtest run. Each sample reads
// std::chrono::steady_clock twice, around the stage only, and the destructor records it after the
// second read, so the histogram update is not inside the number it stores. With no StageTimers the
// sample is a null check.

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <type_traits>

#include "core/histogram.hpp"

namespace lobiq::backtest {

// The boundaries are the ones the run loop has:
//   ParseBook  ReplayExchange::on_itch (ITCH decode plus the replay book and our resting fills) and
//              MultiFeatures::on_itch (the feature book), both per message.
//   Signal     the feature row the strategy reads plus its decide()/flatten() call.
//   Oms        queue positions, order generation and risk, order arrival bookkeeping, reports.
//   SimVenue   ReplayExchange::submit / cancel, including the accounting its sink does inline.
enum class Stage : std::size_t { ParseBook = 0, Signal, Oms, SimVenue };

inline constexpr std::size_t kStageCount = 4;

inline const char* stage_name(Stage s) {
    switch (s) {
        case Stage::ParseBook: return "parse+book";
        case Stage::Signal: return "signal";
        case Stage::Oms: return "oms";
        case Stage::SimVenue: return "simvenue";
    }
    return "?";
}

struct StageTimers {
    bool on = false;
    Histogram h[kStageCount];

    void record(Stage s, std::uint64_t ns) { h[static_cast<std::size_t>(s)].record(ns); }
};

// An on-stack sample: null timers cost one predictable branch and no clock read.
class StageSample {
   public:
    StageSample(StageTimers* t, Stage s) : t_(t), s_(s) {
        if (t_) t0_ = std::chrono::steady_clock::now();
    }
    ~StageSample() {
        if (t_)
            t_->record(s_, static_cast<std::uint64_t>(
                               std::chrono::duration_cast<std::chrono::nanoseconds>(
                                   std::chrono::steady_clock::now() - t0_)
                                   .count()));
    }
    StageSample(const StageSample&) = delete;
    StageSample& operator=(const StageSample&) = delete;

   private:
    StageTimers* t_;
    Stage s_;
    std::chrono::steady_clock::time_point t0_{};
};

// An empty stand-in: a run without --stages must not pay a branch or a clock
// read per message, so the off path is chosen at compile time, not at run time.
struct NullSample {
    NullSample(StageTimers*, Stage) {}
};

template <bool On>
using Sample = std::conditional_t<On, StageSample, NullSample>;

// Empty back-to-back clock reads: what one sample costs before any work is in it.
inline void measure_clock_floor(Histogram& h, std::uint64_t samples = 10'000'000) {
    for (std::uint64_t i = 0; i < samples; ++i) {
        const auto a = std::chrono::steady_clock::now();
        const auto b = std::chrono::steady_clock::now();
        h.record(static_cast<std::uint64_t>(
            std::chrono::duration_cast<std::chrono::nanoseconds>(b - a).count()));
    }
}

// Fixed stage order, fixed column widths, ASCII only, nanoseconds.
inline void print_stages(const StageTimers& t, const Histogram& clock, std::FILE* out) {
    const double ps[4] = {50.0, 90.0, 99.0, 99.9};
    std::uint64_t v[4] = {0, 0, 0, 0};
    const std::uint64_t f50 = clock.percentile(50.0);
    const std::uint64_t f99 = clock.percentile(99.0);
    char at_floor[64] = "";
    std::size_t used = 0;
    std::fprintf(out,
                 "stage          count        p50        p90        p99      p99.9        max (ns)\n");
    for (std::size_t i = 0; i < kStageCount; ++i) {
        const Stage s = static_cast<Stage>(i);
        const Histogram& h = t.h[i];
        if (h.count()) h.percentiles(ps, v);
        std::fprintf(out, "%-12s %10llu %10llu %10llu %10llu %10llu %10llu\n", stage_name(s),
                     (unsigned long long)h.count(), (unsigned long long)v[0],
                     (unsigned long long)v[1], (unsigned long long)v[2], (unsigned long long)v[3],
                     (unsigned long long)h.max());
        if (h.count() && v[0] <= 2 * f50) {
            const int w = std::snprintf(at_floor + used, sizeof(at_floor) - used, "%s%s",
                                        used ? "," : "", stage_name(s));
            if (w > 0 && used + static_cast<std::size_t>(w) < sizeof(at_floor))
                used += static_cast<std::size_t>(w);
        }
    }
    std::fprintf(out,
                 "clock floor  %10llu empty steady_clock::now()-now() pairs, p50 %llu ns, p99 %llu ns\n",
                 (unsigned long long)clock.count(), (unsigned long long)f50,
                 (unsigned long long)f99);
    std::fprintf(out, "at floor     %s\n", used ? at_floor : "none");
    std::fprintf(out,
                 "             a stage is at floor when its p50 is within 2x the clock floor: it is as\n"
                 "             cheap as the timer, so read it as unmeasured, not as a fast stage\n");
}

}  // namespace lobiq::backtest
