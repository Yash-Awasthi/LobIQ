// The latency ladder: one strategy on one symbol-day at a range of one-way latencies, in parallel,
// so a curve rather than a number answers "how fast does the edge go?". Market data and order entry
// both take the latency, which is what a colocated box sees; the points are one-way microseconds.
//
// For a market maker the curve falls, and the fall is the cost of being late to every queue. For an
// execution strategy it rises: the same microseconds that cost the maker its edge add to the taker's
// implementation shortfall. The report draws both (docs/METHODS.md "The latency ladder").

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <iterator>
#include <mutex>
#include <ranges>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

#include "args.hpp"
#include "backtest_cli.hpp"
#include "backtest/registry.hpp"
#include "backtest/report.hpp"
#include "core/parallel.hpp"

using namespace lobiq;
using lobiq::app::configure;
using lobiq::app::find_locate;

namespace {

constexpr const char* kUsage =
    "usage: itch_latency <store-dir> <symbol>[,...] <strategy> [key=value ...]\n"
    "                    [--points US,...] [--report DIR] [--index SYMBOL[,SYMBOL...]]\n"
    "  One-way latency in microseconds, applied to market data and to order entry at every point\n"
    "  (default 0,5,10,25,50,100,250,500,1000,2500). Strategies and venue keys are itch_backtest's.";

struct Job {
    std::size_t point = 0, symbol = 0;
    backtest::Summary summary;
};

}  // namespace

