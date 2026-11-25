#pragma once

// The one exception type the tree throws, tagged with the layer that raised it.
//
// Before this header every layer threw std::runtime_error, so a caller could only ask "did something fail"
// and had to match on message text to find out what. One type with a Layer tag answers the question a caller
// actually has — which layer — without a class per layer that would differ only in its name, and it derives
// from std::runtime_error so the existing `catch (const std::runtime_error&)` sites and `EXPECT_THROW(...,
// std::runtime_error)` tests keep working unchanged.
//
// The book's update path does not use this (D34): it reports a refused update with a bool, because a
// per-message loop should not carry an unwind table. Everything that can fail for a reason a caller has to
// handle — a config file that does not parse, a socket that closed, a message that is not JSON, a size limit
// — throws this, with the layer named at the throw site.

#include <stdexcept>
#include <string>
#include <utility>

namespace lobiq {

enum class Layer {
    Core,
    Book,
    Data,
    Feed,
    Engine,
    Exec,
    Pm,
    Net,
    Backtest,
    Report,
    Options,
    Sources,
    Strategy,
    Surveil,
    Apps,
};

// The layer as it is written in a log line or a report.
inline const char* layer_name(Layer layer) {
    switch (layer) {
        case Layer::Core: return "core";
        case Layer::Book: return "book";
        case Layer::Data: return "data";
        case Layer::Feed: return "feed";
        case Layer::Engine: return "engine";
        case Layer::Exec: return "exec";
        case Layer::Pm: return "pm";
        case Layer::Net: return "net";
        case Layer::Backtest: return "backtest";
        case Layer::Report: return "report";
        case Layer::Options: return "options";
        case Layer::Sources: return "sources";
        case Layer::Strategy: return "strategy";
        case Layer::Surveil: return "surveil";
        case Layer::Apps: return "apps";
    }
    return "unknown";
}

class Error : public std::runtime_error {
   public:
    // The message is unchanged from what the throw site used to pass: logs, report lines and two tests read
    // it, and the layer is data for a caller rather than text for a reader.
    Error(Layer layer, const std::string& what) : std::runtime_error(what), layer_(layer) {}
    Error(Layer layer, const char* what) : std::runtime_error(what), layer_(layer) {}
    Layer layer() const { return layer_; }

   private:
    Layer layer_;
};

}  // namespace lobiq
