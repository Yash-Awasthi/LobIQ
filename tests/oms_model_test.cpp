// Model check for the OMS order state machine. The transition table below is transcribed from the
// report handling in src/exec/oms.hpp; the cells are exercised through the real Oms, Ledger and
// Exposure, so a change to the machine that the table does not describe is a red test. The second
// block gives every state a ledger postcondition: what a state must show in cash, shares, fees,
// reservations and open exposure. The property walks the table at random and checks that identity
// after every step.

#include "exec/oms.hpp"

#include <gtest/gtest.h>
#include <rapidcheck.h>
#include <rapidcheck/gtest.h>

#include <array>
#include <cstddef>
#include <cstdio>
#include <string>
#include <vector>

using namespace lobiq::exec;
using S = OrdState;

namespace {

constexpr Usd kCap = 1'000'000 * kDollar;
constexpr Ns kSec = 1'000'000'000;
constexpr Qty kQty = 10 * kShare;  // every order here buys this many shares at its limit price

struct Rig {
    Ledger ledger{kCap};
    Exposure exp;
    Risk risk;
    Oms oms{3, risk, exp, ledger};
    lobiq::pm::MarketRules rules;
    MarketView mv;
    std::vector<VenueReq> sent;
    std::uint64_t fill_id = 1;

    Rig() {
        ledger.ensure(2), exp.ensure(2, 1), risk.ensure(2), oms.ensure(2);
        rules.tick = 10;
        mv = {4000, 4100, true, false, &rules};
    }
    auto sink() {
        return [this](const VenueReq& r) { sent.push_back(r); };
    }
    std::uint64_t buy(Qty q = kQty, Px px = 4000) {
        return oms.submit({0, Side::Buy, Tif::Gtc, false, 0, px, q, 0}, mv, kSec, sink());
    }
    void report(VenueRpt r) { oms.on_report(r, kSec, [](const Order&, OrdEvent, Qty, Px) {}); }
    void ack(std::uint64_t cl) { report({VenueRpt::Ack, VenueRpt::Live, 0, 0, 0, 0, cl, 77, 0, 0}); }
    void fill(std::uint64_t cl, Qty q, Px px = 4000) { report({VenueRpt::Fill, VenueRpt::None, 0, px, q, 0, cl, 77, fill_id++, 0}); }
    void plain(std::uint64_t cl, VenueRpt::Kind k) { report({k, VenueRpt::None, 0, 0, 0, 0, cl, 77, 0, 0}); }
    void status(std::uint64_t cl, VenueRpt::Venue v) {
        report({VenueRpt::Status, v, 0, 0, oms.order(cl)->cum, 0, cl, 77, 0, 0});
    }
};

enum Ev { Ack, Reject, FillPart, FillAll, CancelReq, CancelAck, CancelReject, Expired, StatusLive, StatusCancelled, StatusNotFound, Timeout, kEv };
const char* kEvName[kEv] = {"Ack", "Reject", "FillPart", "FillAll", "CancelReq", "CancelAck", "CancelReject", "Expired", "StatusLive", "StatusCancelled", "StatusNotFound", "Timeout"};
const char* kStName[] = {"PendingNew", "Live", "Partial", "PendingCancel", "Filled", "Cancelled", "Rejected", "Expired", "Unknown"};
constexpr int kStates = 9;
static_assert(kStates == static_cast<int>(S::Unknown) + 1, "one table row per OrdState");

constexpr int X = -1;  // the report is counted as illegal, the kill switch trips, the state stays put
// Expected state after [state][event], for the fixture the per-state test builds below (a 10-share
// buy; PendingCancel is reached after the ack, so a reject there has a venue id). Fill rows hold only
// while shares remain; the property below skips fills on a full order for that reason.
constexpr int kNext[kStates][kEv] = {
    /*          Ack                 Reject                FillPart              FillAll               CancelReq                CancelAck                CancelReject             Expired                 StatusLive              StatusCancelled        StatusNotFound          Timeout */
    /*PendingN*/ {int(S::Live),      int(S::Rejected),     int(S::Partial),      int(S::Filled),       int(S::PendingCancel),   int(S::Cancelled),       int(S::PendingNew),      int(S::Expired),        int(S::PendingNew),     int(S::PendingNew),    int(S::PendingNew),     int(S::Unknown)},
    /*Live    */ {int(S::Live),      X,                    int(S::Partial),      int(S::Filled),       int(S::PendingCancel),   int(S::Cancelled),       int(S::Live),            int(S::Expired),        int(S::Live),           int(S::Live),          int(S::Live),           int(S::Live)},
    /*Partial */ {int(S::Partial),   X,                    int(S::Partial),      int(S::Filled),       int(S::PendingCancel),   int(S::Cancelled),       int(S::Partial),         int(S::Expired),        int(S::Partial),        int(S::Partial),       int(S::Partial),        int(S::Partial)},
    /*PendCxl */ {int(S::PendingCancel), X,                 int(S::PendingCancel), int(S::Filled),      int(S::PendingCancel),   int(S::Cancelled),       int(S::Live),            int(S::Expired),        int(S::PendingCancel),  int(S::PendingCancel), int(S::PendingCancel),  int(S::Unknown)},
    /*Filled  */ {int(S::Filled),    X,                    X,                    X,                    int(S::Filled),          X,                       int(S::Filled),          X,                      int(S::Filled),         int(S::Filled),        int(S::Filled),         int(S::Filled)},
    /*Cancelld*/ {int(S::Cancelled), X,                    int(S::Cancelled),    int(S::Cancelled),    int(S::Cancelled),       int(S::Cancelled),       int(S::Cancelled),       X,                      int(S::Cancelled),      int(S::Cancelled),     int(S::Cancelled),      int(S::Cancelled)},
    /*Rejected*/ {X,                 int(S::Rejected),     X,                    X,                    int(S::Rejected),        X,                       int(S::Rejected),        X,                      int(S::Rejected),       int(S::Rejected),      int(S::Rejected),       int(S::Rejected)},
    /*Expired */ {int(S::Expired),   X,                    int(S::Expired),      int(S::Expired),      int(S::Expired),         X,                       int(S::Expired),         int(S::Expired),        int(S::Expired),        int(S::Expired),       int(S::Expired),        int(S::Expired)},
    /*Unknown */ {int(S::Live),      int(S::Rejected),     int(S::Unknown),      int(S::Filled),       int(S::Unknown),         int(S::Cancelled),       int(S::Live),            int(S::Expired),        int(S::Live),           int(S::Cancelled),     int(S::Rejected),       int(S::Unknown)},
};

// Two cells resolve to the state the fills left behind: an unexplained ack / live status / cancel
// reject on Unknown, and a cancel reject after a partial fill.
S next_state(int s, int e, bool has_fill) {
    const int t = kNext[s][e];
    if (t == X) return static_cast<S>(s);
    if (has_fill && (s == int(S::Unknown) ? (e == Ack || e == CancelReject || e == StatusLive) : (s == int(S::PendingCancel) && e == CancelReject)))
        return S::Partial;
    return static_cast<S>(t);
}

// Ledger postcondition per state, from Oms::finish/resolve and the reservations in Oms::submit.
struct LedgerShape {
    bool cash_reserved;  // the order still holds (part of) the buy reservation
    bool exposure_open;  // the order still counts as open exposure
    bool token_frozen;   // the token is frozen while the order is Unknown
};
constexpr LedgerShape kShape[kStates] = {
    /*PendingNew */ {true, true, false},
    /*Live       */ {true, true, false},
    /*Partial    */ {true, true, false},
    /*PendingCxl */ {true, true, false},
    /*Filled     */ {false, false, false},
    /*Cancelled  */ {false, false, false},
    /*Rejected   */ {false, false, false},
    /*Expired    */ {false, false, false},
    /*Unknown    */ {true, true, true},
};

std::uint64_t reach(Rig& g, S s) {
    const std::uint64_t cl = g.buy();
    switch (s) {
        case S::PendingNew: break;
        case S::Live: g.ack(cl); break;
        case S::Partial: g.ack(cl), g.fill(cl, 4 * kShare); break;
        case S::PendingCancel: g.ack(cl), g.oms.cancel(cl, kSec, g.sink()); break;
        case S::Filled: g.ack(cl), g.fill(cl, kQty); break;
        case S::Cancelled: g.ack(cl), g.oms.cancel(cl, kSec, g.sink()), g.plain(cl, VenueRpt::CancelAck); break;
        case S::Rejected: g.plain(cl, VenueRpt::Reject); break;
        case S::Expired: g.ack(cl), g.plain(cl, VenueRpt::Expired); break;
        case S::Unknown: g.oms.on_timer(kSec + 10 * kSec, g.sink()); break;
    }
    return cl;
}

// One event, through the real Oms. `filled` returns the quantity this event asked to trade.
void step(Rig& g, std::uint64_t cl, Ev e, Ns now, Qty* filled) {
    if (filled) *filled = 0;
    const Order& o = *g.oms.order(cl);
    const Qty left = o.in.qty - o.cum;
    switch (e) {
        case Ack: g.ack(cl); break;
        case Reject: g.plain(cl, VenueRpt::Reject); break;
        case FillPart: {
            const Qty q = left > 1 ? (left - 1 < kShare ? left - 1 : kShare) : kShare;
            g.fill(cl, q);  // left == 0: an over-fill, which the machine must reject
            if (filled) *filled = q;
            break;
        }
        case FillAll: {
            const Qty q = left > 0 ? left : kShare;  // no shares left: an over-fill, which is illegal
            g.fill(cl, q);
            if (filled) *filled = q;
            break;
        }
        case CancelReq: g.oms.cancel(cl, now, g.sink()); break;
        case CancelAck: g.plain(cl, VenueRpt::CancelAck); break;
        case CancelReject: g.plain(cl, VenueRpt::CancelReject); break;
        case Expired: g.plain(cl, VenueRpt::Expired); break;
        case StatusLive: g.status(cl, VenueRpt::Live); break;
        case StatusCancelled: g.status(cl, VenueRpt::Cancelled); break;
        case StatusNotFound: g.status(cl, VenueRpt::NotFound); break;
        case Timeout: g.oms.on_timer(now, g.sink()); break;
        default: break;
    }
}

void check_state_ledger(const Rig& g, std::uint64_t cl, const std::string& at) {
    const Order* op = g.oms.order(cl);
    ASSERT_NE(op, nullptr) << at;
    const Order& o = *op;
    const int st = static_cast<int>(o.state);
    ASSERT_GE(st, 0) << at;
    ASSERT_LT(st, kStates) << at;
    const LedgerShape sh = kShape[st];
    EXPECT_EQ(g.ledger.pos(0), o.cum) << at;                                          // shares bought == cumulative fill
    EXPECT_EQ(g.ledger.pending_fills(), static_cast<std::size_t>(o.nfills)) << at;    // one ledger entry per fill
    EXPECT_TRUE(g.ledger.identity_holds()) << at;                                     // cash - capital + cost == realised - fees
    EXPECT_EQ(g.ledger.cash(), kCap - notional(o.in.px, o.cum)) << at;                // only fills move cash here
    EXPECT_EQ(g.ledger.cost(0), notional(o.in.px, o.cum)) << at;
    EXPECT_EQ(g.ledger.realised(), 0) << at;
    EXPECT_EQ(g.ledger.fees(), 0) << at;
    if (sh.cash_reserved) {
        EXPECT_EQ(g.ledger.cash() - g.ledger.available_cash(), o.cash_left + o.fee_left) << at;
        EXPECT_GT(o.cash_left + o.fee_left, 0) << at;
    } else {
        EXPECT_EQ(g.ledger.available_cash(), g.ledger.cash()) << at;
        EXPECT_EQ(o.cash_left + o.fee_left, 0) << at;
    }
    EXPECT_EQ(g.oms.open_orders(), sh.exposure_open ? 1u : 0u) << at;
    EXPECT_EQ(g.exp.open(0), sh.exposure_open ? 1u : 0u) << at;
    EXPECT_EQ(g.exp.buy_usd(0), sh.exposure_open ? notional(o.in.px, o.in.qty - o.cum) : 0) << at;
    EXPECT_EQ(g.oms.frozen(0), sh.token_frozen) << at;
}

}  // namespace

