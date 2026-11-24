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
#include "backtest/budget.hpp"
#include "core/parallel.hpp"

using namespace lobiq;
using lobiq::app::configure;
using lobiq::app::find_locate;

namespace {

constexpr const char* kUsage =
    "usage: itch_latency <store-dir> <symbol>[,...] <strategy> [key=value ...]\n"
    "                    [--points US,...] [--report DIR] [--index SYMBOL[,SYMBOL...]]\n"
    "                    [--max-messages N]\n"
    "                    [--budget --target-bp BP [--fees MICRO_PER_SHARE] [--sizes SHARES,...]]\n"
    "  One-way latency in microseconds, applied to market data and to order entry at every point\n"
    "  (default 0,5,10,25,50,100,250,500,1000,2500). Strategies and venue keys are itch_backtest's.\n"
    "  --budget turns the ladder into a decision against --target-bp: the latency at which a maker\n"
    "  still breaks even, the latency past which an execution's shortfall exceeds the target, and\n"
    "  with --sizes the largest order whose shortfall stays under it. --fees is the per-share fee in\n"
    "  micro-dollars (the repository's unit), applied as the venue's taker fee. --max-messages bounds\n"
    "  every run to the first N records of the store, so a real day can be swept without replaying\n"
    "  all of it.";

struct Job {
    std::size_t point = 0, symbol = 0;
    backtest::Summary summary;
};

}  // namespace

