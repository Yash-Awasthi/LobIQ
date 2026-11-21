// One day, as a page: reads the directory scripts/daily.sh wrote and renders index.html from it, plus
// a machine block on stdout. Nothing here measures anything — daily.sh does, and its files are the
// only input — so the page cannot claim a number the day did not produce.
// Usage: itch_today <report-dir> [--date YYYY-MM-DD] [--store DIR] [--no-page]

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

#include "report/html.hpp"
#include "args.hpp"

namespace {

using namespace lobiq;

std::vector<std::string> split(const std::string& s, char sep) {
    std::vector<std::string> out;
    std::string cur;
    bool quoted = false;
    for (char ch : s) {
        if (ch == '"') quoted = !quoted;
        else if (ch == sep && !quoted) {
            out.push_back(cur);
            cur.clear();
        } else cur += ch;
    }
    out.push_back(cur);
    return out;
}

// A line split on runs of spaces, for the tools that print aligned columns (book_replay's tables).
std::vector<std::string> ws_split(const std::string& s) {
    std::vector<std::string> out;
    std::string cur;
    for (char ch : s) {
        if (ch == ' ' || ch == '\t' || ch == '\r') {
            if (!cur.empty()) out.push_back(cur), cur.clear();
        } else cur += ch;
    }
    if (!cur.empty()) out.push_back(cur);
    return out;
}

// Line by line, not split-on-newline: the CSV splitter above drops the quote characters, so reusing
// it for the lines would hand the comma splitter an unquoted row.
std::vector<std::string> lines_of(const std::filesystem::path& p) {
    std::vector<std::string> out;
    std::ifstream f(p);
    for (std::string line; std::getline(f, line);) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        out.push_back(line);
    }
    return out;
}

struct Step {
    std::string name;
    long ms = 0;
    std::string what;
};

struct Symbol {
    std::string name;
    long msgs = 0;
    long fail = 0;
};

}  // namespace

