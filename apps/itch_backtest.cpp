// One strategy on one symbol-day through the event-driven backtest; money printed in dollars,
// accounted in integer micro-dollars. Strategies come from strategies/*.cpp (docs/STRATEGIES.md).

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <memory>
#include <mutex>
#include <ranges>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

#include "backtest_cli.hpp"
#include "backtest/registry.hpp"
#include "backtest/report.hpp"
#include "backtest/stages.hpp"
#include "data/store.hpp"
#include "feed/itch.hpp"
#include "core/parallel.hpp"
#include "core/error.hpp"
#include "args.hpp"

using namespace lobiq;
using lobiq::app::configure;
using lobiq::app::find_locate;

namespace {

// --sweep key=a,b,c, repeated: every combination of the listed values, one run each on a thread pool.
int sweep(const backtest::StrategyEntry& entry, const backtest::RunSpec& base, const backtest::Params& p,
          const std::vector<std::pair<std::string, std::vector<double>>>& axes,
          const std::vector<std::pair<std::string, std::uint16_t>>& symbols, const std::string& strategy,
          const std::string& report_dir) {
    std::vector<backtest::SweepRun> runs;
    for (const auto& [name, locate] : symbols) {
        backtest::SweepRun x;
        x.locate = locate;
        if (symbols.size() > 1) x.symbol = name;
        runs.push_back(std::move(x));
    }
    for (const auto& [key, values] : axes) {
        std::vector<backtest::SweepRun> next;
        for (const backtest::SweepRun& run : runs)
            for (const double v : values) {
                backtest::SweepRun x = run;
                x.params.emplace_back(key, v);
                next.push_back(std::move(x));
            }
        runs = std::move(next);
    }
    if (runs.size() > 1024) throw lobiq::Error(lobiq::Layer::Apps, "sweep has " + std::to_string(runs.size()) + " runs; at most 1024");
    std::string error;
    std::mutex error_lock;
    std::vector<backtest::Config> configs(runs.size());
    lobiq::parallel_for(runs.size(), [&](std::size_t i) {
        {
            backtest::Params q = p;
            for (const auto& [k, v] : runs[i].params) q.kv[k] = v;
            backtest::RunSpec r = base;
            r.target = runs[i].locate;
            configure(r, q);
            configs[i] = r.config;
            try {
                runs[i].summary = entry.run(r, q);
            } catch (const std::exception& e) {
                const std::lock_guard g(error_lock);
                error = e.what();
            }
        }
    });
    if (!error.empty()) throw lobiq::Error(lobiq::Layer::Apps, error);
    // Each symbol's runs are one set of trials for the deflated Sharpe ratio.
    std::vector<backtest::SweepTrials> trials;
    for (const auto& [name, locate] : symbols) {
        std::vector<std::size_t> idx;
        std::vector<backtest::RiskStats> stats;
        for (std::size_t i = 0; i < runs.size(); ++i)
            if (runs[i].locate == locate) idx.push_back(i), stats.push_back(backtest::risk_stats(runs[i].summary.minute_pnl));
        backtest::deflate(stats);
        for (std::size_t j = 0; j < idx.size(); ++j) runs[idx[j]].risk = stats[j];
        if (idx.size() < 2) continue;
        // The same trials against overfitting: SPA against not trading, the MCS on minute losses, PBO.
        std::size_t T = ~std::size_t{0};
        for (const std::size_t i : idx) T = std::min(T, runs[i].summary.minute_pnl.size());
        std::vector<std::vector<double>> steps, losses;
        for (const std::size_t i : idx) {
            const auto& m = runs[i].summary.minute_pnl;
            std::vector<double> x(T);
            for (std::size_t t = 0; t < T; ++t) x[t] = backtest::usd(m[t] - (t ? m[t - 1] : 0));
            losses.emplace_back(x.size());
            std::transform(x.begin(), x.end(), losses.back().begin(), [](double v) { return -v; });
            steps.push_back(std::move(x));
        }
        backtest::SweepTrials st;
        st.symbol = name, st.runs = idx.size();
        st.spa = backtest::spa_test(steps);
        st.pbo = backtest::pbo_cscv(steps);
        const auto mcs = backtest::model_confidence_set(losses);
        for (std::size_t j = 0; j < idx.size(); ++j) runs[idx[j]].mcs_p = mcs[j], st.in_mcs += mcs[j] >= 0.1;
        std::fprintf(stderr, "%s: %zu runs, SPA p %.3f (reality check %.3f), %zu in the 90%% MCS, PBO %.3f, P(OOS loss) %.3f\n",
                     name.c_str(), st.runs, st.spa.p_consistent, st.spa.p_upper, st.in_mcs, st.pbo.pbo, st.pbo.oos_loss);
        trials.push_back(st);
    }
    if (!report_dir.empty())
        lobiq::parallel_for(runs.size(), [&](std::size_t i) {
            try {
                backtest::write_report(report_dir + "/" + runs[i].label(), runs[i].symbol.empty() ? symbols[0].first : runs[i].symbol,
                                       strategy, configs[i], runs[i].summary, runs[i].risk, runs[i].mcs_p);
            } catch (const std::exception& e) {
                const std::lock_guard g(error_lock);
                error = e.what();
            }
        });
    if (!error.empty()) throw lobiq::Error(lobiq::Layer::Apps, error);
    if (symbols.size() > 1) std::printf("symbol\t");
    for (const auto& [k, v] : axes) std::printf("%s\t", k.c_str());
    std::printf("total_usd\tspread_usd\tinventory_usd\tfees_usd\tfills\tmax_abs_inventory\tdiverted_shares\tsharpe_annual\tpsr\tdsr\tmcs_p\n");
    for (const backtest::SweepRun& run : runs) {
        if (symbols.size() > 1) std::printf("%s\t", run.symbol.c_str());
        for (const auto& [k, v] : run.params) std::printf("%g\t", v);
        const backtest::Summary& s = run.summary;
        std::printf("%.2f\t%.2f\t%.2f\t%.2f\t%llu\t%lld\t%llu\t%.2f\t%.4f\t%.4f\t%.3f\n", backtest::usd(s.total), backtest::usd(s.spread),
                    backtest::usd(s.inventory_pnl), backtest::usd(s.fees), (unsigned long long)s.fills,
                    (long long)s.max_abs_inventory, (unsigned long long)s.divergence.diverted, run.risk.sharpe_annual,
                    run.risk.psr, run.risk.dsr, run.mcs_p);
    }
    if (!report_dir.empty()) {
        std::string names;
        for (const auto& [name, loc] : symbols) names += (names.empty() ? "" : ",") + name;
        backtest::write_sweep_report(report_dir, names, strategy, runs, trials);
        std::fprintf(stderr, "report: %s/index.html\n", report_dir.c_str());
    }
    return 0;
}

int usage() {
    std::fprintf(stderr,
                 "usage: itch_backtest <store-dir> <symbol|locate>[,...] <strategy> [key=value ...] [--report DIR]\n"
                 "                     [--sweep key=v1,v2,... (repeatable; every combination, THREADS=N)]\n"
                 "                     [--fills FILE] [--minutes FILE] [--index SYMBOL|LOC,...]\n"
                 "                     [--max-messages N] [--stages]\n"
                 "  --max-messages stops after the first N records, 0 for the whole store. --stages times\n"
                 "  each stage of the run into its own histogram and prints the table on stderr; it is\n"
                 "  one run, so it cannot be combined with --sweep or a symbol list.\n"
                 "strategies:\n");
    for (const auto& e : backtest::strategies())
        std::fprintf(stderr, "  %-20s %s\n", (e.name + (e.takes_arg ? ":<arg>" : "")).c_str(), e.help.c_str());
    std::fprintf(stderr,
                 "venue keys: tick maker_rebate taker_fee (micro-dollars per share) fill_rule (0 queue, 1 trade-through)\n"
                 "            market_data_ns order_entry_ns processing_ns start_ns stop_ns end_ns sec_fee_per_million\n"
                 "            taf_per_share taf_max max_position max_order collar_ticks hysteresis_ticks\n"
                 "            kill_loss (micro-dollars, default 5000e6)\n"
                 "execution strategies work a parent order: qty side (-1 sell, 1 buy) lot slice_s slip_ticks\n"
                 "            start_s end_s, plus pov, or sigma eta gamma lambda tau_s for almgren_chriss;\n"
                 "            set max_position >= qty and max_order >= lot; a parent that loses more than\n"
                 "            kill_loss is stopped part way and the report says so\n");
    return 2;
}

}  // namespace