int main(int argc, char** argv) {
    // The option check comes before the arity check: with one bad flag the useful message is the flag.
    if (!lobiq::app::known_options(argc, argv,
                                   {"--points", "--report", "--index", "--budget", "--fees", "--target-bp",
                                    "--sizes", "--max-messages"},
                                   kUsage))
        return 2;
    if (argc < 4) return std::fprintf(stderr, "%s\n", kUsage), 2;
    if (!app::is_dir(argv[1], kUsage)) return 2;

    const std::string strategy = argv[3];
    backtest::Params p;
    backtest::RunSpec base;
    base.store = argv[1];
    std::vector<double> points{0, 5, 10, 25, 50, 100, 250, 500, 1000, 2500};
    std::string report_dir;
    bool budget = false;
    double target_bp = NAN;
    std::vector<double> sizes;
    for (int i = 4; i < argc; ++i) {
        const std::string a = argv[i];
        if (a == "--budget") {
            budget = true;
            continue;
        }
        if ((a == "--fees" || a == "--target-bp" || a == "--sizes") && i + 1 < argc) {
            const double v = std::atof(argv[++i]);
            if (a == "--fees") {
                // The repository's native unit: micro-dollars per share, the venue's taker fee.
                if (!(v >= 0)) return std::fprintf(stderr, "--fees must be >= 0 micro-dollars per share\n%s\n", kUsage), 2;
                p.kv["taker_fee"] = v;
            } else if (a == "--target-bp") {
                target_bp = v;
            } else {
                for (std::size_t at = 0; at <= std::string(argv[i]).size();) {
                    const std::string all = argv[i];
                    const std::size_t comma = std::min(all.find(',', at), all.size());
                    const double q = std::atof(all.substr(at, comma - at).c_str());
                    if (q > 0) sizes.push_back(q);
                    at = comma + 1;
                }
                if (sizes.empty()) return std::fprintf(stderr, "no sizes in --sizes\n%s\n", kUsage), 2;
                std::sort(sizes.begin(), sizes.end());
            }
            continue;
        }
        if (a == "--max-messages" && i + 1 < argc) {
            const long long n = std::atoll(argv[++i]);
            if (n < 0) return std::fprintf(stderr, "--max-messages must be >= 0\n%s\n", kUsage), 2;
            base.max_messages = static_cast<std::uint64_t>(n);
            continue;
        }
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

    if (budget && !std::isfinite(target_bp))
        return std::fprintf(stderr, "--budget needs --target-bp (the cost you are willing to pay)\n%s\n", kUsage), 2;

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

    // --sizes: the same run at the cheapest rung, one per size, so the shortfall curve has a second
    // axis and "what size keeps the cost under the target" has a measurement behind it.
    std::vector<std::vector<backtest::Summary>> by_size;
    if (!sizes.empty()) {
        by_size.assign(symbols.size(), std::vector<backtest::Summary>(sizes.size()));
        std::vector<Job> sjobs;
        for (std::size_t s = 0; s < symbols.size(); ++s)
            for (std::size_t q = 0; q < sizes.size(); ++q) sjobs.push_back({q, s, {}});
        parallel_for(sjobs.size(), [&](std::size_t k) {
            const Job& job = sjobs[k];
            backtest::Params q = p;
            q.kv["market_data_ns"] = points.front() * 1000.0;
            q.kv["order_entry_ns"] = points.front() * 1000.0;
            q.kv["qty"] = sizes[job.point];
            q.kv["max_position"] = std::max(q.kv.count("max_position") ? q.kv["max_position"] : 0.0, sizes[job.point]);
            backtest::RunSpec r = base;
            r.target = symbols[job.symbol].second;
            configure(r, q);
            try {
                by_size[job.symbol][job.point] = entry->run(r, q);
            } catch (const std::exception& e) {
                const std::lock_guard g(error_lock);
                error = e.what();
            }
        });
        if (!error.empty()) return std::fprintf(stderr, "error: %s\n", error.c_str()), 1;
    }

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
    // A bounded sweep is a window, not the day: say which window on the same stream as the numbers.
    if (base.max_messages != 0)
        std::fprintf(stderr, "window: first %llu records of the store\n",
                     static_cast<unsigned long long>(base.max_messages));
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

    // The budget: the ladder read as a decision. Machine lines first (a tab-separated row per claim,
    // NaN where the measurement cannot answer), then the human block on stderr. Nothing here is a
    // prediction: every number is a crossing of a curve that was just measured, or NaN.
    if (budget) {
        const std::vector<double> latency(points.begin(), points.end());
        const double fee_micro = p.kv.count("taker_fee") ? p.kv.at("taker_fee") : 0.0;
        std::printf("budget\twhat\tkey\tsymbol\tvalue\n");
        std::printf("budget\tsetting\tfees_micro_per_share\t-\t%g\n", fee_micro);
        std::printf("budget\tsetting\ttarget_bp\t-\t%g\n", target_bp);
        const std::string swept_us = "nowhere in 0.." + std::to_string(static_cast<int>(points.back())) + " us";
        for (std::size_t s = 0; s < symbols.size(); ++s) {
            std::vector<double> pnl, cost;
            for (std::size_t k = 0; k < points.size(); ++k) {
                const backtest::Summary& m = at(s, k).summary;
                pnl.push_back(backtest::usd(m.total));
                cost.push_back(backtest::exec_stats(m).is_bps);
            }
            const double edge = pnl.front();
            const double breakeven = backtest::crossing(latency, pnl, 0.0);
            const double max_latency = backtest::largest_under(latency, cost, target_bp);
            const std::string& sym = symbols[s].first;
            std::printf("budget\tmaker\tedge_usd\t%s\t%g\n", sym.c_str(), edge);
            std::printf("budget\tmaker\tbreakeven_us\t%s\t%g\n", sym.c_str(), breakeven);
            std::printf("budget\texec\tis_bps_at_%gus\t%s\t%g\n", points.front(), sym.c_str(), cost.front());
            std::printf("budget\texec\tlargest_latency_us_under_target\t%s\t%g\n", sym.c_str(), max_latency);
            double max_size = NAN;
            if (!sizes.empty()) {
                std::vector<double> qty_curve;
                for (const backtest::Summary& m : by_size[s]) qty_curve.push_back(backtest::exec_stats(m).is_bps);
                max_size = backtest::largest_under(sizes, qty_curve, target_bp);
                std::printf("budget\texec\tlargest_size_under_target\t%s\t%g\n", sym.c_str(), max_size);
            }

            // Fees in the unit a desk reads them in: basis points of the arrival mid. The mid is in
            // micro-dollars, so the ratio is already in micro-dollars per micro-dollar.
            const std::int64_t mid = at(s, 0).summary.arrival_mid;
            std::string fee_bp = "fees unreadable (no mid printed)";
            if (mid > 0) {
                char buf[64];
                std::snprintf(buf, sizeof buf, "%.4f bp", 1e4 * fee_micro / static_cast<double>(mid));
                fee_bp = buf;
            }
            std::fprintf(stderr, "%s: %.2f USD at %g us with %s per side, ", sym.c_str(), edge, points.front(),
                         fee_bp.c_str());
            if (std::isnan(breakeven)) std::fprintf(stderr, "breaks even %s\n", swept_us.c_str());
            else std::fprintf(stderr, "breaks even at %g us\n", breakeven);
            std::fprintf(stderr, "%s: execution shortfall %.2f bp at %g us, target %.2f bp, ", sym.c_str(),
                         cost.front(), points.front(), target_bp);
            if (std::isnan(cost.front())) std::fprintf(stderr, "so there is no shortfall curve to spend it on\n");
            else if (std::isnan(max_latency)) std::fprintf(stderr, "already over it at %g us\n", points.front());
            else if (max_latency >= points.back()) std::fprintf(stderr, "under it across the whole ladder\n");
            else std::fprintf(stderr, "over it past %g us\n", max_latency);
            if (!sizes.empty()) {
                if (std::isnan(max_size))
                    std::fprintf(stderr, "%s: no size tried is under %.2f bp at %g us (%g..%g shares)\n",
                                 sym.c_str(), target_bp, points.front(), sizes.front(), sizes.back());
                else if (max_size >= sizes.back())
                    std::fprintf(stderr, "%s: every size tried is under %.2f bp up to %g shares\n", sym.c_str(),
                                 target_bp, sizes.back());
                else std::fprintf(stderr, "%s: largest order under %.2f bp at %g us is %g shares\n", sym.c_str(),
                                  target_bp, points.front(), max_size);
            }
        }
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
