#pragma once

// A dense index for token ids. Its own header because the engine and two apps want the index and nothing
// else from pm/msg.hpp, which is mostly JSON handling.

#include <cstdint>
#include <string>
#include <string_view>
#include <vector>

namespace lobiq::pm {

// Dense indices for token ids: open addressing on a hash of the id's ends.
class TokenIndex {
   public:
    static constexpr std::uint32_t npos = ~0u;

    // Index of `id`, assigning the next one if it is new.
    std::uint32_t get(std::string_view id) {
        if ((keys_.size() + 1) * 2 > slots_.size()) grow();
        for (std::size_t i = hash(id) & mask_;; i = (i + 1) & mask_) {
            if (slots_[i] == npos) {
                slots_[i] = static_cast<std::uint32_t>(keys_.size());
                keys_.emplace_back(id);
                return slots_[i];
            }
            if (keys_[slots_[i]] == id) return slots_[i];
        }
    }
    std::uint32_t find(std::string_view id) const {
        if (slots_.empty()) return npos;
        for (std::size_t i = hash(id) & mask_;; i = (i + 1) & mask_) {
            if (slots_[i] == npos || keys_[slots_[i]] == id) return slots_[i];
        }
    }
    const std::string& key(std::uint32_t i) const { return keys_[i]; }
    std::size_t size() const { return keys_.size(); }

   private:
    static std::uint64_t load8(const char* p) {
        std::uint64_t v;
        __builtin_memcpy(&v, p, 8);
        return v;
    }
    // Ids are decimal renderings of random 256-bit numbers, so their ends are well mixed.
    static std::uint64_t hash(std::string_view s) {
        std::uint64_t h = s.size();
        if (s.size() >= 8) h ^= load8(s.data()) * 0x9E3779B97F4A7C15ull ^ load8(s.data() + s.size() - 8);
        else
            for (const char c : s) h = h * 131 + static_cast<unsigned char>(c);
        h ^= h >> 29;
        h *= 0xBF58476D1CE4E5B9ull;
        return h ^ (h >> 32);
    }
    void grow() {
        const std::size_t n = slots_.empty() ? 64 : slots_.size() * 2;
        slots_.assign(n, npos);
        mask_ = n - 1;
        for (std::uint32_t k = 0; k < keys_.size(); ++k)
            for (std::size_t i = hash(keys_[k]) & mask_;; i = (i + 1) & mask_)
                if (slots_[i] == npos) {
                    slots_[i] = k;
                    break;
                }
    }
    std::vector<std::uint32_t> slots_;
    std::vector<std::string> keys_;
    std::size_t mask_ = 0;
};

}  // namespace lobiq::pm