int main(int argc, char** argv) {
    // The same shape as every other tool: an unknown option is refused by name (scripts/apps_shape.sh).
    constexpr const char* usage_line = "usage: itch_backtest <store-dir> <symbol|locate>[,...] <strategy> [key=value ...] [--report DIR]";
    if (!lobiq::app::known_options(argc, argv,
                                   {"--fills", "--index", "--minutes", "--report", "--sweep",
                                    "--max-messages", "--stages"},
                                   usage_line))
        return 2;
    if (argc < 4) return usage();
    // A store that is not there is an argument error (2), not a run that failed (1).
    if (!lobiq::app::is_dir(argv[1], "usage: itch_backtest <store-dir> <symbol|locate>[,...] <strategy>"))
        return 2;
    const std::string strategy = argv[3];
    backtest::Params p;
    std::string fills_path, minutes_path, report_dir;
    std::vector<std::pair<std::string, std::vector<double>>> axes;
    backtest::RunSpec r;
    r.store = argv[1];
    bool stages = false;
    for (int i = 4; i < argc; ++i) {
        const std::string a = argv[i];
        if (a == "--stages") {
            stages = true;
            continue;
        }
        if ((a == "--fills" || a == "--minutes" || a == "--index" || a == "--report" || a == "--sweep" ||
             a == "--max-messages") &&
            i + 1 < argc) {
            const std::string v = argv[++i];
            if (a == "--max-messages") {
                const long long n = std::atoll(v.c_str());
                if (n < 0) return std::fprintf(stderr, "--max-messages must be >= 0\n"), 2;
                r.max_messages = static_cast<std::uint64_t>(n);
            } else if (a == "--sweep") {
                const std::size_t eq = v.find('=');
                if (eq == std::string::npos || eq + 1 == v.size()) return usage();
                std::vector<double> values;
                for (std::size_t at = eq + 1; at <= v.size();) {
                    const std::size_t comma = std::min(v.find(',', at), v.size());
                    values.push_back(std::atof(v.substr(at, comma - at).c_str()));
                    at = comma + 1;
                }
                axes.emplace_back(v.substr(0, eq), std::move(values));
            } else if (a == "--fills") fills_path = v;
            else if (a == "--minutes") minutes_path = v;
            else if (a == "--report") report_dir = v;
            else
                for (std::size_t at = 0; at < v.size();) {
                    const std::size_t comma = std::min(v.find(',', at), v.size());
                    r.index.push_back(find_locate(r.store, v.substr(at, comma - at)));
                    at = comma + 1;
                }
            continue;
        }
        const std::size_t eq = a.find('=');
        if (eq == std::string::npos) {
            std::fprintf(stderr, "expected key=value, got %s\n", a.c_str());
            return usage();
        }
        p.kv[a.substr(0, eq)] = std::atof(a.c_str() + eq + 1);
    }
    const backtest::StrategyEntry* entry = backtest::find_strategy(strategy);
    if (!entry) {
        std::fprintf(stderr, "unknown strategy %s\n", strategy.c_str());
        return usage();
    }
    if (entry->takes_arg) p.arg = strategy.substr(entry->name.size() + 1);
    // Reports name a file argument by its file name: alpha:QRSIM.alpha, not the directory it sits in.
    const std::string shown = entry->takes_arg ? entry->name + ":" + std::filesystem::path(p.arg).filename().string() : strategy;

    configure(r, p);

    try {
        std::vector<std::pair<std::string, std::uint16_t>> symbols;
        for (const std::string all = argv[2]; const auto part : std::views::split(all, ',')) {
            const std::string name(part.begin(), part.end());
            symbols.emplace_back(name, find_locate(r.store, name));
        }
        r.target = symbols[0].second;
        if (stages && (!axes.empty() || symbols.size() > 1))
            return std::fprintf(stderr, "--stages measures one run; drop --sweep and the symbol list\n"), 2;
        if (!axes.empty() || symbols.size() > 1) return sweep(*entry, r, p, axes, symbols, shown, report_dir);
        if (r.max_messages != 0)
            std::fprintf(stderr, "window: first %llu records of the store\n",
                         (unsigned long long)r.max_messages);
        // The clock floor is measured in this process, before the run it qualifies.
        std::unique_ptr<lobiq::Histogram> floor;
        if (stages) {
            r.config.stages = std::make_shared<backtest::StageTimers>();
            r.config.stages->on = true;
            floor = std::make_unique<lobiq::Histogram>();
            backtest::measure_clock_floor(*floor);
        }
        const auto t0 = std::chrono::steady_clock::now();
        const backtest::Summary s = entry->run(r, p);
        const double secs = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
        if (stages) backtest::print_stages(*r.config.stages, *floor, stderr);

        auto usd = [](std::int64_t micro) { return static_cast<double>(micro) * 1e-6; };
        std::printf("symbol\t%s\nlocate\t%u\nstrategy\t%s\n", argv[2], r.target, strategy.c_str());
        std::printf("total_usd\t%.2f\nspread_usd\t%.2f\ninventory_usd\t%.2f\nfees_usd\t%.2f\nadverse_usd\t%.2f\n",
                    usd(s.total), usd(s.spread), usd(s.inventory_pnl), usd(s.fees), usd(s.adverse));
        std::printf("fills\t%llu\norders\t%llu\ncancels\t%llu\nrejects\t%llu\nvolume\t%lld\n",
                    (unsigned long long)s.fills, (unsigned long long)s.orders, (unsigned long long)s.cancels,
                    (unsigned long long)s.rejects, (long long)s.volume);
        std::printf("rejects_by\tkilled:%llu position:%llu size:%llu collar:%llu throttle:%llu\n",
                    (unsigned long long)s.rejects_by[5], (unsigned long long)s.rejects_by[1],
                    (unsigned long long)s.rejects_by[2], (unsigned long long)s.rejects_by[3],
                    (unsigned long long)s.rejects_by[4]);
        if (s.killed) std::printf("risk\tkilled (loss limit): the parent was stopped, not completed\n");
        std::printf("end_inventory\t%lld\nmax_abs_inventory\t%lld\nfills_during_cancel\t%llu\n",
                    (long long)s.end_inventory, (long long)s.max_abs_inventory, (unsigned long long)s.fills_during_cancel);
        std::printf("diverted_shares\t%llu\nthrough_fills\t%llu\nhidden_fills\t%llu\nevents\t%llu\nseconds\t%.2f\n",
                    (unsigned long long)s.divergence.diverted, (unsigned long long)s.divergence.through_fills,
                    (unsigned long long)s.divergence.hidden_fills, (unsigned long long)s.events, secs);
        const backtest::RiskStats risk = backtest::risk_stats(s.minute_pnl);
        std::printf("sharpe_annual\t%.2f\npsr\t%.4f\nmax_drawdown_usd\t%.2f\n", risk.sharpe_annual, risk.psr, risk.max_drawdown_usd);
        // Execution quality: an execution run's mean fill against its arrival mid and the window's VWAP.
        const backtest::ExecStats ex = backtest::exec_stats(s);
        std::printf("arrival_px\t%.4f\navg_fill_px\t%.4f\nis_bps\t%.3f\nvwap_px\t%.4f\nis_vs_vwap_bps\t%.3f\nparticipation_pct\t%.3f\n",
                    ex.arrival_px, ex.avg_fill_px, ex.is_bps, ex.vwap_px, ex.vwap_is_bps, ex.participation);
        if (!fills_path.empty()) backtest::write_fills(fills_path, s);
        if (!minutes_path.empty()) backtest::write_minutes(minutes_path, s);
        if (!report_dir.empty()) {
            backtest::write_report(report_dir, argv[2], shown, r.config, s, risk);
            std::fprintf(stderr, "report: %s/report.html\n", report_dir.c_str());
        }
    } catch (const std::exception& e) {
        std::fprintf(stderr, "error: %s\n", e.what());
        return 1;
    }
    return 0;
}
