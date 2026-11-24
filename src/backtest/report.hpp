#pragma once

// Run outputs of itch_backtest: fills and per-minute PnL as TSV/CSV, and one HTML report.

#include <cmath>
#include <cstdio>
#include <filesystem>
#include <string>

#include "backtest/backtest.hpp"
#include "backtest/metrics.hpp"
#include "backtest/overfit.hpp"
#include "report/html.hpp"
#include "core/error.hpp"

namespace lobiq::backtest {

inline double usd(std::int64_t micro) { return static_cast<double>(micro) * 1e-6; }

// Execution quality of one run (docs/METHODS.md "Implementation shortfall"): the arrival mid when
// the window opened, our volume-weighted average fill, the market's own VWAP over the window, the
// shortfall of the average fill against each in basis points, and our share of the printed volume.
// Fills that net to zero in either direction (a market maker) leave the two shortfalls undefined.
struct ExecStats {
    double arrival_px = NAN, avg_fill_px = NAN, vwap_px = NAN;
    double is_bps = NAN, vwap_is_bps = NAN, participation = NAN;  // participation in percent
    std::int64_t filled = 0;
};

inline ExecStats exec_stats(const Summary& s) {
    ExecStats e;
    if (s.arrival_mid > 0) e.arrival_px = static_cast<double>(s.arrival_mid) * 1e-6;
    if (s.market_volume > 0 && s.market_notional > 0)
        e.vwap_px = static_cast<double>(s.market_notional) / (1e6 * static_cast<double>(s.market_volume));
    std::int64_t qty = 0, notional = 0, net = 0;
    for (std::size_t i = 0; i < s.fill_signed_shares.size(); ++i) {
        const std::int64_t q = s.fill_signed_shares[i];
        const std::int64_t a = q < 0 ? -q : q;
        qty += a;
        notional += static_cast<std::int64_t>(s.fill_price[i]) * 100 * a;
        net += q;
    }
    e.filled = qty;
    if (qty > 0) {
        e.avg_fill_px = static_cast<double>(notional) / (1e6 * static_cast<double>(qty));
        // A sale is good when it prints above its benchmarks, a buy when below: one sign, both sides.
        const double sign = net < 0 ? -1.0 : 1.0;
        auto bps = [&](double bench) {
            return bench > 0 ? sign * (bench - e.avg_fill_px) / bench * 1e4 : NAN;
        };
        e.is_bps = bps(e.arrival_px);
        e.vwap_is_bps = bps(e.vwap_px);
        if (s.market_volume > 0)
            e.participation = 100.0 * static_cast<double>(qty) / static_cast<double>(s.market_volume);
    }
    return e;
}

inline void write_fills(const std::string& path, const Summary& r, char sep = '\t') {
    std::FILE* f = std::fopen(path.c_str(), "w");
    if (!f) throw lobiq::Error(lobiq::Layer::Backtest, "cannot write " + path);
    std::fprintf(f, "ts_ns%csigned_shares%cprice%cmaker\n", sep, sep, sep);
    for (std::size_t i = 0; i < r.fill_ts.size(); ++i)
        std::fprintf(f, "%llu%c%lld%c%u%c%u\n", (unsigned long long)r.fill_ts[i], sep, (long long)r.fill_signed_shares[i], sep,
                     r.fill_price[i], sep, r.fill_maker[i]);
    std::fclose(f);
}

inline void write_minutes(const std::string& path, const Summary& r, char sep = '\t') {
    std::FILE* f = std::fopen(path.c_str(), "w");
    if (!f) throw lobiq::Error(lobiq::Layer::Backtest, "cannot write " + path);
    std::fprintf(f, "minute%ctotal_usd\n", sep);
    for (std::size_t i = 0; i < r.minute_pnl.size(); ++i) std::fprintf(f, "%zu%c%.2f\n", i, sep, usd(r.minute_pnl[i]));
    std::fclose(f);
}

// DIR/report.html, DIR/fills.csv, DIR/pnl_minutes.csv, DIR/summary.csv. `risk` carries the DSR when
// the run is one of a sweep's trials.
// mcs_p: the run's model confidence set p-value when it is one run of a sweep (written only then).
inline void write_report(const std::string& dir, const std::string& symbol, const std::string& strategy, const Config& c,
                         const Summary& s, const RiskStats& risk, double mcs_p = NAN) {
    std::filesystem::create_directories(dir);
    write_fills(dir + "/fills.csv", s, ',');
    write_minutes(dir + "/pnl_minutes.csv", s, ',');
    const ExecStats ex = exec_stats(s);
    std::vector<std::pair<std::string, std::string>> rows = {
        {"total_usd", report::num(usd(s.total))},        {"spread_usd", report::num(usd(s.spread))},
        {"inventory_usd", report::num(usd(s.inventory_pnl))},
        {"fees_usd", report::num(usd(s.fees))},
        {"adverse_usd", report::num(usd(s.adverse))},
        {"fills", std::to_string(s.fills)},
        {"orders", std::to_string(s.orders)},
        {"cancels", std::to_string(s.cancels)},
        {"rejects", std::to_string(s.rejects)},
        {"volume_shares", std::to_string(s.volume)},
        {"arrival_px", report::num(ex.arrival_px, 4)},
        {"avg_fill_px", report::num(ex.avg_fill_px, 4)},
        {"is_bps", report::num(ex.is_bps, 3)},
        {"vwap_px", report::num(ex.vwap_px, 4)},
        {"is_vs_vwap_bps", report::num(ex.vwap_is_bps, 3)},
        {"participation_pct", report::num(ex.participation, 3)},
        {"end_inventory", std::to_string(s.end_inventory)},
        {"max_abs_inventory", std::to_string(s.max_abs_inventory)},
        {"fills_during_cancel", std::to_string(s.fills_during_cancel)},
        {"diverted_shares", std::to_string(s.divergence.diverted)},
        {"through_fills", std::to_string(s.divergence.through_fills)},
        {"hidden_fills", std::to_string(s.divergence.hidden_fills)},
        {"events", std::to_string(s.events)},
        {"sharpe_minute", report::num(risk.sharpe, 6)},
        {"sharpe_annual", report::num(risk.sharpe_annual, 4)},
        {"psr", report::num(risk.psr, 6)},
        {"dsr", report::num(risk.dsr, 6)},
        {"trials", std::to_string(risk.trials)},
        {"max_drawdown_usd", report::num(risk.max_drawdown_usd)},
        {"longest_underwater_min", std::to_string(risk.longest_underwater)},
    };
    // The run's own one-sided p-value next to the sweep-corrected one, so the cost of the search is visible.
    if (std::isfinite(risk.psr)) rows.emplace_back("p_uncorrected", report::num(1 - risk.psr, 6));
    if (std::isfinite(mcs_p)) rows.emplace_back("mcs_p", report::num(mcs_p, 4));
    std::string csv = "key,value\n";
    for (const auto& [k, v] : rows) csv += k + "," + v + "\n";
    report::write_file(dir + "/summary.csv", csv);

    report::Series pnl("total PnL");
    for (std::size_t i = 0; i < s.minute_pnl.size(); ++i) pnl.x.push_back(static_cast<double>(i + 1)), pnl.y.push_back(usd(s.minute_pnl[i]));
    report::Series inv("inventory");
    inv.step = true;
    report::Series buys("buy", "var(--s3)"), sells("sell", "var(--s2)");
    buys.points = sells.points = true;
    double pos = 0;
    for (std::size_t i = 0; i < s.fill_ts.size(); ++i) {
        const double h = static_cast<double>(s.fill_ts[i]) / 3.6e12;
        pos += static_cast<double>(s.fill_signed_shares[i]);
        inv.x.push_back(h), inv.y.push_back(pos);
        (s.fill_signed_shares[i] > 0 ? buys : sells).x.push_back(h);
        (s.fill_signed_shares[i] > 0 ? buys : sells).y.push_back(static_cast<double>(s.fill_price[i]) * 1e-4);
    }
    const auto maker = std::count(s.fill_maker.begin(), s.fill_maker.end(), std::uint8_t{1});
    std::string body = report::cards({{"Total PnL", report::money(usd(s.total))},
                                      {"Spread capture", report::money(usd(s.spread))},
                                      {"Inventory PnL", report::money(usd(s.inventory_pnl))},
                                      {"Fees (+ is net rebate)", report::money(usd(s.fees))},
                                      {"Fills", std::to_string(s.fills) + " (" + std::to_string(maker) + " maker)"},
                                      {"Max |inventory|", std::to_string(s.max_abs_inventory)},
                                      {"Sharpe (minute PnL, annualised)", report::num(risk.sharpe_annual)},
                                      {"P(Sharpe > 0)", report::num(risk.psr, 3)},
                                      {risk.trials > 1 ? "Deflated Sharpe, " + std::to_string(risk.trials) + " trials" : std::string("Deflated Sharpe"),
                                       report::num(risk.dsr, 3)},
                                      {"Max drawdown", report::money(risk.max_drawdown_usd)}});
    // A run whose fills net out one way is an execution: say what it cost against its benchmarks.
    if (std::isfinite(ex.is_bps))
        body += report::cards({{"Arrival mid", report::num(ex.arrival_px, 4)},
                               {"Average fill", report::num(ex.avg_fill_px, 4) + " (" + std::to_string(ex.filled) + " shares)"},
                               {"Implementation shortfall", report::num(ex.is_bps, 2) + " bp"},
                               {"Against the window's VWAP", report::num(ex.vwap_is_bps, 2) + " bp"},
                               {"Participation", report::num(ex.participation, 2) + "%"}});
    body += report::chart("PnL over the trading window (USD, end of each minute)", "minute", "USD", {pnl});
    body += report::chart("Inventory after each fill (shares)", "hours since midnight", "shares", {inv});
    body += report::chart("Fill prices", "hours since midnight", "USD", {buys, sells}, false);
    body += "<h2>Summary</h2>";
    std::vector<std::vector<std::string>> t;
    for (const auto& [k, v] : rows) t.push_back({k, v});
    body += report::table({"metric", "value"}, t);
    body += "<p class=\"muted\">PnL identity (total = spread + inventory + fees) is checked after every event. "
            "Diverted shares: real executions that went to our virtual orders instead; a large share means "
            "results ignore the market's reaction to us. Latency: market data " +
            std::to_string(c.market_data_ns / 1000) + " us, order entry " + std::to_string(c.order_entry_ns / 1000) +
            " us. Files: fills.csv, pnl_minutes.csv, summary.csv.</p>";
    report::write_file(dir + "/report.html", report::page("Backtest: " + strategy + " on " + symbol,
                                                          "itch_backtest, ITCH replay with virtual orders in the real queues", body));
}

inline void write_report(const std::string& dir, const std::string& symbol, const std::string& strategy, const Config& c,
                         const Summary& s) {
    write_report(dir, symbol, strategy, c, s, risk_stats(s.minute_pnl));
}

// One run of a parameter sweep: the swept values and the result.
struct SweepRun {
    std::string symbol;  // set when several symbols run
    std::uint16_t locate = 0;
    std::vector<std::pair<std::string, double>> params;
    Summary summary;
    RiskStats risk;
    double mcs_p = NAN;  // model confidence set p-value among the symbol's runs
    std::string params_label() const {
        std::string s;
        for (const auto& [k, v] : params) {
            char b[32];
            std::snprintf(b, sizeof b, "%g", v);
            s += (s.empty() ? "" : ",") + k + "=" + b;
        }
        return s;
    }
    std::string label() const {  // also its report directory: "INTC,gamma=0.1,k=1.5"
        const std::string p = params_label();
        return symbol.empty() ? p : p.empty() ? symbol : symbol + "," + p;
    }
};

// DIR/index.html: runs ranked by total PnL with links to each run's own report, PnL curves overlaid.
// Overfitting checks over one symbol's runs (backtest/overfit.hpp).
struct SweepTrials {
    std::string symbol;
    std::size_t runs = 0, in_mcs = 0;
    SpaResult spa;
    PboResult pbo;
};

inline void write_sweep_report(const std::string& dir, const std::string& symbol, const std::string& strategy,
                               std::vector<SweepRun> runs, const std::vector<SweepTrials>& trials = {}) {
    std::sort(runs.begin(), runs.end(), [](const SweepRun& a, const SweepRun& b) { return a.summary.total > b.summary.total; });
    static const char* kColors[] = {"#2563eb", "#dc2626", "#059669", "#d97706", "#7c3aed", "#db2777", "#0891b2", "#65a30d"};
    std::vector<report::Series> curves;
    for (std::size_t i = 0; i < runs.size() && i < std::size(kColors); ++i) {
        report::Series c(runs[i].label(), kColors[i]);
        for (std::size_t m = 0; m < runs[i].summary.minute_pnl.size(); ++m)
            c.x.push_back(static_cast<double>(m + 1)), c.y.push_back(usd(runs[i].summary.minute_pnl[m]));
        curves.push_back(std::move(c));
    }
    std::string body = report::chart(runs.size() > std::size(kColors) ? "PnL over the window, best 8 runs (USD)" : "PnL over the window (USD)",
                                     "minute", "USD", curves);
    std::string rows;
    for (const SweepRun& r : runs) {
        const Summary& s = r.summary;
        rows += "<tr><td><a href=\"" + report::esc(r.label()) + "/report.html\">" + report::esc(r.label()) + "</a></td><td>" +
                report::num(usd(s.total)) + "</td><td>" + report::num(usd(s.spread)) + "</td><td>" + report::num(usd(s.inventory_pnl)) +
                "</td><td>" + report::num(usd(s.fees)) + "</td><td>" + std::to_string(s.fills) + "</td><td>" +
                std::to_string(s.max_abs_inventory) + "</td><td>" + std::to_string(s.divergence.diverted) + "</td><td>" +
                report::num(r.risk.sharpe_annual) + "</td><td>" + report::num(r.risk.dsr, 3) + "</td><td>" +
                report::num(1 - r.risk.psr, 3) + "</td><td>" + report::num(r.mcs_p, 3) + "</td></tr>";
    }
    body += "<h2>Runs, best total first</h2><table><thead><tr><th>parameters</th><th>total</th><th>spread</th><th>inventory</th>"
            "<th>fees</th><th>fills</th><th>max |inv|</th><th>diverted</th><th>Sharpe</th><th>DSR</th><th>p uncorrected</th>"
            "<th>p MCS</th></tr></thead><tbody>" + rows + "</tbody></table>";
    if (!trials.empty()) {
        std::vector<std::vector<std::string>> t;
        for (const SweepTrials& x : trials) {
            double best = NAN;
            for (const SweepRun& r : runs) {
                if (!x.symbol.empty() && !r.symbol.empty() && r.symbol != x.symbol) continue;
                if (!x.symbol.empty() && r.symbol.empty() && trials.size() > 1) continue;
                const double p = 1 - r.risk.psr;
                if (std::isfinite(p) && (!std::isfinite(best) || p < best)) best = p;
            }
            t.push_back({x.symbol, std::to_string(x.runs), report::num(best, 3), report::num(x.spa.p_consistent, 3),
                         report::num(x.spa.p_upper, 3), std::to_string(x.in_mcs), report::num(x.pbo.pbo, 3),
                         report::num(x.pbo.oos_loss, 3)});
        }
        body += "<h2>Overfitting checks</h2>" +
                report::table({"symbol", "runs", "best p uncorrected", "SPA p", "reality check p", "runs in 90% MCS", "PBO",
                               "P(OOS loss)"}, t) +
                "<p class=\"muted\">p uncorrected: a run's own one-sided test that its Sharpe beats zero (1 - PSR), "
                "printed next to the corrected p-values so the search over runs is visible. best p uncorrected: the "
                "smallest of those across the symbol's runs. SPA p: Hansen's test that no run beats not trading, on "
                "minute PnL (stationary bootstrap), corrected for the number of runs. "
                "MCS: the runs not significantly worse than the best at 10%. PBO: the share of half-and-half splits of the "
                "day in which the best run of one half ranks below the median in the other (docs/METHODS.md).</p>";
    }
    if (!runs.empty() && !runs[0].symbol.empty()) {  // several symbols: totals per parameter set
        std::vector<std::pair<std::string, std::pair<std::int64_t, std::size_t>>> by;
        for (const SweepRun& r : runs) {
            const std::string k = r.params_label().empty() ? "(defaults)" : r.params_label();
            auto it = std::find_if(by.begin(), by.end(), [&](const auto& e) { return e.first == k; });
            if (it == by.end()) by.push_back({k, {0, 0}}), it = by.end() - 1;
            it->second.first += r.summary.total, ++it->second.second;
        }
        std::sort(by.begin(), by.end(), [](const auto& a, const auto& b) { return a.second.first > b.second.first; });
        std::vector<std::vector<std::string>> t;
        for (const auto& [k, v] : by) t.push_back({k, report::num(usd(v.first)), std::to_string(v.second)});
        body = "<h2>Total over symbols, per parameter set</h2>" + report::table({"parameters", "total", "symbols"}, t) + body;
    }
    body += "<p class=\"muted\">USD. A parameter that wins on one day can lose on the next: pick on some days, "
            "confirm on others. Sharpe: minute PnL, annualised. DSR: the probability that a run's Sharpe beats the best "
            "one luck would give across this many runs of the symbol (docs/METHODS.md).</p>";
    report::write_file(dir + "/index.html",
                       report::page("Sweep: " + strategy + " on " + symbol, std::to_string(runs.size()) + " runs", body));
}

}  // namespace lobiq::backtest
