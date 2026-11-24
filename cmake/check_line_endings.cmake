# A checkout with CRLF line endings fails the suite in nine places with nine copies of
# "/usr/bin/env: 'bash\r': No such file or directory", which names neither the file nor the cause.
# This test asks the tree instead, and names the file and the fix. It is a CTest script rather than a
# unit test because the failure has to survive the tests themselves failing.
#
#   cmake -DSRC=<source dir> -P cmake/check_line_endings.cmake
cmake_minimum_required(VERSION 3.25)

if(NOT DEFINED SRC)
    message(FATAL_ERROR "check_line_endings.cmake needs -DSRC=<source directory>")
endif()

# Text that the build, the tests or the tooling execute or read. Declared binaries are left out.
file(GLOB_RECURSE candidates
    "${SRC}/scripts/*.sh"
    "${SRC}/scripts/lobiq"
    "${SRC}/tests/*.sh"
    "${SRC}/tests/*.cmake"
    "${SRC}/cmake/*.cmake"
    "${SRC}/apps/*.cpp"
    "${SRC}/apps/*.hpp"
    "${SRC}/src/*.cpp"
    "${SRC}/src/*.hpp"
    "${SRC}/strategies/*.cpp"
    "${SRC}/strategies/pm/*.cpp"
    "${SRC}/studio/*.py"
    "${SRC}/rl/*.py"
    "${SRC}/CMakeLists.txt"
    "${SRC}/CMakePresets.json"
)
file(GLOB config_files "${SRC}/config/*.cfg" "${SRC}/scripts/gate_rows.tsv")
list(APPEND candidates ${config_files})

set(offenders "")
foreach(file IN LISTS candidates)
    if(NOT EXISTS "${file}")
        continue()
    endif()
    # Hex, not text: CMake's "\r" escape does not survive a quoted argument, and a regex to find a
    # carriage return at an even offset segfaults the regex engine on a large file. A CR byte is the
    # text "0d" at an even offset; the loop walks the candidates and checks the parity, so 0d inside
    # a longer value (a0 d5 reads as a0d5) cannot pass for a line ending.
    file(READ "${file}" hex HEX)
    set(offender FALSE)
    string(FIND "${hex}" "0d" at)
    while(NOT at EQUAL -1)
        math(EXPR parity "${at} & 1")
        if(parity EQUAL 0)
            set(offender TRUE)
            break()
        endif()
        math(EXPR next "${at} + 1")
        string(FIND "${hex}" "0d" at ${next})
    endwhile()
    if(offender)
        string(REPLACE "${SRC}/" "" shown "${file}")
        list(APPEND offenders "${shown}")
    endif()
endforeach()

list(LENGTH offenders count)
if(count GREATER 0)
    message("CRLF checkout: ${count} file(s) in this working tree have \\r line endings:")
    foreach(f IN LISTS offenders)
        message("  ${f}")
    endforeach()
    message(FATAL_ERROR
        "CRLF checkout: the tests would fail as 'bash\\r: No such file or directory', naming none of "
        "these files. The repository stores LF (.gitattributes), so this tree was rewritten after "
        "checkout: run 'git config core.autocrlf false && git rm --cached -r --quiet . && "
        "git reset --hard' (see CONTRIBUTING.md, 'Line endings').")
endif()
message(STATUS "line endings: ${count} offenders in ${SRC}")