TEST(OmsModel, TableIsClosedAndEveryStateIsReachable) {
    for (int s = 0; s < kStates; ++s)
        for (int e = 0; e < kEv; ++e) {
            const int t = kNext[s][e];
            if (t == X) continue;
            ASSERT_GE(t, 0) << kStName[s] << " + " << kEvName[e];
            ASSERT_LT(t, kStates) << kStName[s] << " + " << kEvName[e];
        }
    std::array<bool, kStates> seen{};
    std::vector<int> todo{static_cast<int>(S::PendingNew)};
    seen[static_cast<int>(S::PendingNew)] = true;
    for (std::size_t i = 0; i < todo.size(); ++i)
        for (int e = 0; e < kEv; ++e)
            for (const bool filled : {false, true}) {
                if (kNext[todo[i]][e] == X) continue;
                const int t = static_cast<int>(next_state(todo[i], e, filled));
                if (!seen[t]) seen[t] = true, todo.push_back(t);
            }
    for (int s = 0; s < kStates; ++s) EXPECT_TRUE(seen[s]) << kStName[s];
    EXPECT_EQ(todo.size(), static_cast<std::size_t>(kStates));
}

TEST(OmsModel, EveryTerminalOrFilledTransitionHasALedgerEntry) {
    int checked = 0, neutral = 0;
    for (int s = 0; s < kStates; ++s)
        for (int e = 0; e < kEv; ++e) {
            Rig g;
            const std::uint64_t cl = reach(g, static_cast<S>(s));
            ASSERT_EQ(static_cast<int>(g.oms.order(cl)->state), s) << kStName[s];
            const bool has_fill = g.oms.order(cl)->cum > 0;
            const int t = kNext[s][e];
            Qty filled = 0;
            step(g, cl, static_cast<Ev>(e), kSec + 10 * kSec, &filled);
            const std::string at = std::string(kStName[s]) + " + " + kEvName[e];
            if (t == X) {
                EXPECT_EQ(g.oms.illegal_count(), 1u) << at;
                EXPECT_EQ(g.risk.kill_reason(), KillReason::Internal) << at;
                EXPECT_EQ(static_cast<int>(g.oms.order(cl)->state), s) << at;
                check_state_ledger(g, cl, at);  // a rejected report must not touch the books
                continue;
            }
            EXPECT_EQ(g.oms.illegal_count(), 0u) << at;
            EXPECT_EQ(static_cast<int>(g.oms.order(cl)->state), static_cast<int>(next_state(s, e, has_fill))) << at;
            if (filled == 0 && !terminal(static_cast<S>(t))) {
                ++neutral;  // legal, but it does not end the state and does not trade
                continue;
            }
            check_state_ledger(g, cl, at);
            ++checked;
        }
    EXPECT_GT(checked, 0);
    EXPECT_GT(neutral, 0);
    std::printf("model cells: %d states x %d events = %d, %d terminal/fill, %d neutral\n", kStates, kEv, kStates * kEv, checked, neutral);
}

