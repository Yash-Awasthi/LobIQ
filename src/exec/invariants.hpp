#pragma once

// Debug reconciliation between the order manager and the ledger: after every OMS transition the two
// must agree to the last unit in everything the OMS is the last writer of, and a caller whose session
// is the ledger's only trader can also reconcile position, cash and fees (InvariantScope::All). The
// per-transition check is compiled into Debug builds only (LOBIQ_ASSERT_INVARIANTS is a no-op under
// NDEBUG), so a Release build carries no checker code. oms.hpp includes this file at its end, where
// Oms is complete; the macro and the forward declaration live in oms.hpp so the transition methods
// can call the checker.

#include <cstdint>
#include <cstdio>
#include <stdexcept>
#include <string>
#include <vector>

#include "core/error.hpp"
#include "exec/ledger.hpp"
#include "exec/oms.hpp"
#include "exec/types.hpp"

namespace lobiq::exec {

// Which families of checks run. Owned covers what the OMS is the last writer of: the reservations it
// holds in the ledger, the exposure it feeds, and the fills it sends to settlement. All adds the
// ledger totals (position, cash, fees), which only the OMS writes when it is the session's only
// trader; a caller that also moves the same ledger by hand (merge, split, Ledger::resolve) must use
// Owned, because those trades are not in the OMS's order table and cannot be reconciled from it.
enum class InvariantScope { Owned, All };

inline constexpr std::uint32_t kAllTokens = ~0u;

struct Violation {
    const char* check;  // the invariant that broke, as it appears in the message
    std::uint32_t token;
    std::int64_t actual, expected;
    std::string describe() const;
};

inline std::string Violation::describe() const {
    char buf[256];
    if (token == kAllTokens)
        std::snprintf(buf, sizeof buf, "invariant `%s` broke: actual %lld, expected %lld", check,
                      static_cast<long long>(actual), static_cast<long long>(expected));
    else
        std::snprintf(buf, sizeof buf, "invariant `%s` broke on token %u: actual %lld, expected %lld", check,
                      static_cast<unsigned>(token), static_cast<long long>(actual), static_cast<long long>(expected));
    return buf;
}

// Empty when the OMS and the ledger agree. Each entry names the invariant and both numbers.
inline std::vector<Violation> check_invariants(const Oms& oms, const Ledger& ledger, InvariantScope scope = InvariantScope::All) {
    std::vector<Violation> out;
    const std::uint32_t nt = oms.token_count() > ledger.tokens() ? oms.token_count() : ledger.tokens();
    // The Debug checker runs after every OMS transition, so the per-token sums reuse one buffer per
    // thread instead of allocating three vectors per call: `assign` on a grown buffer does not allocate
    // and the steady-state allocation test holds in Debug too.
    static thread_local std::vector<Qty> reserved_pos;
    static thread_local std::vector<Usd> open_buy;
    static thread_local std::vector<std::uint32_t> open_count;
    reserved_pos.assign(nt, 0);
    open_buy.assign(nt, 0);
    open_count.assign(nt, 0);
    Usd reserved_cash = 0;
    std::uint32_t live = 0;
    Usd fill_notional = 0, fill_fees = 0;

    for (std::uint32_t t = 0; t < oms.token_count(); ++t) {
        const Oms::Totals x = oms.totals(t);
        fill_notional += x.notional, fill_fees += x.fee;
    }
    // What the order table says it still holds: reservations and exposure come from the live orders
    // alone, so a transition that forgets one side shows up here.
    const Pool<Order>& orders = oms.orders();
    for (std::uint32_t i = 0; i < oms.order_slots(); ++i) {
        const Order& o = orders[i];
        if (!o.cl_id || terminal(o.state)) continue;
        ++live;
        reserved_cash += o.cash_left + o.fee_left;
        if (o.in.token >= nt) continue;  // an order on a token nobody ensured: the per-token sums cannot hold it
        ++open_count[o.in.token];
        if (o.in.side == Side::Buy) open_buy[o.in.token] += notional(o.in.px, o.in.qty - o.cum);
        else reserved_pos[o.in.token] += o.pos_left;
    }

    for (std::uint32_t t = 0; t < nt; ++t) {
        const Oms::Totals x = oms.totals(t);
        const bool in_ledger = t < ledger.tokens();
        const Qty pos = in_ledger ? ledger.pos(t) : 0;
        if (scope == InvariantScope::All && pos != x.matched) out.push_back({"position", t, pos, x.matched});
        const Qty confirmed = in_ledger ? ledger.confirmed(t) : 0;
        if (confirmed != x.matched - x.pending) out.push_back({"matched_vs_confirmed", t, confirmed, x.matched - x.pending});
        if (in_ledger) {
            const Qty reserved = ledger.pos(t) - ledger.available_pos(t);
            if (reserved != reserved_pos[t]) out.push_back({"reserved_pos", t, reserved, reserved_pos[t]});
        }
        if (t < oms.token_count()) {
            const Exposure& exp = oms.exposure();
            if (exp.open(t) != open_count[t])
                out.push_back({"open_orders_token", t, static_cast<std::int64_t>(exp.open(t)), static_cast<std::int64_t>(open_count[t])});
            if (scope == InvariantScope::All && exp.buy_usd(t) != open_buy[t]) out.push_back({"open_notional", t, exp.buy_usd(t), open_buy[t]});
        }
    }
    if (scope == InvariantScope::All) {
        const Usd cash = ledger.capital() - fill_notional - fill_fees;
        if (ledger.cash() != cash) out.push_back({"cash", kAllTokens, ledger.cash(), cash});
        if (ledger.fees() != fill_fees) out.push_back({"fees", kAllTokens, ledger.fees(), fill_fees});
    }
    const Usd reserved = ledger.cash() - ledger.available_cash();
    if (reserved != reserved_cash) out.push_back({"reserved_cash", kAllTokens, reserved, reserved_cash});
    if (static_cast<std::int64_t>(live) != static_cast<std::int64_t>(oms.open_orders()))
        out.push_back({"open_orders", kAllTokens, static_cast<std::int64_t>(oms.open_orders()), static_cast<std::int64_t>(live)});
    if (static_cast<std::int64_t>(live) != static_cast<std::int64_t>(oms.exposure().open()))
        out.push_back({"exposure_open", kAllTokens, static_cast<std::int64_t>(oms.exposure().open()), static_cast<std::int64_t>(live)});
    return out;
}

// The Debug path: every broken invariant, then a failure that carries the numbers into the test log.
// Owned rather than All: the OMS is one writer of the ledger, not the only one. A caller that also
// merges, splits or resolves positions on the same ledger (src/pm/engine.hpp does all three) moves
// cash and shares the order table has no record of, and only that caller knows it; the totals are
// then reconciled by the test that owns the ledger end to end.
inline void assert_invariants(const Oms& oms, const Ledger& ledger, const char* file, int line) {
    const std::vector<Violation> broken = check_invariants(oms, ledger, InvariantScope::Owned);
    if (broken.empty()) return;
    std::string msg = std::string(file) + ":" + std::to_string(line) + ": OMS and ledger disagree (" +
                      std::to_string(broken.size()) + " invariant(s))";
    for (const Violation& v : broken) msg += "\n  " + v.describe();
    std::fputs(msg.c_str(), stderr);
    std::fputc('\n', stderr);
    throw Error(Layer::Exec, msg);
}

}  // namespace lobiq::exec
