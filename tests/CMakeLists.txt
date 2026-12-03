include(GoogleTest)

add_executable(lobiq_tests endian_test.cpp itch_test.cpp store_test.cpp gzip_test.cpp book_test.cpp
                         book_prop_test.cpp timing_test.cpp philox_test.cpp
                         matching_test.cpp scheduler_test.cpp
                         replay_exchange_test.cpp
                         fixture_test.cpp features_test.cpp accounting_test.cpp
                         backtest_test.cpp queue_reactive_test.cpp tick_stats_test.cpp
                         intensity_test.cpp net_test.cpp pm_test.cpp
                         tape_test.cpp spsc_test.cpp histogram_test.cpp
                         arb_test.cpp engine_test.cpp session_test.cpp pm_decoder_test.cpp
                         exec_test.cpp ledger_test.cpp risk_test.cpp oms_test.cpp oms_model_test.cpp oms_fault_test.cpp oms_invariants_test.cpp config_test.cpp arb_exec_test.cpp
                         sim_venue_test.cpp report_test.cpp quoter_test.cpp pool_test.cpp microstructure_test.cpp parallel_test.cpp surveil_test.cpp bestex_test.cpp markov_test.cpp mlofi_test.cpp lobster_test.cpp realism_test.cpp
                         garch_test.cpp hawkes_mv_test.cpp regime_test.cpp conformal_test.cpp overfit_test.cpp options_test.cpp symreg_test.cpp execution_test.cpp budget_test.cpp text_test.cpp error_test.cpp)
target_link_libraries(lobiq_tests PRIVATE lobiq_core lobiq_data lobiq_strategies lobiq_quoters
                                        GTest::gtest_main rapidcheck
                                        zstd::libzstd OpenSSL::SSL OpenSSL::Crypto)
target_compile_definitions(lobiq_tests PRIVATE LOBIQ_SOURCE_DIR="${PROJECT_SOURCE_DIR}")
gtest_discover_tests(lobiq_tests)
# RapidCheck instantiates the deprecated std::aligned_storage in user translation units.
if(MSVC)
  set_source_files_properties(book_prop_test.cpp matching_test.cpp tape_test.cpp pm_test.cpp pm_decoder_test.cpp exec_test.cpp ledger_test.cpp oms_test.cpp oms_model_test.cpp PROPERTIES COMPILE_OPTIONS /wd4996)
else()
  set_source_files_properties(book_prop_test.cpp matching_test.cpp tape_test.cpp pm_test.cpp pm_decoder_test.cpp exec_test.cpp ledger_test.cpp oms_test.cpp oms_model_test.cpp PROPERTIES COMPILE_OPTIONS -Wno-deprecated-declarations)
endif()

# The book update path has to survive being compiled without exceptions: with -fno-exceptions a throw in
# inline code is a build error, so this target is a proof and not a smoke test. MSVC has no equivalent
# switch that leaves the standard library usable, so the proof is POSIX-only.
if(NOT MSVC)
  add_executable(no_throw_test no_throw_test.cpp)
  target_link_libraries(no_throw_test PRIVATE lobiq_core)
  target_compile_options(no_throw_test PRIVATE -fno-exceptions)
  add_test(NAME Book.NoThrowPath COMMAND no_throw_test)
endif()

# Sanitizer runtimes define their own operator new, which the counting allocator replaces. The four
# cases are registered disabled rather than omitted, so `ctest -N` counts the same suite in every
# preset and the advertised number in README/STATUS holds wherever it is checked.
if(NOT CMAKE_CXX_FLAGS MATCHES "-fsanitize")
  add_executable(alloc_test alloc_test.cpp)
  target_link_libraries(alloc_test PRIVATE lobiq_core GTest::gtest_main)
  gtest_discover_tests(alloc_test)
else()
  foreach(t Alloc.SteadyStateReplayDoesNotAllocate Alloc.SteadyStateOrderFlowDoesNotAllocate
            Alloc.SteadyStateWebSocketFramesDoNotAllocate Alloc.CounterSeesAllocations)
    add_test(NAME ${t} COMMAND ${CMAKE_COMMAND} -E echo "not run: the sanitizer preset owns operator new")
    set_tests_properties(${t} PROPERTIES DISABLED TRUE)
  endforeach()
endif()
# The smoke tests below are shell scripts, and they call the tools by name without the platform's
# executable suffix, so on Windows they look for `gen_day` where the build made `gen_day.exe`. Until
# the scripts learn the suffix, they are registered on POSIX only and the Windows job runs the C++
# suite plus the CLI checks; a Windows developer sees this message instead of six opaque failures.
if(WIN32)
  message(STATUS "skipping the 7 shell-script smoke tests on Windows (they name binaries without .exe)")
