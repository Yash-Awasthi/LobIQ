#pragma once

// Turning a measured curve into a decision (docs/METHODS.md "From a ladder to a budget"). Two
// interpolations, both allocation-free and both honest about the case they cannot answer:
//
//   crossing(x, y, level)     the first x where the curve reaches `level`, straight lines between
//                             the measured points; NaN when the curve never reaches it.
//   largest_under(x, y, limit) the largest x whose curve value is still at or under `limit`; NaN
//                             when the curve is already over it at the first measured point.
//
// A latency ladder is x = one-way latency in microseconds and y = cost in basis points; a shortfall
// curve is x = order size and y = shortfall in basis points. Both questions are the same shape, so
// both use this file. Neither function invents a point outside the measured span: past the last
// knot there is no measurement, so there is no answer.
//
// NaN is the answer, not zero and not the last knot, because the caller is about to print a
// decision. "Your cost target is met at every latency up to 2.5 ms" and "I have no idea past
// 2.5 ms" must not look the same on a page.

#include <cmath>
#include <cstddef>
#include <span>

namespace lobiq::backtest {

namespace detail {
// A curve with a hole in it (a tool that printed no shortfall for a rung) answers nothing: reading
// across the hole would be inventing the very point the caller wanted measured.
inline bool finite_curve(std::span<const double> x, std::span<const double> y) {
    if (x.size() != y.size() || x.empty()) return false;
    for (const double v : y)
        if (!std::isfinite(v)) return false;
    return true;
}
// Straight-line interpolation between two measured points at `level`; `level` must lie between them
// (inclusive), and a zero-width interval returns the left one rather than dividing by zero.
inline double interpolate(double x0, double y0, double x1, double y1, double level) {
    if (y1 == y0) return x0;
    return x0 + (level - y0) * (x1 - x0) / (y1 - y0);
}
}  // namespace detail

// First x where y(x) == level, along straight lines between the measured (x[i], y[i]) pairs.
// NaN when the span is empty, when the lengths differ, or when no interval brackets the level.
inline double crossing(std::span<const double> x, std::span<const double> y, double level) {
    if (!detail::finite_curve(x, y) || std::isnan(level)) return std::nan("");
    for (std::size_t i = 0; i < y.size(); ++i) {
        if (y[i] == level) return x[i];  // exactly on a knot: the measurement itself is the answer
        if (i + 1 == y.size()) break;
        const bool below = y[i] < level;
        const bool next_reaches = below ? y[i + 1] >= level : y[i + 1] <= level;
        if (next_reaches) return detail::interpolate(x[i], y[i], x[i + 1], y[i + 1], level);
    }
    return std::nan("");
}

// Largest x whose y(x) is at or under `limit`, for a curve that rises with x (latency up, cost up;
// size up, shortfall up). NaN when the span is empty, when the lengths differ, or when y is already
// over `limit` at x[0] — then nothing measured is under it and there is no answer to give.
inline double largest_under(std::span<const double> x, std::span<const double> y, double limit) {
    if (!detail::finite_curve(x, y) || std::isnan(limit)) return std::nan("");
    if (y[0] > limit) return std::nan("");
    if (y.back() <= limit) return x.back();  // every measured point is under the limit
    for (std::size_t i = 1; i < y.size(); ++i) {
        if (y[i] <= limit) continue;  // the scan returns at the first point over the limit
        return detail::interpolate(x[i - 1], y[i - 1], x[i], y[i], limit);
    }
    return std::nan("");
}

}  // namespace lobiq::backtest
