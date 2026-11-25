// The cold half of the pool: reporting that memory could not be mapped.
//
// pool.hpp is header-only and lands in the book's update path, which is compiled with -fno-exceptions in
// tests/no_throw_test.cpp so that no `throw` can hide in the loop that runs once per message. The throw
// therefore lives here, in a translation unit of its own, and a caller still catches std::bad_alloc.
#include "core/pool.hpp"

#include <new>

namespace lobiq {

void pool_oom() { throw std::bad_alloc(); }

}  // namespace lobiq
