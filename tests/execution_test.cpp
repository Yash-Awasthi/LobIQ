// Schedules of the execution strategies (src/backtest/execution.hpp): TWAP, POV and the
// Almgren-Chriss closed form, the last one against the numbers studio/test_models.mjs fixes for
// the same formula in the studio's Models tab.

#include <gtest/gtest.h>

#include <cmath>

#include "backtest/execution.hpp"

using namespace lobiq::backtest;

TEST(Execution, TwapIsStraightAndClamped) {
    EXPECT_DOUBLE_EQ(execution::linear_done(0.0), 0.0);
    EXPECT_DOUBLE_EQ(execution::linear_done(0.25), 0.25);
    EXPECT_DOUBLE_EQ(execution::linear_done(1.0), 1.0);
    EXPECT_DOUBLE_EQ(execution::linear_done(-2.0), 0.0);
    EXPECT_DOUBLE_EQ(execution::linear_done(3.0), 1.0);
}

TEST(Execution, PovIsAShareOfPrintedVolume) {
    EXPECT_DOUBLE_EQ(execution::pov_done(0.0, 0.1), 0.0);
    EXPECT_DOUBLE_EQ(execution::pov_done(50'000.0, 0.1), 5'000.0);
    EXPECT_DOUBLE_EQ(execution::pov_done(50'000.0, 0.0), 0.0);   // never takes more than asked
    EXPECT_DOUBLE_EQ(execution::pov_done(50'000.0, 2.0), 50'000.0);  // and never more than printed
    EXPECT_DOUBLE_EQ(execution::pov_done(-10.0, 0.1), 0.0);
}

// The closed form of docs/METHODS.md "Models": X shares over T, kappa from
// cosh(kappa tau) = 1 + lambda sigma^2 tau^2 / (2 eta_tilde). These are the numbers
// studio/test_models.mjs checks, so the two implementations of one formula cannot drift apart.
TEST(Execution, AlmgrenChrissMatchesTheStudioModel) {
    execution::AlmgrenChriss ac;
    ac.sigma = 0.95;
    ac.eta = 2.5e-6;
    ac.gamma = 2.5e-7;
    ac.tau_s = 0.1;  // T / N = 1 s / 10 intervals
    const double T = 1.0;

    ac.lambda = 0;
    EXPECT_NEAR(ac.done(0.5 * T, T), 0.5, 1e-12);  // risk neutral: the straight line
    EXPECT_NEAR(ac.done(0.1 * T, T), 0.1, 1e-12);
    EXPECT_NEAR(ac.kappa(), 0.0, 1e-12);

    ac.lambda = 1e-6;
    EXPECT_NEAR(ac.kappa(), 0.6022494735, 1e-9);
    EXPECT_NEAR(ac.done(0.5 * T, T), 0.5218430147, 1e-9);
    EXPECT_NEAR(ac.done(0.1 * T, T), 0.1100610798, 1e-9);

    ac.lambda = 1e-5;
    EXPECT_NEAR(ac.kappa(), 1.9019000913, 1e-9);
    EXPECT_NEAR(ac.done(0.5 * T, T), 0.6638136939, 1e-9);
    EXPECT_NEAR(ac.done(0.1 * T, T), 0.1819206918, 1e-9);
}

TEST(Execution, AlmgrenChrissRunsFromNothingToAllOfItAndFrontLoads) {
    execution::AlmgrenChriss a, b;
    a.lambda = 1e-5;
    b.lambda = 1e-3;  // more risk aversion
    for (const double f : {0.0, 0.1, 0.25, 0.5, 0.75, 1.0}) {
        const double t = f * 600.0;
        EXPECT_NEAR(a.done(0.0, 600.0), 0.0, 1e-12);  // starts with nothing done
        EXPECT_NEAR(a.done(600.0, 600.0), 1.0, 1e-12);  // and ends with the parent done
        EXPECT_GE(a.done(t, 600.0), f - 1e-12);       // never behind the straight line
        EXPECT_GE(b.done(t, 600.0), a.done(t, 600.0) - 1e-12);  // more urgency, more up front
        for (const double g : {0.1, 0.2, 0.3})
            EXPECT_GE(a.done(t + g * 600.0, 600.0), a.done(t, 600.0) - 1e-12);  // monotone
    }
}

// Permanent impact heavy enough to erase the convexity (eta_tilde <= 0) leaves TWAP, and a schedule
// that is far front-loaded must still be finite: the ratio is computed through exp, not sinh.
TEST(Execution, AlmgrenChrissDegeneratesToTwapWhenTheClosedFormBreaks) {
    execution::AlmgrenChriss ac;
    ac.lambda = 1.0;
    ac.eta = 1e-9;
    ac.gamma = 1.0;  // eta - gamma tau / 2 < 0
    EXPECT_DOUBLE_EQ(ac.kappa_tau(), 0.0);
    EXPECT_NEAR(ac.done(300.0, 600.0), 0.5, 1e-12);

    execution::AlmgrenChriss steep;
    steep.lambda = 1e6;  // kappa * T far above one: done nearly at once
    const double d = steep.done(300.0, 600.0);
    EXPECT_TRUE(std::isfinite(d));
    EXPECT_GT(d, 0.99);
    EXPECT_DOUBLE_EQ(steep.done(600.0, 600.0), 1.0);
    // A window so long that kappa * T overflows sinh: the exp branch keeps the ratio finite.
    const double long_window = steep.done(0.5e6, 1e6);
    EXPECT_TRUE(std::isfinite(long_window));
    EXPECT_NEAR(long_window, 1.0, 1e-9);
}
