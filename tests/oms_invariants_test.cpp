// Drives the OMS through a fill/settle/cancel/expire/timeout sequence and checks, after every step,
// that exec/invariants.hpp reconciles the order table with the ledger to the last unit. Oms and
// Ledger both own a Pool and cannot be copied, so the planted mismatch is a single reserved unit
// added through Ledger's public reservation call; it must name that one invariant and both numbers.

#include "exec/invariants.hpp"

#include <gtest/gtest.h>

#include <cstddef>
#include <string>
#include <vector>

using namespace lobiq::exec;

namespace {

constexpr Usd kCap = 1'000'000 * kDollar;
constexpr Ns kSec = 1'000'000'000;
constexpr Qty kQty = 10 * kShare;
constexpr Px kPx = 4000;

struct Rig {
    Ledger ledger{kCap};
    Exposure exp;
    Risk risk;
    Oms oms{3, risk, exp, ledger};
    lobiq::pm::MarketRules rules;
    MarketView mv;
    std::vector<VenueReq> sent;
    std::uint64_t fill_id = 1;
    Ns now = kSec;

    Rig() {
        ledger.ensure(2), exp.ensure(2, 1), risk.ensure(2), oms.ensure(2);
        rules.tick = 10;
        mv = {4000, 4100, true, false, &rules};
    }
    auto sink() {
        return [this](const VenueReq& r) { sent.push_back(r); };
    }
    std::uint64_t submit(Side side, Qty q, Px px) {
        return oms.submit({0, side, Tif::Gtc, false, 0, px, q, 0}, mv, now, sink());
    }
    void deliver(const VenueRpt& r) { oms.on_report(r, now, [](const Order&, OrdEvent, Qty, Px) {}); }
    void ack(std::uint64_t cl) { deliver({VenueRpt::Ack, VenueRpt::Live, 0, 0, 0, 0, cl, 77, 0, 0}); }
    void fill(std::uint64_t cl, Qty q, Px px) {
        deliver({VenueRpt::Fill, VenueRpt::None, 0, px, q, taker_fee(q, px, rules), cl, 77, fill_id++, 0});
    }
    void plain(std::uint64_t cl, VenueRpt::Kind k) { deliver({k, VenueRpt::None, 0, 0, 0, 0, cl, 77, 0, 0}); }
    void settle(std::uint64_t id, bool ok) {
        deliver({ok ? VenueRpt::Settled : VenueRpt::SettleFailed, VenueRpt::None, 0, 0, 0, 0, 0, 77, id, 0});
    }
};

// The transitions already assert through LOBIQ_ASSERT_INVARIANTS; repeating the check here keeps a
// silently compiled-out macro from passing and prints every broken invariant and both numbers.
void expect_clean(const Rig& g, const char* at) {
    const std::vector<Violation> broken = check_invariants(g.oms, g.ledger);
    std::string msg;
    for (const Violation& v : broken) msg += "\n  " + v.describe();
    ASSERT_TRUE(broken.empty()) << at << msg;
}

}  // namespace

TEST(OmsInvariants, EveryTransitionReconcilesToTheLastUnit) {
    Rig g;
    std::uint64_t cl = g.submit(Side::Buy, kQty, kPx);
    ASSERT_NE(cl, 0u);
    expect_clean(g, "submit buy");

    g.ack(cl);
    expect_clean(g, "ack");

    std::uint64_t id = g.fill_id;
    g.fill(cl, 4 * kShare, 3900);  // price improvement: the ledger books the fill price, not the limit
    expect_clean(g, "partial fill");

    g.settle(id, true);
    expect_clean(g, "settle partial");

    g.fill(cl, kQty - 4 * kShare, kPx);
    expect_clean(g, "fill to Filled");
    g.settle(g.fill_id - 1, true);
    expect_clean(g, "settle filled");
    EXPECT_EQ(g.ledger.pos(0), kQty);

    // A sell half of what is held: position, confirmed and cash all move the other way.
    cl = g.submit(Side::Sell, 5 * kShare, 4100);
    ASSERT_NE(cl, 0u);
    expect_clean(g, "submit sell");
    g.ack(cl);
    g.fill(cl, 5 * kShare, 4100);
    expect_clean(g, "sell fill");
    g.settle(g.fill_id - 1, true);
    expect_clean(g, "settle sell");
    EXPECT_EQ(g.ledger.pos(0), 5 * kShare);

    // A cancel that wins, a reject, and an order that times out into Unknown then resolves.
    cl = g.submit(Side::Buy, kQty, kPx);
    g.ack(cl);
    g.oms.cancel(cl, g.now, g.sink());
    expect_clean(g, "cancel request");
    g.plain(cl, VenueRpt::CancelAck);
    expect_clean(g, "cancel ack");

    cl = g.submit(Side::Buy, kQty, kPx);
    g.plain(cl, VenueRpt::Reject);
    expect_clean(g, "reject");

    cl = g.submit(Side::Buy, kQty, kPx);
    g.now += 6 * kSec;
    g.oms.on_timer(g.now, g.sink());
    expect_clean(g, "ack timeout");
    ASSERT_EQ(g.oms.order(cl)->state, OrdState::Unknown);
    g.deliver({VenueRpt::Status, VenueRpt::Live, 0, 0, 0, 0, cl, 77, 0, 0});
    expect_clean(g, "status live");
    g.plain(cl, VenueRpt::Expired);
    expect_clean(g, "expire");

    // A failed settlement undoes the fill on both sides.
    cl = g.submit(Side::Buy, kShare, kPx);
    g.ack(cl);
    id = g.fill_id;
    g.fill(cl, kShare, kPx);
    expect_clean(g, "fill before failed settlement");
    g.settle(id, false);
    expect_clean(g, "failed settlement");

    // Everything else flat: the freed order slot must not leave a tally behind.
    g.now += 120 * kSec;
    g.oms.on_timer(g.now, g.sink());
    expect_clean(g, "release finished orders");
    EXPECT_EQ(g.ledger.available_cash(), g.ledger.cash());
    EXPECT_TRUE(g.ledger.identity_holds());
}

TEST(OmsInvariants, AOneUnitReservedCashMismatchIsNamedWithBothNumbers) {
    Rig g;
    const std::uint64_t cl = g.submit(Side::Buy, kQty, kPx);
    ASSERT_NE(cl, 0u);
    g.ack(cl);
    g.fill(cl, 4 * kShare, kPx);
    expect_clean(g, "before the planted unit");
    ASSERT_GT(g.ledger.cash() - g.ledger.available_cash(), 0);

    g.ledger.reserve_cash(1);  // one unit of reserved cash nobody holds: 1e-10 USD
    const std::vector<Violation> broken = check_invariants(g.oms, g.ledger);
    ASSERT_EQ(broken.size(), 1u) << (broken.empty() ? std::string("no violation") : broken[0].describe());
    EXPECT_EQ(std::string(broken[0].check), "reserved_cash");
    EXPECT_EQ(broken[0].token, kAllTokens);
    EXPECT_EQ(broken[0].actual - broken[0].expected, 1);
    EXPECT_NE(broken[0].describe().find("reserved_cash"), std::string::npos);
    EXPECT_NE(broken[0].describe().find("actual"), std::string::npos);
    EXPECT_NE(broken[0].describe().find("expected"), std::string::npos);
}
