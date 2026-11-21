// The book's update path, compiled with -fno-exceptions.
//
// This file is the assertion: with -fno-exceptions a `throw` anywhere in the inline code it instantiates is
// a compile error, so keeping this target green is a proof that no message the feed can deliver makes the
// book unwind. It is not a unit test of the book's arithmetic (tests/book_test.cpp is) — it walks the same
// update path and checks the same invariants, and would fail to build the moment somebody puts a throw, a
// std::vector::at, a std::stoi or anything else that reports failure by throwing back into src/book.
//
// Both books are covered: TickBook is the one the feed drives, MapBook is the reference the differential
// test in scripts/diff_books.sh replays against.
#include <cstdint>
#include <cstdio>
#include <vector>

#include "book/map_book.hpp"
#include "book/tick_book.hpp"

using namespace lobiq::book;

namespace {

int failures = 0;

void expect(bool ok, const char* what) {
    if (!ok) {
        std::fprintf(stderr, "no_throw: %s\n", what);
        ++failures;
    }
}

// The shape of a real session: orders arrive, some are filled in part, some are cancelled, some are replaced
// at a new price, and the book is asked for its best bid and offer after each step.
template <class Book>
void walk(Book& b, std::uint64_t base_ref) {
    constexpr std::uint32_t kPx = 10'000;
    // Buys below the offer and sells above the bid, so the book the checks look at is a real one.
    for (std::uint32_t i = 0; i < 64; ++i)
        expect(b.add(base_ref + i, i % 2 ? Side::Sell : Side::Buy, 100 + i % 7,
                     i % 2 ? kPx + 1 + i % 4 : kPx - 1 - i % 4, i),
               "add accepted");
    expect(b.order_count() == 64, "sixty-four orders live");

    // Partial fill, then a cancel of the remainder: neither may throw on an order that is not there.
    expect(b.execute(base_ref + 3, 50), "execute half");
    expect(!b.execute(base_ref + 999, 1), "execute of an unknown order is a false, not a throw");
    expect(b.cancel(base_ref + 4, 10), "cancel part");
    expect(!b.cancel(base_ref + 4, 10'000), "over-cancel is a false");
    expect(b.erase(base_ref + 5), "erase");
    expect(!b.erase(base_ref + 5), "erase twice is a false");

    // A replace moves an order's price; a replace onto a live reference is refused.
    expect(b.replace(base_ref + 6, base_ref + 6, 77, kPx - 5, 99), "replace to a new price");
    expect(!b.replace(base_ref + 7, base_ref + 8, 10, kPx, 100), "replace onto a live reference is a false");
    expect(!b.replace(base_ref + 999, base_ref + 1000, 10, kPx, 101), "replace of an unknown order is a false");

    const Bbo bbo = b.bbo();
    expect(bbo.bid_px > 0 && bbo.ask_px > 0 && bbo.bid_px < bbo.ask_px, "book is not crossed");
    expect(b.check(), "book invariants hold");
}

}  // namespace

int main() {
    TickBook tick;
    walk(tick, 1'000);

    // A checkpoint round trip: the image path is on the same header, and it reports a full vector by
    // returning false rather than by throwing through the update loop.
    std::vector<std::uint8_t> image;
    expect(tick.save(image), "save fits");
    expect(!image.empty(), "image is not empty");
    TickBook loaded;
    expect(loaded.load(image.data(), image.size()), "load accepts what save wrote");
    expect(loaded.check(), "loaded book's invariants hold");
    expect(loaded.order_count() == tick.order_count(), "loaded book holds the same number of orders");
    const Bbo a = tick.bbo(), c = loaded.bbo();
    expect(a.bid_px == c.bid_px && a.bid_qty == c.bid_qty && a.ask_px == c.ask_px && a.ask_qty == c.ask_qty,
           "loaded book's top of book matches");

    MapBook map;
    walk(map, 5'000);

    if (failures == 0) std::printf("no_throw: the book update path holds under -fno-exceptions\n");
    return failures == 0 ? 0 : 1;
}
