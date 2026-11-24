// Line endings, as a behaviour: the same file with CR LF endings must parse to the same thing as the
// one with LF. These are the fixture tests the readers in src/ and apps/ are held to.

#include <cstdio>
#include <filesystem>
#include <fstream>
#include <string>

#include <gtest/gtest.h>

#include "core/text.hpp"
#include "pm/session.hpp"

namespace {

using namespace lobiq;

std::filesystem::path temp_dir() {
    const auto d = std::filesystem::temp_directory_path() / "lobiq-text-test";
    std::filesystem::create_directories(d);
    return d;
}

void write(const std::filesystem::path& p, const std::string& body) {
    std::ofstream f(p, std::ios::binary);
    f << body;
}

// A session file as pm_record writes one, with the line ending chosen by the caller.
std::string session_body(const char* eol) {
    std::string s;
    s += std::string("token\t101\t0\tTrumpy\t1\t5\t0\t1\t100\t0\t250") + eol;
    s += std::string("token\t202\t1\tMother\t1\t5\t0\t1\t100\t0\t250") + eol;
    s += std::string("group\tpair\t101\t202") + eol;
    return s;
}

TEST(Text, StripCrRemovesOneTrailingCarriageReturnAndNothingElse) {
    std::string a = "token\tabc\r";
    strip_cr(a);
    EXPECT_EQ(a, "token\tabc");

    std::string b = "token\tabc";
    strip_cr(b);
    EXPECT_EQ(b, "token\tabc");

    std::string c = "ab\rcd\r";
    strip_cr(c);
    EXPECT_EQ(c, "ab\rcd");  // one, not all: a CR in the middle is the parser's problem

    std::string d = "\r";
    strip_cr(d);
    EXPECT_TRUE(d.empty());

    strip_cr(d);  // empty is not a crash
    EXPECT_TRUE(d.empty());
}

TEST(Text, WithoutCrLeavesTheViewAlone) {
    EXPECT_EQ(without_cr("QRSIM\r"), "QRSIM");
    EXPECT_EQ(without_cr("QRSIM"), "QRSIM");
    EXPECT_EQ(without_cr(""), "");
}

// The one that matters: a recording made on Windows must replay. Session::load is strict (it rejects a
// field that does not parse exactly), so before strip_cr a CRLF session threw "malformed line" on the
// first token and the recording could not be replayed at all.
TEST(Text, ASessionWrittenWithCrLfLoadsLikeOneWrittenWithLf) {
    const auto dir = temp_dir();
    const auto lf = dir / "session-lf.tsv";
    const auto crlf = dir / "session-crlf.tsv";
    write(lf, session_body("\n"));
    write(crlf, session_body("\r\n"));

    const auto a = pm::Session::load(lf);
    const auto b = pm::Session::load(crlf);

    ASSERT_EQ(a.tokens.size(), 2u);
    ASSERT_EQ(b.tokens.size(), a.tokens.size());
    EXPECT_EQ(a.tokens[0].id, b.tokens[0].id);
    EXPECT_EQ(a.tokens[0].label, b.tokens[0].label);
    EXPECT_EQ(a.tokens[1].conn, b.tokens[1].conn);
    EXPECT_EQ(a.tokens[1].rules.tick, b.tokens[1].rules.tick);
    EXPECT_EQ(a.tokens[1].rules.delay_ms, b.tokens[1].rules.delay_ms);
    ASSERT_EQ(a.groups.size(), b.groups.size());
    EXPECT_EQ(a.groups[0].name, b.groups[0].name);
    EXPECT_EQ(a.groups[0].ids, b.groups[0].ids);
}

// And the same through the writer, which is the pairing a contributor actually hits: save on Windows
// (CR LF, because that is what the editor writes), then load.
TEST(Text, ASessionSavedAndReloadedThroughCrLfKeepsEveryField) {
    const auto dir = temp_dir();
    pm::Session s;
    s.tokens.push_back({"101", "Trumpy", 0, {}});
    s.tokens[0].rules.delay_ms = 250;
    s.groups.push_back({"pair", {"101"}});
    const auto saved = dir / "session-saved.tsv";
    s.save(saved);

    // Rewrite exactly what save() produced with CR LF, standing in for a checkout that converts.
    std::string body;
    {
        std::ifstream f(saved, std::ios::binary);
        std::string line;
        while (std::getline(f, line)) body += line + "\r\n";
    }
    const auto converted = dir / "session-saved-crlf.tsv";
    write(converted, body);

    const auto back = pm::Session::load(converted);
    ASSERT_EQ(back.tokens.size(), 1u);
    EXPECT_EQ(back.tokens[0].id, "101");
    EXPECT_EQ(back.tokens[0].label, "Trumpy");
    EXPECT_EQ(back.tokens[0].rules.delay_ms, 250);
    ASSERT_EQ(back.groups.size(), 1u);
    EXPECT_EQ(back.groups[0].ids, std::vector<std::string>{"101"});
}

}  // namespace
