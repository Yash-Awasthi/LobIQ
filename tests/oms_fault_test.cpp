// The five venue faults from the plan, driven through the real Oms, Ledger, Exposure and Risk.
// The reports are the ones src/exec/sim_venue.hpp emits: an ack or fill may be dropped, a report may
// be duplicated, a disconnect holds reports until the window ends, and a settlement may fail. Each
// test states the recovery the code implements and what the kill switch does, if anything.

#include "exec/oms.hpp"

#include <gtest/gtest.h>

#include <cstddef>
#include <cstdint>
#include <vector>

using namespace lobiq::exec;
using S = OrdState;

namespace {

constexpr Usd kCap = 1'000'000 * kDollar;
constexpr Ns kSec = 1'000'000'000;
constexpr Qty kQty = 10 * kShare;
constexpr Px kPx = 4000;

struct Rig {
    Ledger ledger{kCap};
    Exposure exp;
    Risk risk;
    OmsConfig cfg;
    Oms oms{3, risk, exp, ledger, cfg};
    lobiq::pm::MarketRules rules;
    MarketView mv;
    std::vector<VenueReq> sent;
    Ns now = kSec;

    Rig() {
        ledger.ensure(2), exp.ensure(2, 1), risk.ensure(2), oms.ensure(2);
        rules.tick = 10;
        mv = {4000, 4100, true, false, &rules};
    }
    auto sink() {
        return [this](const VenueReq& r) { sent.push_back(r); };
    }
    std::uint64_t submit(Side side = Side::Buy, Qty q = kQty, Px px = kPx, Reject* why = nullptr) {
        return oms.submit({0, side, Tif::Gtc, false, 0, px, q, 0}, mv, now, sink(), why);
    }
    void deliver(const VenueRpt& r) { oms.on_report(r, now, [](const Order&, OrdEvent, Qty, Px) {}); }

    VenueRpt ack(std::uint64_t cl) const { return {VenueRpt::Ack, VenueRpt::Live, 0, 0, 0, 0, cl, 77, 0, 0}; }
    VenueRpt fill(std::uint64_t cl, std::uint64_t id, Qty q, Px px = kPx) const {
        return {VenueRpt::Fill, VenueRpt::None, 0, px, q, taker_fee(q, px, rules), cl, 77, id, 0};
    }
    VenueRpt fill_no_fee(std::uint64_t cl, std::uint64_t id, Qty q, Px px = kPx) const {
        return {VenueRpt::Fill, VenueRpt::None, 0, px, q, 0, cl, 77, id, 0};
    }
    VenueRpt plain(std::uint64_t cl, VenueRpt::Kind k) const { return {k, VenueRpt::None, 0, 0, 0, 0, cl, 77, 0, 0}; }
    VenueRpt status(std::uint64_t cl, VenueRpt::Venue v, Qty cum) const {
        return {VenueRpt::Status, v, 0, 0, cum, 0, cl, 77, 0, 0};
    }
    VenueRpt settle(std::uint64_t cl, std::uint64_t id, bool ok) const {
        return {ok ? VenueRpt::Settled : VenueRpt::SettleFailed, VenueRpt::None, 0, 0, 0, 0, cl, 77, id, 0};
    }

