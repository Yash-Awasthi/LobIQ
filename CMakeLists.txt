cmake_minimum_required(VERSION 3.28)
project(lobiq LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
# No C++ modules here; the default dependency scan adds a dyndep step per target that ninja
# 1.13 can assert on.
set(CMAKE_CXX_SCAN_FOR_MODULES OFF)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)
# -Werror is a default rather than a constant so the warnings preset can turn it off and count instead of
# fixing: a pile of 1,807 sign-conversion warnings is a project, and a project needs a ratchet before it
# needs a hero. scripts/warnings.sh keeps the count from growing.
option(LOBIQ_WERROR "Treat warnings as errors" ON)
# The same policy in two dialects: MSVC's levels are cumulative, so /W4 is the whole of -Wall -Wextra
# and /WX is -Werror. Passing the GCC spelling to cl is what broke the Windows job first.
if(MSVC)
  add_compile_options(/W4 /permissive-)
  if(LOBIQ_WERROR)
    add_compile_options(/WX)
  endif()
else()
  add_compile_options(-Wall -Wextra)
  if(LOBIQ_WERROR)
    add_compile_options(-Werror)
  endif()
endif()

option(LOBIQ_FUZZ "Build libFuzzer targets (clang only)" OFF)

# A binary handed to someone else should not need the libstdc++ of the machine it was built on.
# GCC's own runtime is linked in; every other dependency is linked as configured. Off by default:
# the normal build is what CI and ctest exercise.
option(LOBIQ_STATIC_RUNTIME "Link the apps against static libstdc++/libgcc" OFF)

# Reproducible binaries: two builds of the same commit, from two directories, should hash the same,
# or "this binary is that source" is a claim nobody can check. Two things make them differ otherwise:
# the absolute path of the build tree (in __FILE__ and in debug info) and the linker's random build id.
# SOURCE_DATE_EPOCH is honoured by the compiler for anything time-stamped; nothing here embeds a date,
# so the flags below are the whole job and the digest is checked by scripts/reproduce.sh.
option(LOBIQ_REPRODUCIBLE "Map the build path out and drop the build id" ON)
if(LOBIQ_REPRODUCIBLE)
  if(MSVC)
    # /pathmap is -ffile-prefix-map; /Brepro drops the timestamp and the absolute paths the linker
    # would otherwise write into the image.
    add_compile_options("/pathmap:${CMAKE_SOURCE_DIR}=." "/pathmap:${CMAKE_BINARY_DIR}=.")
    add_link_options(/Brepro)
  else()
    add_compile_options(-ffile-prefix-map=${CMAKE_SOURCE_DIR}=. -ffile-prefix-map=${CMAKE_BINARY_DIR}=.)
    add_link_options(-Wl,--build-id=none)
  endif()
endif()

find_program(CCACHE ccache)
if(CCACHE)
  set(CMAKE_CXX_COMPILER_LAUNCHER ${CCACHE})
endif()

find_package(GTest CONFIG REQUIRED)
find_package(benchmark CONFIG REQUIRED)
find_package(rapidcheck CONFIG REQUIRED)

find_package(zstd CONFIG REQUIRED)
find_package(lz4 CONFIG REQUIRED)
find_package(zlib-ng CONFIG REQUIRED)
find_package(Threads REQUIRED)
find_package(OpenSSL REQUIRED)

# Header-only but for one translation unit: src/core/pool.cpp holds the allocation-failure path, which has
# to be a real function so the book update loop can be compiled with -fno-exceptions.
add_library(lobiq_core STATIC src/core/pool.cpp)
target_include_directories(lobiq_core PUBLIC src)

add_library(lobiq_data STATIC src/data/store.cpp src/data/gzip.cpp)
target_link_libraries(lobiq_data PUBLIC lobiq_core zstd::libzstd lz4::lz4 zlib-ng::zlib Threads::Threads)

enable_testing()
# Strategies register themselves by name; a new file under strategies/ is picked up on reconfigure.
file(GLOB LOBIQ_STRATEGY_SOURCES CONFIGURE_DEPENDS ${PROJECT_SOURCE_DIR}/strategies/*.cpp)
file(GLOB LOBIQ_QUOTER_SOURCES CONFIGURE_DEPENDS ${PROJECT_SOURCE_DIR}/strategies/pm/*.cpp)
# One copy of the strategy code, compiled once and linked by everything that registers strategies:
# itch_backtest, itch_latency, pm_live, pm_exec and the test binaries used to build these ten files three
# times over. An OBJECT library rather than a STATIC one on purpose: strategies register themselves from
# a static initialiser, and a static archive drops any object nobody references — which is every strategy
# at link time. The first attempt was STATIC and three Registry tests segfaulted on an empty registry.
# Measured after the change (scripts/build_time.sh): the two heaviest tools were 24.7 % and 23.8 % of
# the build and are now one small executable each over shared objects.
add_library(lobiq_strategies OBJECT ${LOBIQ_STRATEGY_SOURCES})
target_link_libraries(lobiq_strategies PUBLIC lobiq_core lobiq_data)
add_library(lobiq_quoters OBJECT ${LOBIQ_QUOTER_SOURCES})
target_link_libraries(lobiq_quoters PUBLIC lobiq_core zstd::libzstd OpenSSL::SSL OpenSSL::Crypto Threads::Threads)

add_subdirectory(tests)
add_subdirectory(bench)
add_subdirectory(apps)

# The FPGA parse model is a test of this repository, not of the CI machine: where a simulator exists it
# is built and registered here, so the same `ctest` that checks the C++ decoder also checks that the RTL
# agrees with it. Where one does not exist the test is registered anyway and marked disabled, so the
# number of test cases a reader is told about (`scripts/repo_facts.sh`) is the same on every machine.
option(LOBIQ_FPGA "build the itch RTL model when a simulator is found" ON)
find_program(LOBIQ_VERILATOR verilator)
if(LOBIQ_FPGA AND (LOBIQ_VERILATOR OR DEFINED ENV{VERILATOR_ROOT}))
  add_subdirectory(fpga)
  message(STATUS "verilator found (${LOBIQ_VERILATOR}): the itch RTL model is part of ctest")
else()
  add_test(NAME itch_rtl
           COMMAND ${CMAKE_COMMAND} -E echo "verilator not installed: the itch RTL model was not built")
  set_tests_properties(itch_rtl PROPERTIES DISABLED TRUE WONTFIX TRUE SKIP_RETURN_CODE 0)
  message(STATUS "verilator not found: itch_rtl is registered disabled (docs/BARE_METAL.md builds it alone)")
endif()
if(LOBIQ_FUZZ)
  add_subdirectory(fuzz)
endif()