else()
add_test(NAME ItchStudy.SyntheticDays COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/study_smoke.sh $<TARGET_FILE_DIR:itch_study>)
add_test(NAME ItchLeadLag.SyntheticDay COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/leadlag_smoke.sh $<TARGET_FILE_DIR:itch_leadlag>)
add_test(NAME Research.SyntheticDays COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/research_smoke.sh $<TARGET_FILE_DIR:itch_vol>)
set_tests_properties(Research.SyntheticDays PROPERTIES TIMEOUT 900)
add_test(NAME Options.SyntheticChain COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/options_smoke.sh $<TARGET_FILE_DIR:options> ${PROJECT_SOURCE_DIR}/data/sample/options_chain.csv)
add_test(NAME ItchBook.CheckpointMatchesReplay COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/book_query.sh $<TARGET_FILE_DIR:itch_book>)
endif()
find_package(Python3 COMPONENTS Interpreter)
# The studio tests drive stub tools that are bash scripts, and the RL test spawns the binaries by
# name without the platform's .exe; both are POSIX-only for the same reason as the smoke tests above.
if(Python3_FOUND AND NOT WIN32)
  add_test(NAME Studio.StubTools COMMAND Python3::Interpreter ${PROJECT_SOURCE_DIR}/studio/test_studio.py)
  add_test(NAME Studio.EndToEnd COMMAND Python3::Interpreter ${PROJECT_SOURCE_DIR}/studio/test_studio.py $<TARGET_FILE_DIR:itch_backtest>)
  set_tests_properties(Studio.EndToEnd PROPERTIES TIMEOUT 900)
  add_test(NAME RL.AgentThatJoinsIsNaive COMMAND Python3::Interpreter ${PROJECT_SOURCE_DIR}/rl/test_env.py $<TARGET_FILE_DIR:itch_backtest>)
  if(NOT WIN32)
    add_test(NAME Lobster.ExportRebuildsTheBook COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/lobster_export.sh $<TARGET_FILE_DIR:itch_lobster>)
  endif()
endif()
find_program(NODE_EXECUTABLE node)
if(NODE_EXECUTABLE)
  add_test(NAME Studio.Models COMMAND ${NODE_EXECUTABLE} ${PROJECT_SOURCE_DIR}/studio/test_models.mjs)
  add_test(NAME Studio.Viz COMMAND ${NODE_EXECUTABLE} ${PROJECT_SOURCE_DIR}/studio/test_viz.mjs)
endif()
if(NOT WIN32)
  add_test(NAME LobiqCli.SyntheticDay COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/lobiq_cli.sh $<TARGET_FILE_DIR:itch_backtest>)
endif()

# It explains nine later failures at once and names the file they came from.
add_test(NAME Repo.LineEndings COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR} -P ${PROJECT_SOURCE_DIR}/cmake/check_line_endings.cmake)
set_tests_properties(Repo.LineEndings PROPERTIES TIMEOUT 60)
# The same argument for counts: README and STATUS carry a block that scripts/repo_facts.sh writes, and
# this is what makes a hand-edited number a red test rather than a review note. The three Repo.* checks
# below are bash scripts, so they are registered on POSIX only, like the smoke tests above.
if(NOT WIN32)
  add_test(NAME Repo.Facts COMMAND ${PROJECT_SOURCE_DIR}/scripts/repo_facts.sh --build ${CMAKE_BINARY_DIR} --check)
  # 77 is `not a git checkout`: the facts are counted over `git ls-files` and an exported tree cannot check
  # them, which is a skip rather than a failure.
  set_tests_properties(Repo.Facts PROPERTIES TIMEOUT 120 SKIP_RETURN_CODE 77)
  # Day resolution is checked from a fixture, so a change to the rule is a red test rather than a
  # review note.
  add_test(NAME Repo.DailyResolve COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/daily_resolve.sh)
  set_tests_properties(Repo.DailyResolve PROPERTIES TIMEOUT 120)
  # The CI job list is asserted against STATUS.md, so a job that is dropped or picks up a sanitizer is a
  # red test rather than a review note.
  add_test(NAME Repo.CiJobs COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/ci_jobs.sh)
  set_tests_properties(Repo.CiJobs PROPERTIES TIMEOUT 60)
  # A 100644 shell script is a file that exists and cannot run on a Linux checkout; Windows hides it.
  add_test(NAME Repo.ExecutableScripts COMMAND ${CMAKE_CURRENT_SOURCE_DIR}/repo_exec_bits.sh)
  set_tests_properties(Repo.ExecutableScripts PROPERTIES TIMEOUT 60 SKIP_RETURN_CODE 77)
endif()