    void ack_timeout() {
        sent.clear();
        oms.on_timer(now + cfg.ack_timeout, sink());
        now += cfg.ack_timeout;
    }
    Usd reserved_cash() const { return ledger.cash() - ledger.available_cash(); }
};

// Nothing traded: cash, cost, position, fees and exposure are back at the opening balance.
void expect_empty_books(const Rig& g) {
    EXPECT_EQ(g.ledger.pos(0), 0);
    EXPECT_EQ(g.ledger.cost(0), 0);
    EXPECT_EQ(g.ledger.cash(), kCap);
    EXPECT_EQ(g.ledger.fees(), 0);
    EXPECT_EQ(g.ledger.realised(), 0);
    EXPECT_EQ(g.ledger.available_cash(), g.ledger.cash());
    EXPECT_EQ(g.ledger.pending_fills(), 0u);
    EXPECT_TRUE(g.ledger.identity_holds());
    EXPECT_EQ(g.oms.open_orders(), 0u);
    EXPECT_EQ(g.exp.open(0), 0u);
    EXPECT_EQ(g.exp.buy_usd(0), 0);
    EXPECT_FALSE(g.oms.frozen(0));
}

// A cancelled, rejected or expired order leaves the reservation and the exposure at zero.
void expect_cut_flat(const Rig& g, std::uint64_t cl, S state) {
    const Order* op = g.oms.order(cl);
    ASSERT_NE(op, nullptr);
    EXPECT_TRUE(terminal(op->state));
    EXPECT_EQ(op->state, state);
    EXPECT_EQ(op->cum, 0);
    EXPECT_EQ(op->cash_left, 0);
    EXPECT_EQ(op->fee_left, 0);
    EXPECT_EQ(op->pos_left, 0);
    expect_empty_books(g);
}

// A fully filled order: shares and cost on the books, the report fees charged, nothing reserved.
void expect_filled_flat(const Rig& g, std::uint64_t cl, Qty qty, Usd fee) {
    const Order* op = g.oms.order(cl);
    ASSERT_NE(op, nullptr);
    EXPECT_EQ(op->state, S::Filled);
    EXPECT_EQ(op->cum, qty);
    EXPECT_EQ(op->cash_left, 0);
    EXPECT_EQ(op->fee_left, 0);
    EXPECT_EQ(op->pos_left, 0);
    EXPECT_EQ(g.ledger.pos(0), qty);
    EXPECT_EQ(g.ledger.cost(0), notional(kPx, qty));
    EXPECT_EQ(g.ledger.cash(), kCap - notional(kPx, qty) - fee);
    EXPECT_EQ(g.ledger.fees(), fee);
    EXPECT_EQ(g.ledger.realised(), 0);
    EXPECT_EQ(g.ledger.available_cash(), g.ledger.cash());
    EXPECT_EQ(g.ledger.pending_fills(), static_cast<std::size_t>(op->nfills));
    EXPECT_TRUE(g.ledger.identity_holds());
    EXPECT_EQ(g.oms.open_orders(), 0u);
    EXPECT_EQ(g.exp.open(0), 0u);
    EXPECT_EQ(g.exp.buy_usd(0), 0);
    EXPECT_FALSE(g.oms.frozen(0));
}

}  // namespace

// A lost ack leaves the order PendingNew until the ack timeout turns it Unknown: the token freezes,
// a Status goes out, and a new order on that token is refused with Frozen, not Killed. A late ack
// then resolves it to Live and the order fills to the last share; the kill switch never trips.
TEST(OmsFault, DroppedAckTimesOutFreezesThenALateAckResolves) {
    Rig g;
    const std::uint64_t cl = g.submit();
    ASSERT_NE(cl, 0u);
    ASSERT_EQ(g.oms.order(cl)->state, S::PendingNew);
    const Usd full = notional(kPx, kQty) + taker_fee(kQty, kPx, g.rules);
    EXPECT_EQ(g.reserved_cash(), full);

    g.ack_timeout();  // the ack is still lost
    EXPECT_EQ(g.oms.order(cl)->state, S::Unknown);
    EXPECT_TRUE(g.oms.frozen(0));
    EXPECT_EQ(g.oms.timeouts(), 1u);
    EXPECT_EQ(g.oms.unknown_orders(), 1u);
    ASSERT_EQ(g.sent.size(), 1u);
    EXPECT_EQ(g.sent[0].kind, VenueReq::Status);
    EXPECT_EQ(g.sent[0].cl_id, cl);

    Reject why = Reject::None;
    EXPECT_EQ(g.submit(Side::Buy, kQty, kPx, &why), 0u);  // frozen, not killed
    EXPECT_EQ(why, Reject::Frozen);
    EXPECT_FALSE(g.risk.killed());
    EXPECT_EQ(g.risk.kill_reason(), KillReason::None);
    EXPECT_EQ(g.reserved_cash(), full);  // the blocked order never reserved

    g.deliver(g.ack(cl));  // arrives after the timeout, as V13 allows
    EXPECT_EQ(g.oms.order(cl)->state, S::Live);
    EXPECT_FALSE(g.oms.frozen(0));
    EXPECT_EQ(g.oms.unknown_orders(), 0u);
    EXPECT_EQ(g.oms.illegal_count(), 0u);

    const Usd fee = taker_fee(kQty, kPx, g.rules);
    g.deliver(g.fill(cl, 101, kQty));
    expect_filled_flat(g, cl, kQty, fee);
    EXPECT_FALSE(g.risk.killed());

    // The token is open again: a fresh order is accepted, and rejecting it returns the books.
    g.now += kSec;
    const std::uint64_t again = g.submit();
    EXPECT_NE(again, 0u);
    g.deliver(g.plain(again, VenueRpt::Reject));
    EXPECT_EQ(g.oms.order(again)->state, S::Rejected);
    EXPECT_EQ(g.ledger.available_cash(), g.ledger.cash());
    EXPECT_TRUE(g.ledger.identity_holds());
    EXPECT_EQ(g.oms.open_orders(), 0u);
}

