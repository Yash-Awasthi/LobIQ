add_executable(itch_fuzz itch_fuzz.cpp)
target_compile_options(itch_fuzz PRIVATE -fsanitize=fuzzer)
target_link_libraries(itch_fuzz PRIVATE lobiq_core -fsanitize=fuzzer)

add_executable(tape_fuzz tape_fuzz.cpp)
target_compile_options(tape_fuzz PRIVATE -fsanitize=fuzzer)
target_link_libraries(tape_fuzz PRIVATE lobiq_core -fsanitize=fuzzer)

add_executable(oms_fuzz oms_fuzz.cpp)
target_compile_options(oms_fuzz PRIVATE -fsanitize=fuzzer)
target_link_libraries(oms_fuzz PRIVATE lobiq_core -fsanitize=fuzzer)

add_executable(ws_fuzz ws_fuzz.cpp)
target_compile_options(ws_fuzz PRIVATE -fsanitize=fuzzer)
target_link_libraries(ws_fuzz PRIVATE lobiq_core -fsanitize=fuzzer)

add_executable(book_load_fuzz book_load_fuzz.cpp)
target_compile_options(book_load_fuzz PRIVATE -fsanitize=fuzzer)
target_link_libraries(book_load_fuzz PRIVATE lobiq_core -fsanitize=fuzzer)

# Every input that has ever crashed a fuzzer lives in fuzz/corpus/<fuzzer>/. Replaying them is a test,
# not a habit: `-runs=0` executes each input once and exits non-zero on a crash, so a fixed bug that
# comes back is a red test in the same run that would have found it.
enable_testing()
foreach(fuzzer itch tape oms ws book_load)
    file(GLOB replay_inputs "${CMAKE_CURRENT_SOURCE_DIR}/corpus/${fuzzer}/*")
    list(FILTER replay_inputs EXCLUDE REGEX "/README\.md$")  # the note in each directory is not an input
    if(replay_inputs)
        add_test(NAME Fuzz.${fuzzer}.Corpus COMMAND ${CMAKE_CURRENT_BINARY_DIR}/${fuzzer}_fuzz -runs=0 "${CMAKE_CURRENT_SOURCE_DIR}/corpus/${fuzzer}")
    endif()
endforeach()
