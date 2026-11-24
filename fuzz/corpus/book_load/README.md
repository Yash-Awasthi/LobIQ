# Inputs that crashed book_load_fuzz

One file per crash, the bytes libFuzzer wrote into its `-artifact_prefix` directory. Copy it
here unchanged and add the `TEST()` or the fix in the same commit; `ctest -R Fuzz.book_load.Corpus`
(registered by `fuzz/CMakeLists.txt`) replays all of them once per run. An empty directory is the
expected state: no crash has been found here since the corpus was started.