// The venue answers the timeout's Status with NotFound: the order never reached it, so the OMS ends
// it Rejected, releases the reservation and the exposure, and the switch stays down.
TEST(OmsFault, StatusNotFoundAfterADroppedAckRejectsAndReleases) {
    Rig g;
    const std::uint64_t cl = g.submit();
    ASSERT_NE(cl, 0u);
    g.ack_timeout();
    ASSERT_EQ(g.oms.order(cl)->state, S::Unknown);
    ASSERT_EQ(g.sent.size(), 1u);
    ASSERT_EQ(g.sent[0].kind, VenueReq::Status);

    g.deliver(g.status(cl, VenueRpt::NotFound, 0));
    expect_cut_flat(g, cl, S::Rejected);
    EXPECT_FALSE(g.oms.frozen(0));
    EXPECT_FALSE(g.risk.killed());
    EXPECT_EQ(g.risk.kill_reason(), KillReason::None);
}

// A lost fill is invisible to the OMS: the order stays Live and the books keep the pre-fill position.
// The venue resends every fill on a Status query, so the resent id applies once and the order reaches
// Filled; the status then agrees and nothing kills. A status that claims shares we never got is a
// Mismatch, and the tripped switch refuses new orders while cancels still go out.
TEST(OmsFault, DroppedFillIsRecoveredByTheResentFillOrTripsMismatch) {
    {
        Rig g;
        const std::uint64_t cl = g.submit();
        ASSERT_NE(cl, 0u);
        g.deliver(g.ack(cl));
        ASSERT_EQ(g.oms.order(cl)->state, S::Live);
        EXPECT_EQ(g.oms.order(cl)->cum, 0);

        const VenueRpt lost = g.fill(cl, 201, kQty);  // dropped by the link
        EXPECT_EQ(g.oms.order(cl)->state, S::Live);
        EXPECT_EQ(g.oms.order(cl)->cum, 0);
        EXPECT_EQ(g.ledger.pos(0), 0);
        EXPECT_EQ(g.oms.open_orders(), 1u);
        EXPECT_EQ(g.exp.open(0), 1u);
        EXPECT_FALSE(g.risk.killed());  // alone, the order manager cannot see the loss

        g.deliver(lost);  // the venue resends its fills, same fill id
        EXPECT_EQ(g.oms.order(cl)->state, S::Filled);
        EXPECT_EQ(g.oms.order(cl)->cum, kQty);
        g.deliver(g.status(cl, VenueRpt::Filled, kQty));
        EXPECT_EQ(g.oms.mismatches(), 0u);
        EXPECT_EQ(g.oms.duplicates(), 0u);
        EXPECT_EQ(g.oms.illegal_count(), 0u);
        expect_filled_flat(g, cl, kQty, taker_fee(kQty, kPx, g.rules));
        EXPECT_FALSE(g.risk.killed());
    }
    {
        Rig g;
        const std::uint64_t cl = g.submit();
        ASSERT_NE(cl, 0u);
        g.deliver(g.ack(cl));
        g.deliver(g.status(cl, VenueRpt::Filled, kQty));  // shares we never saw
        EXPECT_EQ(g.oms.mismatches(), 1u);
        EXPECT_EQ(g.risk.kill_reason(), KillReason::Mismatch);
        EXPECT_EQ(g.oms.illegal_count(), 0u);  // a disagreement, not an illegal report
        EXPECT_EQ(g.ledger.pos(0), 0);         // the books did not move

        Reject why = Reject::None;
        EXPECT_EQ(g.submit(Side::Buy, kQty, kPx, &why), 0u);
        EXPECT_EQ(why, Reject::Killed);
        g.sent.clear();
        g.oms.cancel_all(g.now, g.sink());
        ASSERT_EQ(g.sent.size(), 1u);  // a kill cancels, it does not block cancels
        EXPECT_EQ(g.sent[0].kind, VenueReq::Cancel);
        EXPECT_EQ(g.sent[0].cl_id, cl);
    }
}

