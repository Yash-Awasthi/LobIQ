#pragma once

// Schedules for working a parent order over a window: the fraction of it that should be done by
// time t (docs/METHODS.md "Optimal execution on the replayed book"). Pure functions of time (and
// of the market's own volume for POV), so they are tested without the engine.
//
// Units, throughout: ticks (ITCH fixed point, 100 per cent), lots of `lot` shares, seconds. The
// Almgren-Chriss inputs are sigma (ticks per sqrt second), eta (ticks * s per lot: temporary
// impact per unit rate), gamma (ticks per lot: permanent impact) and lambda (1 / (ticks * lot):
// risk aversion); their products make kappa * tau dimensionless.

#include <algorithm>
#include <cmath>

namespace lobiq::backtest::execution {

// TWAP: a straight line from nothing done to all of it.
inline double linear_done(double frac) { return std::clamp(frac, 0.0, 1.0); }

// POV: a share of the market's traded volume, so the parent never takes more than `rate` of the
// volume that actually printed since the window opened.
inline double pov_done(double market_shares, double rate) {
    return std::max(0.0, market_shares) * std::clamp(rate, 0.0, 1.0);
}

// Almgren and Chriss (2000): holdings x_j = X sinh(kappa (T - t_j)) / sinh(kappa T), so the
// shares done by t are 1 - sinh(kappa (T - t)) / sinh(kappa T) of the parent. kappa comes from
// cosh(kappa tau) = 1 + lambda sigma^2 tau^2 / (2 eta_tilde) with eta_tilde = eta - gamma tau / 2,
// the closed form docs/METHODS.md "Models" draws. lambda = 0, or permanent impact heavy enough to
// make eta_tilde zero, leaves TWAP: the schedule is the risk-neutral one.
struct AlmgrenChriss {
    double sigma = 0.25;   // ticks / sqrt(s), the mid's volatility over the window
    double eta = 6.0;      // ticks * s / lot, temporary impact per unit of trading rate
    double gamma = 0.02;   // ticks / lot, permanent impact
    double lambda = 0.01;  // 1 / (ticks * lot), risk aversion: 0 is TWAP
    double tau_s = 60.0;   // the interval the closed form is solved on, s

    // kappa * tau: what the closed form solves for. Also negative of nothing: clamped at 0.
    double kappa_tau() const {
        if (!(lambda > 0)) return 0.0;
        const double eta_tilde = eta - 0.5 * gamma * tau_s;
        if (!(eta_tilde > 0)) return 0.0;
        const double want = 1.0 + lambda * sigma * sigma * tau_s * tau_s / (2 * eta_tilde);
        return std::acosh(std::max(1.0, want));
    }

    double kappa() const { return tau_s > 0 ? kappa_tau() / tau_s : 0.0; }

    // Fraction of the parent done by `t` seconds into a window of `window_s` seconds.
    double done(double t, double window_s) const {
        if (!(window_s > 0)) return 1.0;
        const double frac = std::clamp(t / window_s, 0.0, 1.0);
        const double a = kappa() * window_s;  // kappa * T
        if (!(a > 1e-9)) return frac;         // the risk-neutral limit is TWAP
        const double f = frac;
        // sinh(a(1-f)) / sinh(a) written as exp(-a f) times a ratio of two 1 - exp(-2x), so a
        // front-loaded schedule with a in the hundreds does not overflow.
        double ratio;
        if (a > 300) {
            ratio = std::exp(-a * f);
        } else {
            const double b = a * (1 - f);
            ratio = std::exp(-a * f) * (-std::expm1(-2 * b)) / (-std::expm1(-2 * a));
        }
        return std::clamp(1.0 - ratio, 0.0, 1.0);
    }
};

}  // namespace lobiq::backtest::execution
