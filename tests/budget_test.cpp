#include <gtest/gtest.h>

#include <array>
#include <cmath>
#include <limits>
#include <span>

#include "backtest/budget.hpp"

using lobiq::backtest::crossing;
using lobiq::backtest::largest_under;

namespace {

// A latency ladder that pays 0 bp at 0 us and more as the wire slows down: 0, 5, 50, 500 us.
constexpr std::array<double, 4> kLatency{0, 5, 50, 500};
// Cost in bp at each rung. The 5 us rung is free, so the curve touches zero twice.
constexpr std::array<double, 4> kCost{0.0, 0.0, 2.0, 4.0};
// A shortfall curve that rises with order size: 100 shares 1 bp, 1000 shares 4 bp.
constexpr std::array<double, 3> kSize{100, 1000, 5000};
constexpr std::array<double, 3> kShortfall{1.0, 4.0, 9.0};

}  // namespace

TEST(Budget, CrossingInterpolatesBetweenRungs) {
    // 3 bp lies between the 50 us (2 bp) and 500 us (4 bp) rungs, so it is halfway along that line.
    const double us = crossing(kLatency, kCost, 3.0);
    EXPECT_NEAR(us, 275.0, 1e-9);
}

TEST(Budget, CrossingOnAKnotReturnsThatKnot) {
    EXPECT_DOUBLE_EQ(crossing(kLatency, kCost, 2.0), 50.0);
    EXPECT_DOUBLE_EQ(crossing(kLatency, kCost, 0.0), 0.0);  // the first rung that touches it
    EXPECT_DOUBLE_EQ(crossing(kLatency, kCost, 4.0), 500.0);
}

TEST(Budget, CrossingBeyondTheCurveIsNaN) {
    // A target no rung reaches: the honest answer is "not measured", not the last rung.
    EXPECT_TRUE(std::isnan(crossing(kLatency, kCost, 4.5)));
}

TEST(Budget, CrossingBelowTheCurveIsNaN) {
    // Costs start at 1 bp: a 0 bp budget was already met before the first measurement, so there is no
    // crossing to report. Returning 100 would put a decision on a point nobody measured.
    EXPECT_TRUE(std::isnan(crossing(kSize, kShortfall, 0.5)));
}

TEST(Budget, CrossingWithNoDataIsNaN) {
    constexpr std::span<const double> empty;
    EXPECT_TRUE(std::isnan(crossing(empty, empty, 1.0)));
    EXPECT_TRUE(std::isnan(largest_under(empty, empty, 1.0)));
}

TEST(Budget, CrossingWithMismatchedLengthsIsNaN) {
    constexpr std::array<double, 2> short_y{1.0, 2.0};
    EXPECT_TRUE(std::isnan(crossing(kSize, short_y, 2.0)));
    EXPECT_TRUE(std::isnan(largest_under(kSize, short_y, 2.0)));
}

TEST(Budget, CrossingWithANaNLevelIsNaN) {
    EXPECT_TRUE(std::isnan(crossing(kLatency, kCost, std::nan(""))));
    EXPECT_TRUE(std::isnan(largest_under(kLatency, kCost, std::nan(""))));
}

TEST(Budget, LargestUnderInterpolatesTheLastSizedOrder) {
    // "What is the biggest order whose shortfall stays under 2 bp?" Between 100 (1 bp) and 1000 (4 bp).
    const double qty = largest_under(kSize, kShortfall, 2.0);
    EXPECT_NEAR(qty, 100.0 + (2.0 - 1.0) * (1000.0 - 100.0) / (4.0 - 1.0), 1e-9);
    EXPECT_NEAR(qty, 400.0, 1e-9);
}

TEST(Budget, LargestUnderOnAKnotReturnsThatKnot) {
    EXPECT_DOUBLE_EQ(largest_under(kSize, kShortfall, 4.0), 1000.0);
}

TEST(Budget, LargestUnderWhenEverythingFitsReturnsTheLargestMeasured) {
    EXPECT_DOUBLE_EQ(largest_under(kSize, kShortfall, 100.0), 5000.0);
}

TEST(Budget, LargestUnderWhenNothingFitsIsNaN) {
    EXPECT_TRUE(std::isnan(largest_under(kSize, kShortfall, 0.5)));
}

TEST(Budget, SingleRungIsEitherAKnotOrNaN) {
    constexpr std::array<double, 1> x{250.0};
    constexpr std::array<double, 1> y{3.0};
    EXPECT_DOUBLE_EQ(crossing(x, y, 3.0), 250.0);
    EXPECT_TRUE(std::isnan(crossing(x, y, 3.5)));
    EXPECT_DOUBLE_EQ(largest_under(x, y, 3.0), 250.0);
    EXPECT_TRUE(std::isnan(largest_under(x, y, 2.5)));
}

TEST(Budget, CrossingTakesTheFirstMatchOnANonMonotoneCurve) {
    // A maker's edge can come back at a worse latency (inventory effects). "First crossing" is the
    // contract, so the answer is the early one, not the last one.
    constexpr std::array<double, 4> x{0, 10, 20, 30};
    constexpr std::array<double, 4> y{0.0, 2.0, 1.0, 3.0};
    EXPECT_DOUBLE_EQ(crossing(x, y, 1.5), 7.5);
}

TEST(Budget, ZeroWidthIntervalDoesNotDivideByZero) {
    constexpr std::array<double, 2> x{10.0, 20.0};
    constexpr std::array<double, 2> y{2.0, 2.0};  // flat at 2 bp
    EXPECT_TRUE(std::isnan(crossing(x, y, 2.5)));
    EXPECT_DOUBLE_EQ(crossing(x, y, 2.0), 10.0);  // on a knot: the measurement answers
}

TEST(Budget, ACurveWithAHoleAnswersNothing) {
    // A tool that printed no shortfall for one rung leaves NaN in the curve. Reading across the hole
    // would invent the point the caller asked to have measured. quiet_NaN is the constexpr spelling:
    // std::nan("") is a library call, and GCC folds it inside a constant expression where Clang does
    // not (which is why the compiler matrix exists).
    constexpr std::array<double, 3> y{1.0, std::numeric_limits<double>::quiet_NaN(), 9.0};
    EXPECT_TRUE(std::isnan(crossing(kSize, y, 5.0)));
    EXPECT_TRUE(std::isnan(largest_under(kSize, y, 5.0)));
}