// At-least-once delivery repeats a fill id: the second copy is counted and ignored, and the order
// still fills to the last share with one ledger entry per distinct fill.
TEST(OmsFault, DuplicateFillAppliesOnceAndTheOrderStillFills) {
    Rig g;
    const std::uint64_t cl = g.submit();
    ASSERT_NE(cl, 0u);
    g.deliver(g.ack(cl));
    const VenueRpt f = g.fill(cl, 301, 4 * kShare);
    g.deliver(f);
    g.deliver(f);  // the same report again
    EXPECT_EQ(g.oms.duplicates(), 1u);
    EXPECT_EQ(g.oms.order(cl)->state, S::Partial);
    EXPECT_EQ(g.oms.order(cl)->cum, 4 * kShare);
    EXPECT_EQ(g.oms.order(cl)->nfills, 1u);
    EXPECT_EQ(g.ledger.pos(0), 4 * kShare);
    EXPECT_EQ(g.ledger.pending_fills(), 1u);
    EXPECT_EQ(g.ledger.cash(), kCap - notional(kPx, 4 * kShare) - taker_fee(4 * kShare, kPx, g.rules));
    EXPECT_FALSE(g.risk.killed());

    g.deliver(g.fill(cl, 302, 6 * kShare));
    const Usd fee = taker_fee(4 * kShare, kPx, g.rules) + taker_fee(6 * kShare, kPx, g.rules);
    expect_filled_flat(g, cl, kQty, fee);

    g.deliver(g.fill(cl, 302, 6 * kShare));  // a duplicate after the terminal state
    EXPECT_EQ(g.oms.duplicates(), 2u);
    EXPECT_EQ(g.oms.order(cl)->cum, kQty);
    EXPECT_EQ(g.oms.illegal_count(), 0u);
    EXPECT_FALSE(g.risk.killed());
}

// A disconnect holds every report, so the ack misses its deadline and the order turns Unknown with
// the token frozen; the Status request is held too. On reconnect the held ack resolves the order to
// Live with no kill, and a fill still reaches Filled. A kill during the outage (operator) sends the
// cancel for the Unknown order, blocks new orders, and the CancelAck lands the order Cancelled.
TEST(OmsFault, DisconnectHoldsReportsAndTheOrderResolvesOrIsCancelledByAKill) {
    {
        Rig g;
        const std::uint64_t cl = g.submit();
        ASSERT_NE(cl, 0u);
        g.ack_timeout();  // the ack is held by the disconnected link
        EXPECT_EQ(g.oms.order(cl)->state, S::Unknown);
        EXPECT_TRUE(g.oms.frozen(0));
        ASSERT_EQ(g.sent.size(), 1u);
        EXPECT_EQ(g.sent[0].kind, VenueReq::Status);

        g.deliver(g.ack(cl));  // reconnect: the held ack arrives first
        EXPECT_EQ(g.oms.order(cl)->state, S::Live);
        EXPECT_FALSE(g.oms.frozen(0));
        g.deliver(g.status(cl, VenueRpt::Live, 0));  // and the answer to the held Status
        EXPECT_EQ(g.oms.order(cl)->state, S::Live);
        EXPECT_EQ(g.oms.mismatches(), 0u);
        g.deliver(g.fill(cl, 401, kQty));
        expect_filled_flat(g, cl, kQty, taker_fee(kQty, kPx, g.rules));
        EXPECT_FALSE(g.risk.killed());  // a timeout is not an illegal report
    }
    {
        Rig g;
        const std::uint64_t cl = g.submit();
        ASSERT_NE(cl, 0u);
        g.ack_timeout();
        ASSERT_EQ(g.oms.order(cl)->state, S::Unknown);

        g.risk.kill(KillReason::Operator, g.now);
        g.sent.clear();
        g.oms.cancel_all(g.now, g.sink());
        ASSERT_EQ(g.sent.size(), 1u);
        EXPECT_EQ(g.sent[0].kind, VenueReq::Cancel);
        EXPECT_EQ(g.sent[0].cl_id, cl);
        EXPECT_EQ(g.oms.order(cl)->state, S::Unknown);  // cancel_all leaves the frozen state alone
        EXPECT_EQ(g.risk.kill_reason(), KillReason::Operator);

        Reject why = Reject::None;
        EXPECT_EQ(g.submit(Side::Buy, kQty, kPx, &why), 0u);
        EXPECT_EQ(why, Reject::Killed);

        g.deliver(g.plain(cl, VenueRpt::CancelAck));  // the cancel wins the race
        expect_cut_flat(g, cl, S::Cancelled);
        EXPECT_EQ(g.risk.kill_reason(), KillReason::Operator);
    }
}