int main(int argc, char** argv) {
    constexpr const char* usage = "usage: itch_today <report-dir> [--date YYYY-MM-DD] [--store DIR] [--no-page]";
// An unknown option is refused by name; a negative number is a value, not an option.
if (!lobiq::app::known_options(argc, argv, {"--date", "--no-page", "--store"}, usage)) return 2;
    std::string date, store;
    bool page = true;
    std::filesystem::path dir;
    for (int i = 1; i < argc; ++i) {
        const std::string a = argv[i];
        if (a == "--date" && i + 1 < argc) date = argv[++i];
        else if (a == "--store" && i + 1 < argc) store = argv[++i];
        else if (a == "--no-page") page = false;
        else if (a.size() > 1 && a[0] == '-') return std::fprintf(stderr, "%s\n", usage), 2;
        else if (dir.empty()) dir = a;
        else return std::fprintf(stderr, "%s\n", usage), 2;
    }
    if (dir.empty() || !std::filesystem::is_directory(dir)) return std::fprintf(stderr, "%s\n", usage), 2;
    if (date.empty()) {  // today-2025-12-12 -> 2025-12-12; a directory without a date says so
        const std::string leaf = dir.filename().string();
        const auto at = leaf.rfind("today-");
        date = at == std::string::npos ? leaf : leaf.substr(at + 6);
    }

    std::vector<Step> steps;
    for (const auto& line : lines_of(dir / "summary.csv")) {
        if (line.empty()) continue;
        const auto f = split(line, ',');
        if (f.size() < 3) continue;
        steps.push_back({f[0], std::strtol(f[1].c_str(), nullptr, 10), f[2]});
    }
    if (steps.empty()) return std::fprintf(stderr, "no summary.csv rows in %s (run scripts/daily.sh first)\n", dir.string().c_str()), 2;

    // replay.tsv: locate, symbol, msgs, book_msgs, errors, max_orders, bbo_changes, crossed, locked,
    // max_cross_ms, crossed_trading, executed, hidden, cross, check_fail, bbo_hash
    std::vector<Symbol> syms;
    const auto replay = lines_of(dir / "replay.tsv");
    for (std::size_t i = 1; i < replay.size(); ++i) {
        const auto f = ws_split(replay[i]);
        if (f.size() < 3 || f[1] == "-") continue;
        const long msgs = std::strtol(f[2].c_str(), nullptr, 10);
        const long fail = f.size() >= 2 ? std::strtol(f[f.size() - 2].c_str(), nullptr, 10) : 0;
        syms.push_back({f[1], msgs, fail});
    }
    std::sort(syms.begin(), syms.end(), [](const Symbol& a, const Symbol& b) { return a.msgs > b.msgs; });

    long msgs = 0, fails = 0;
    for (const auto& s : syms) msgs += s.msgs, fails += s.fail;

    // day.tsv: what daily.sh measured, one key per line. The page formats these rather than
    // recomputing them; a rate derived from a process wall time is not the rate the tool reported.
    std::string day_symbols, day_msgs_s, day_rate, day_fail, day_shortfall, day_store, day_synthetic;
    for (const auto& line : lines_of(dir / "day.tsv")) {
        const auto f = split(line, '\t');
        if (f.size() < 2) continue;
        if (f[0] == "symbols") day_symbols = f[1];
        else if (f[0] == "messages") day_msgs_s = f[1];
        else if (f[0] == "rate_mps") day_rate = f[1];
        else if (f[0] == "check_fail") day_fail = f[1];
        else if (f[0] == "shortfall") day_shortfall = f[1];
        else if (f[0] == "store") day_store = f[1];
        else if (f[0] == "synthetic") day_synthetic = f[1];
    }
    const bool synthetic = day_synthetic == "1";
    if (store.empty()) store = day_store;

    std::string shortfall = day_shortfall.empty() ? "unreported" : day_shortfall;
    for (const auto& s : steps)
        if (s.name == "exec") shortfall = s.what;
    {
        const auto ex = lines_of(dir / "exec.tsv");
        for (const auto& line : ex) {  // is_bps<TAB>value rows, same shape as the backtest summary
            const auto f = split(line, '\t');
            if (f.size() >= 2 && f[0] == "is_bps") shortfall = report::num(std::atof(f[1].c_str())) + " bp";
        }
    }

    std::printf("today\tdate\t%s\ntoday\tstore\t%s\ntoday\tsymbols\t%s\ntoday\tmessages\t%s\n", date.c_str(),
                store.empty() ? "-" : store.c_str(), day_symbols.empty() ? std::to_string(syms.size()).c_str() : day_symbols.c_str(),
                day_msgs_s.empty() ? std::to_string(msgs).c_str() : day_msgs_s.c_str());
    std::printf("today\trate_mps\t%s\ntoday\tcheck_fail\t%s\ntoday\tshortfall\t%s\ntoday\tsynthetic\t%s\n",
                day_rate.empty() ? "-" : day_rate.c_str(),
                day_fail.empty() ? std::to_string(fails).c_str() : day_fail.c_str(), shortfall.c_str(),
                synthetic ? "1" : "0");
    for (const auto& s : steps) std::printf("today\tstep\t%s\t%ld\t%s\n", s.name.c_str(), s.ms, s.what.c_str());
    if (!page) return 0;

    std::vector<std::pair<std::string, std::string>> cards = {
        {"day", date},
        {"symbols replayed", day_symbols.empty() ? std::to_string(syms.size()) : day_symbols},
        {"messages", day_msgs_s.empty() ? std::to_string(msgs) : day_msgs_s},
        {"replay rate", day_rate.empty() ? "unreported" : day_rate + " M/s"},
        {"book invariant failures", day_fail.empty() ? std::to_string(fails) : day_fail},
        {"twap 50k shortfall", shortfall},
    };
    std::vector<std::vector<std::string>> step_rows;
    for (const auto& s : steps) step_rows.push_back({s.name, std::to_string(s.ms) + " ms", s.what});
    std::vector<std::vector<std::string>> sym_rows;
    for (std::size_t i = 0; i < syms.size() && i < 10; ++i)
        sym_rows.push_back({syms[i].name, std::to_string(syms[i].msgs), std::to_string(syms[i].fail)});

    std::string body;
    if (synthetic)
        body += "<p class=note><b>Synthetic day.</b> This is gen_day's queue-reactive order flow, one simulated "
                "instrument of a market, written to exercise the tools. The numbers below are "
                "real measurements of a fake day. Nothing on this page is a claim about Nasdaq.</p>";
    body += report::cards(cards);
    body += "<h2>The bundle</h2><p>Every step below ran once, on this day, in this directory. The "
            "timings are wall clock on one machine and are not a benchmark.</p>";
    body += report::table({"step", "time", "outcome"}, step_rows);
    body += "<h2>The busiest symbols</h2><p>Messages completed per symbol, and whether the book came "
            "back to a consistent state after each one.</p>";
    body += report::table({"symbol", "messages", "invariant failures"}, sym_rows);
    body += "<h2>What one day of one venue cannot show</h2>";
    body += synthetic ? "<p>This page is one synthetic session, replayed once."
                      : "<p>This page is one session of Nasdaq's own feed, replayed once.";
    body +=
        " It cannot show whether the "
        "numbers hold on another day: a single session has one drift, one volatility regime and one set "
        "of open and close auctions, so every curve here is a sample of one. It cannot show anything "
        "about a venue Nasdaq does not carry, or about an order that Nasdaq did not print. And it cannot "
        "show whether a strategy would have made money that day — the tools measure the day's own "
        "microstructure, its execution costs and its surveillance leads, not a backtest of a decision "
        "this repository would have taken.</p>"
        "<p>What it does show is that the pipeline is in the present tense: a specific dated session, "
        "replayed end to end, with the invariant check as the first claim on the page.</p>";
    if (syms.empty())
        body += "<p class=note>replay.tsv had no named symbol rows, so the symbol tables are empty.</p>";
    const std::string title = "LobIQ, " + date;
    const std::string sub = (synthetic ? std::string("a synthetic day, not a market") :
                                                 (store.empty() ? std::string("one Nasdaq day")
                                                                : "one Nasdaq day: " + store)) +
                            " — replayed, measured, dated. Nothing on this page was chosen after the fact.";
    report::write_file((dir / "index.html").string(), report::page(title, sub, body));
    std::printf("today\tpage\t%s\n", (dir / "index.html").string().c_str());
    return 0;
}
