cmake_minimum_required(VERSION 3.28)
project(lobiq LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
# No C++ modules here; the default dependency scan adds a dyndep step per target that ninja
# 1.13 can assert on.
set(CMAKE_CXX_SCAN_FOR_MODULES OFF)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)
add_compile_options(-Wall -Wextra -Werror)

option(LOBIQ_FUZZ "Build libFuzzer targets (clang only)" OFF)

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

add_library(lobiq_core INTERFACE)
target_include_directories(lobiq_core INTERFACE src)

add_library(lobiq_data STATIC src/data/store.cpp src/data/gzip.cpp)
target_link_libraries(lobiq_data PUBLIC lobiq_core zstd::libzstd lz4::lz4 zlib-ng::zlib Threads::Threads)

enable_testing()
# Strategies register themselves by name; a new file under strategies/ is picked up on reconfigure.
file(GLOB LOBIQ_STRATEGY_SOURCES CONFIGURE_DEPENDS ${PROJECT_SOURCE_DIR}/strategies/*.cpp)
file(GLOB LOBIQ_QUOTER_SOURCES CONFIGURE_DEPENDS ${PROJECT_SOURCE_DIR}/strategies/pm/*.cpp)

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
