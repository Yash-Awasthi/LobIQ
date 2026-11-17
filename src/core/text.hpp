// Line endings in text files this repository writes and reads back: a session, a market list, an
// option chain, a summary. Files written on Windows end their lines with CR LF, and a reader that
// keeps the last field of a line sees a '\r' it never asked for — a strict parser then rejects the
// file, a lenient one stores "QRSIM\r" as a symbol name. One helper, one rule.
#pragma once

#include <string>
#include <string_view>

namespace lobiq {

// Drop a single trailing CR, if there is one. Nothing else is removed: a stray CR in the middle of a
// line means the file is not what it claims to be, and that is the parser's business, not this one's.
inline void strip_cr(std::string& line) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
}

inline std::string_view without_cr(std::string_view s) {
    if (!s.empty() && s.back() == '\r') s.remove_suffix(1);
    return s;
}

}  // namespace lobiq