// Random walk over the table: every step is a cell the table calls legal from the current state, so
// the kill switch must stay untouched. Bounded to rapidcheck's default 100 cases, at most 24 steps
// and 3 timeouts each, which keeps the run quick.
RC_GTEST_PROP(OmsModel, LedgerReconcilesUnderRandomLegalEvents, ()) {
    Rig g;
    const std::uint64_t cl = g.buy();
    Ns now = kSec;
    Qty filled_qty = 0, filled_notional = 0;
    std::uint64_t fills = 0;
    int timers = 0;
    const int steps = *rc::gen::inRange(1, 25);
    for (int i = 0; i < steps; ++i) {
        const Order& before = *g.oms.order(cl);
        std::vector<int> legal;
        for (int e = 0; e < kEv; ++e) {
            if (kNext[static_cast<int>(before.state)][e] == X) continue;
            if (e == FillPart && before.in.qty - before.cum < 2) continue;  // needs a partial left to take
            if (e == FillAll && before.in.qty == before.cum) continue;      // a full order takes no more shares
            if (e == Timeout && timers >= 3) continue;
            legal.push_back(e);
        }
        RC_ASSERT(!legal.empty());
        const int e = *rc::gen::elementOf(legal);
        const bool had_fill = before.cum > 0;
        const Px px = before.in.px;
        const S expect = next_state(static_cast<int>(before.state), e, had_fill);
        if (e == Timeout) ++timers, now += 6 * kSec;
        Qty filled = 0;
        step(g, cl, static_cast<Ev>(e), now, &filled);
        if (e == FillPart || e == FillAll) {
            RC_ASSERT(filled > 0);
            filled_qty += filled;
            filled_notional += notional(px, filled);
            ++fills;
        }
        RC_ASSERT(g.oms.illegal_count() == 0);
        RC_ASSERT(!g.risk.killed());
        const Order* op = g.oms.order(cl);
        RC_ASSERT(op != nullptr);
        RC_ASSERT(static_cast<int>(op->state) == static_cast<int>(expect));
        // Cash, shares and fees reconcile, and the order is in a state the table names.
        RC_ASSERT(op->cum == filled_qty);
        RC_ASSERT(g.ledger.pos(0) == filled_qty);
        RC_ASSERT(g.ledger.cash() == kCap - filled_notional);
        RC_ASSERT(g.ledger.cost(0) == filled_notional);
        RC_ASSERT(g.ledger.pending_fills() == static_cast<std::size_t>(fills));
        RC_ASSERT(g.ledger.fees() == 0);
        RC_ASSERT(g.ledger.realised() == 0);
        RC_ASSERT(g.ledger.identity_holds());
        const int st = static_cast<int>(op->state);
        RC_ASSERT(st >= 0 && st < kStates);
        if (kShape[st].cash_reserved) {
            RC_ASSERT(g.ledger.cash() - g.ledger.available_cash() == op->cash_left + op->fee_left);
            RC_ASSERT(op->cash_left + op->fee_left > 0);
        } else {
            RC_ASSERT(g.ledger.available_cash() == g.ledger.cash());
            RC_ASSERT(op->cash_left == 0 && op->fee_left == 0);
        }
        RC_ASSERT(g.oms.open_orders() == (kShape[st].exposure_open ? 1u : 0u));
        RC_ASSERT(g.oms.frozen(0) == kShape[st].token_frozen);
    }
}