// A failed settlement is the opposite fill with the fee refunded (Ledger::failed): the position and
// the cost go back to zero and the cash to capital, the order stays Filled because settlement is not
// an order transition, and there is no deficit, so no kill. If the shares were already sold, undoing
// the buy leaves a short and a deficit; the risk tick then kills with Deficit and blocks orders.
TEST(OmsFault, FailedSettlementRefundsTheFillAndDeficitTripsTheSwitchAfterASale) {
    {
        Rig g;
        const std::uint64_t cl = g.submit();
        ASSERT_NE(cl, 0u);
        g.deliver(g.ack(cl));
        const VenueRpt f = g.fill(cl, 501, kQty);
        const Usd fee = f.fee;
        g.deliver(f);
        ASSERT_EQ(g.oms.order(cl)->state, S::Filled);
        ASSERT_EQ(g.ledger.pos(0), kQty);

        g.deliver(g.settle(cl, 501, false));
        EXPECT_EQ(g.oms.settle_failures(), 1u);
        EXPECT_EQ(g.oms.orphan_settlements(), 0u);
        EXPECT_EQ(g.oms.order(cl)->state, S::Filled);
        EXPECT_EQ(g.oms.order(cl)->cum, kQty);
        expect_empty_books(g);  // fee included: fees() == 0 and cash() == kCap
        EXPECT_EQ(g.ledger.pending_fills(), 0u);
        EXPECT_NE(fee, 0);

        const Px mid[2] = {kPx, 0}, liq[2] = {kPx, 0};
        g.risk.on_tick(g.ledger, mid, liq, g.now);
        EXPECT_FALSE(g.risk.killed());
        EXPECT_EQ(g.ledger.deficits(), 0u);

        g.deliver(g.settle(cl, 501, false));  // a second failure is an orphan, not a second undo
        EXPECT_EQ(g.oms.orphan_settlements(), 1u);
        EXPECT_EQ(g.oms.settle_failures(), 1u);
    }
    {
        Rig g;
        const std::uint64_t buy = g.submit();
        ASSERT_NE(buy, 0u);
        g.deliver(g.ack(buy));
        g.deliver(g.fill_no_fee(buy, 601, kQty));
        ASSERT_EQ(g.ledger.pos(0), kQty);

        g.now += kSec;
        const std::uint64_t sell = g.submit(Side::Sell);
        ASSERT_NE(sell, 0u);
        g.deliver(g.ack(sell));
        g.deliver(g.fill_no_fee(sell, 602, kQty));
        ASSERT_EQ(g.ledger.pos(0), 0);

        g.deliver(g.settle(buy, 601, false));  // the shares we sold were never delivered
        EXPECT_EQ(g.oms.settle_failures(), 1u);
        EXPECT_EQ(g.ledger.pos(0), -kQty);
        EXPECT_EQ(g.ledger.deficits(), 1u);

        const Px mark[2] = {kPx, 0};
        g.risk.on_tick(g.ledger, mark, mark, g.now);
        EXPECT_EQ(g.risk.kill_reason(), KillReason::Deficit);

        Reject why = Reject::None;
        EXPECT_EQ(g.submit(Side::Buy, kQty, kPx, &why), 0u);
        EXPECT_EQ(why, Reject::Killed);
        g.sent.clear();
        g.oms.cancel_all(g.now, g.sink());
        EXPECT_EQ(g.sent.size(), 0u);  // both orders are terminal, so there is nothing to cancel
        EXPECT_EQ(g.oms.open_orders(), 0u);
        EXPECT_EQ(g.ledger.available_cash(), g.ledger.cash());
    }
}
