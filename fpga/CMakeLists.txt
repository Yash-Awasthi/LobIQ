cmake_minimum_required(VERSION 3.28)
project(lobiq_fpga LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_SCAN_FOR_MODULES OFF)

find_package(verilator REQUIRED HINTS $ENV{VERILATOR_ROOT})

add_executable(itch_rtl_test itch_rtl_test.cpp)
target_include_directories(itch_rtl_test PRIVATE ${PROJECT_SOURCE_DIR}/../src)
verilate(itch_rtl_test SOURCES itch_parser.sv VERILATOR_ARGS -Wall)

# Verilator's runtime headers are not this repository's code and are not written for -Werror: 5.020 trips
# unused-parameter in verilated_funcs.h. Warnings stay warnings for the generated model; itch_rtl_test.cpp
# was already compiled under the project's -Werror above this line.
target_compile_options(itch_rtl_test PRIVATE -Wno-error)

enable_testing()
add_test(NAME itch_rtl COMMAND itch_rtl_test)