int main(int argc, char** argv) {
    if (argc < 4) return std::fprintf(stderr, "%s\n", kUsage), 2;
    if (!app::known_options(argc, argv, {"--points", "--report", "--index"}, kUsage)) return 2;
    if (!app::is_dir(argv[1], kUsage)) return 2;

    const std::string strategy = argv[3];
    backtest::Params p;
    backtest::RunSpec base;
    base.store = argv[1];
    std::vector<double> points{0, 5, 10, 25, 50, 100, 250, 500, 1000, 2500};
    std::string report_dir;
    for (int i = 4; i < argc; ++i) {
        const std::string a = argv[i];
        if ((a == "--points" || a == "--report" || a == "--index") && i + 1 < argc) {
            const std::string v = argv[++i];
            if (a == "--report") {
                report_dir = v;
            } else if (a == "--points") {
                points.clear();
                for (std::size_t at = 0; at <= v.size();) {
                    const std::size_t comma = std::min(v.find(',', at), v.size());
                    const double us = std::atof(v.substr(at, comma - at).c_str());
                    if (us >= 0) points.push_back(us);
                    at = comma + 1;
                }
                if (points.empty()) return std::fprintf(stderr, "no points in --points\n%s\n", kUsage), 2;
                std::sort(points.begin(), points.end());
            } else {
                for (std::size_t at = 0; at < v.size();) {
                    const std::size_t comma = std::min(v.find(',', at), v.size());
                    base.index.push_back(find_locate(base.store, v.substr(at, comma - at)));
                    at = comma + 1;
                }
            }
            continue;
        }
        const std::size_t eq = a.find('=');
        if (eq == std::string::npos || eq + 1 == a.size())
            return std::fprintf(stderr, "expected key=value, got %s\n%s\n", a.c_str(), kUsage), 2;
        p.kv[a.substr(0, eq)] = std::atof(a.c_str() + eq + 1);
    }

    const backtest::StrategyEntry* entry = backtest::find_strategy(strategy);
    if (!entry) return std::fprintf(stderr, "unknown strategy %s\n%s\n", strategy.c_str(), kUsage), 2;
    if (entry->takes_arg) p.arg = strategy.substr(entry->name.size() + 1);

    std::vector<std::pair<std::string, std::uint16_t>> symbols;
    for (const std::string all = argv[2]; const auto part : std::views::split(all, ',')) {
        const std::string name(part.begin(), part.end());
        try {
            symbols.emplace_back(name, find_locate(base.store, name));
        } catch (const std::exception& e) {
            return std::fprintf(stderr, "%s\n", e.what()), 1;
        }
    }
    base.target = symbols[0].second;

    std::vector<Job> jobs;
    for (std::size_t s = 0; s < symbols.size(); ++s)
        for (std::size_t k = 0; k < points.size(); ++k) jobs.push_back({k, s, {}});

    std::string error;
    std::mutex error_lock;
    parallel_for(jobs.size(), [&](std::size_t k) {
        Job& job = jobs[k];
        backtest::Params q = p;
        // The same latency on the data and on our orders: a round trip of twice this.
        q.kv["market_data_ns"] = points[job.point] * 1000.0;
        q.kv["order_entry_ns"] = points[job.point] * 1000.0;
        backtest::RunSpec r = base;
        r.target = symbols[job.symbol].second;
        configure(r, q);
        try {
            job.summary = entry->run(r, q);
        } catch (const std::exception& e) {
            const std::lock_guard g(error_lock);
            error = e.what();
        }
    });
    if (!error.empty()) return std::fprintf(stderr, "error: %s\n", error.c_str()), 1;

    auto at = [&](std::size_t s, std::size_t k) -> const Job& {
        return jobs[s * points.size() + k];
    };

    std::printf("one_way_us\tsymbol\ttotal_usd\tspread_usd\tfees_usd\tfills\tsharpe_annual\tis_bps\tis_vs_vwap_bps\tparticipation_pct\n");
    for (std::size_t s = 0; s < symbols.size(); ++s) {
        for (std::size_t k = 0; k < points.size(); ++k) {
            const backtest::Summary& m = at(s, k).summary;
            const backtest::ExecStats ex = backtest::exec_stats(m);
            std::printf("%g\t%s\t%.2f\t%.2f\t%.2f\t%llu\t%.2f\t%.3f\t%.3f\t%.3f\n", points[k],
                        symbols[s].first.c_str(), backtest::usd(m.total), backtest::usd(m.spread),
                        backtest::usd(m.fees), (unsigned long long)m.fills,
                        backtest::risk_stats(m.minute_pnl).sharpe_annual, ex.is_bps, ex.vwap_is_bps,
                        ex.participation);
        }
    }

    // One curve per symbol: total PnL against one-way latency, and the shortfall of an execution
    // strategy on the same axis when the run has one.
    std::vector<report::Series> pnl_curves, is_curves;
    static const char* kColors[] = {"#2563eb", "#dc2626", "#059669", "#d97706", "#7c3aed", "#db2777"};
    for (std::size_t s = 0; s < symbols.size(); ++s) {
        report::Series curve(symbols[s].first), cost(symbols[s].first, kColors[s % std::size(kColors)]);
        for (std::size_t k = 0; k < points.size(); ++k) {
            curve.x.push_back(points[k]), curve.y.push_back(backtest::usd(at(s, k).summary.total));
            const backtest::ExecStats ex = backtest::exec_stats(at(s, k).summary);
            if (std::isfinite(ex.is_bps)) cost.x.push_back(points[k]), cost.y.push_back(ex.is_bps);
        }
        pnl_curves.push_back(std::move(curve));
        if (!cost.x.empty()) is_curves.push_back(std::move(cost));
    }

    // Where the edge is gone and where it is halved, read off the ladder as it was measured. A run
    // that is already losing at zero latency has no edge to lose, and saying so is the point: the
    // shortfall curve is then the number worth reading (docs/METHODS.md "The latency ladder").
    const auto at_us = [](double v) { return std::to_string(static_cast<int>(v)) + " us"; };
    const std::string swept = "nowhere in 0.." + std::to_string(static_cast<int>(points.back())) + " us";
    for (std::size_t s = 0; s < symbols.size(); ++s) {
        const double zero = backtest::usd(at(s, 0).summary.total);
        double breakeven = NAN, half = NAN;
        for (std::size_t k = 1; k < points.size(); ++k) {
            const double v = backtest::usd(at(s, k).summary.total);
            if (!std::isfinite(half) && zero > 0 && v <= zero / 2) half = points[k];
            if (!std::isfinite(breakeven) && v <= 0) breakeven = points[k];
        }
        if (zero <= 0) {
            const backtest::ExecStats ex = backtest::exec_stats(at(s, 0).summary);
            std::fprintf(stderr,
                         "%s: %.2f USD at zero latency, so the ladder has no edge to lose; the %s curve "
                         "is the one to read (%.2f bp at 0 us)\n",
                         symbols[s].first.c_str(), zero, "is_bps", ex.is_bps);
            continue;
        }
        const std::string half_us = std::isfinite(half) ? at_us(half) : swept;
        const std::string gone_us = std::isfinite(breakeven) ? at_us(breakeven) : swept;
        std::fprintf(stderr, "%s: %.2f USD at zero latency, halved at %s, gone at %s\n",
                     symbols[s].first.c_str(), zero, half_us.c_str(), gone_us.c_str());
    }

    if (!report_dir.empty()) {
        std::vector<std::vector<std::string>> rows;
        for (std::size_t s = 0; s < symbols.size(); ++s)
            for (std::size_t k = 0; k < points.size(); ++k) {
                const backtest::Summary& m = at(s, k).summary;
                const backtest::ExecStats ex = backtest::exec_stats(m);
                std::vector<std::string> row{
                    report::num(points[k], 0), symbols[s].first, report::num(backtest::usd(m.total)),
                    report::num(backtest::usd(m.spread)), report::num(backtest::usd(m.fees)),
                    std::to_string(m.fills), report::num(backtest::risk_stats(m.minute_pnl).sharpe_annual)};
                if (!is_curves.empty()) row.push_back(report::num(ex.is_bps, 2));
                rows.push_back(std::move(row));
            }
        std::vector<std::string> head{"one-way latency (us)", "symbol", "total USD", "spread USD", "fees USD",
                                      "fills", "Sharpe (annualised)"};
        if (!is_curves.empty()) head.push_back("implementation shortfall (bp)");
        std::string body = report::chart("Total PnL against one-way latency", "one-way latency (us)", "USD", pnl_curves);
        if (!is_curves.empty())
            body += report::chart("Implementation shortfall against one-way latency (positive is cost)",
                                  "one-way latency (us)", "bp", is_curves);
        body += "<h2>The ladder</h2>" + report::table(head, rows);
        body += "<p class=\"muted\">Market data and order entry both take the one-way latency shown, so the "
                "round trip is twice it. Fee, rebate and risk settings are the run's (" + std::string(strategy) +
                "). A maker's curve falls with latency: it arrives at the back of the queue more often and its "
                "quotes are stale when the trade prints. An execution strategy's shortfall rises: the same "
                "microseconds are paid on every child order. Nothing here is a straight line, so read the shape, "
                "not one point (docs/METHODS.md).</p>";
        std::filesystem::create_directories(report_dir);
        report::write_file(report_dir + "/index.html",
                           report::page("Latency ladder: " + strategy, symbols[0].first, body));
        std::fprintf(stderr, "report: %s/index.html\n", report_dir.c_str());
    }
    return 0;
}
