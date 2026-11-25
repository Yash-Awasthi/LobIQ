// One error type, tagged with the layer that raised it.
//
// Three things are asserted here: the tag survives a round trip through what() and layer(); the real throw
// sites carry their own layer (config parsing says pm, a store read says data); and no first-party file
// still throws a bare standard exception, so the rule cannot decay one convenient `throw std::runtime_error`
// at a time. The last check reads the source tree, which the test binary knows the location of through
// LOBIQ_SOURCE_DIR.
#include <gtest/gtest.h>

#include <filesystem>
#include <fstream>
#include <stdexcept>
#include <string>
#include <type_traits>
#include <vector>

#include "core/error.hpp"
#include "data/store.hpp"
#include "pm/config.hpp"

namespace {

namespace fs = std::filesystem;

// Every file the rule covers: the layers, the apps and the strategy plug-ins.
std::vector<fs::path> first_party_sources() {
    std::vector<fs::path> out;
    for (const char* dir : {"src", "apps", "strategies"}) {
        const fs::path root = fs::path(LOBIQ_SOURCE_DIR) / dir;
        if (!fs::exists(root)) continue;
        for (const auto& entry : fs::recursive_directory_iterator(root)) {
            if (!entry.is_regular_file()) continue;
            const std::string name = entry.path().filename().string();
            if (name.size() > 4 && (name.ends_with(".cpp") || name.ends_with(".hpp"))) out.push_back(entry.path());
        }
    }
    return out;
}

}  // namespace

TEST(Error, CarriesTheLayerAndTheMessageUnchanged) {
    const lobiq::Error e(lobiq::Layer::Data, "store: short read");
    EXPECT_EQ(e.layer(), lobiq::Layer::Data);
    EXPECT_STREQ(e.what(), "store: short read");
    // One type in the tree, still catchable where the standard type was caught before.
    EXPECT_TRUE((std::is_base_of_v<std::runtime_error, lobiq::Error>));
}

TEST(Error, EveryLayerHasAName) {
    for (const lobiq::Layer layer : {lobiq::Layer::Core, lobiq::Layer::Book, lobiq::Layer::Data, lobiq::Layer::Feed,
                                     lobiq::Layer::Engine, lobiq::Layer::Exec, lobiq::Layer::Pm, lobiq::Layer::Net,
                                     lobiq::Layer::Backtest, lobiq::Layer::Report, lobiq::Layer::Options,
                                     lobiq::Layer::Sources, lobiq::Layer::Strategy, lobiq::Layer::Surveil,
                                     lobiq::Layer::Apps})
        EXPECT_STRNE(lobiq::layer_name(layer), "unknown");
}

TEST(Error, TheConfigParserThrowsThePmLayer) {
    lobiq::pm::EngineParams p{};
    try {
        lobiq::pm::apply_config(p, "bogus = 2\n", "run/exec.cfg");
        FAIL() << "a bad key parsed";
    } catch (const lobiq::Error& e) {
        EXPECT_EQ(e.layer(), lobiq::Layer::Pm);
        EXPECT_STREQ(e.what(), "run/exec.cfg:1: unknown key bogus");
    }
}

TEST(Error, TheStoreThrowsTheDataLayer) {
    // A directory that does not exist: the reader's index load is the first thing that fails.
    try {
        lobiq::data::SymbolReader r("this/is/not/a/directory", 1);
        FAIL() << "a reader opened a directory that cannot exist";
    } catch (const lobiq::Error& e) {
        EXPECT_EQ(e.layer(), lobiq::Layer::Data);
    } catch (const std::exception& e) {
        FAIL() << "store threw something that is not a lobiq::Error: " << e.what();
    }
}

TEST(Error, NoFirstPartyFileThrowsABareStandardException) {
    // std::bad_alloc is not in the list: it is the allocator reporting, not a layer deciding.
    const std::vector<std::string> banned = {"throw std::runtime_error(", "throw std::logic_error(",
                                             "throw std::invalid_argument(", "throw std::length_error(",
                                             "throw std::out_of_range(", "throw std::domain_error("};
    std::vector<std::string> offenders;
    for (const fs::path& path : first_party_sources()) {
        std::ifstream in(path);
        std::string line;
        while (std::getline(in, line)) {
            if (line.find("//") == 0) continue;  // a comment may name the type it is explaining
            for (const std::string& bad : banned)
                if (line.find(bad) != std::string::npos)
                    offenders.push_back(path.filename().string() + ": " + line.substr(0, 80));
        }
    }
    EXPECT_TRUE(offenders.empty()) << "these throw a bare standard exception instead of lobiq::Error:\n"
                                   << [&] {
                                          std::string all;
                                          for (const std::string& o : offenders) all += "  " + o + "\n";
                                          return all;
                                      }();
}
