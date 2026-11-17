# Security

Scope: local paper system, no live orders (D1). Assets: correctness of results, the laptop, recordings.

## Trust boundaries

- SEC1 Market feed (TLS WebSocket, exchange) is untrusted input: every message goes through the decoder that the property test and fuzzer cover; malformed -> counted, dropped; never crashes, never UB (asan/ubsan/fuzz gates).
- SEC2 Recordings on disk are untrusted input too (same decoder path).
- SEC3 HTTP server: binds 127.0.0.1 only (check at E4.5 with `ss -ltnp`). Read-only endpoints only (D13). Requests must name `127.0.0.1:<port>` or `localhost:<port>` as Host, else 403: binding to loopback alone does not stop DNS rebinding, where a site's name resolves to 127.0.0.1 and the browser treats it as same-origin (it could read the metrics and send the kill header).
- SEC4 Config file `exec.cfg`: parsed strictly; unknown key -> refuse to start; every limit has a hard upper bound in code (a typo cannot set capital to 1e12).
- SEC5 Gamma HTTP API (discovery) untrusted: ids and names validated (length, charset) before use in subscriptions, file names or HTML.

## Rules

- SEC6 No live order code: no order endpoint host, no signing, no key loading anywhere (D1).
- SEC7 No secrets in the repo: `.gitignore` gets `*.key`, `*.pem`, `.env`, `secrets/`, `*.secret` in E1.1.
- SEC8 Dashboard frozen (D13); exchange strings already JSON-escaped by `json_str`.
- SEC9 Kill switch fails safe: any internal error on the trading thread -> trip kill, not continue (D11).
- SEC10 No `system()`, `popen()`, or shell-outs from any binary.
- SEC11 File writes only under the run directory given on the command line; paths built from exchange data are sanitised (no `/`, `..`, NUL).

## Gates (run at E7, and in CI after)

- SEC-G1 `grep -rnE '[/"]clob\.|"/orders?\b|private_key|secp256k1|keccak|signTypedData' src apps` -> no hits. (First form `clob\.|/order` also matched the read-only market-data host `ws-subscriptions-clob...` and `book/order_store.hpp`.)
- SEC-G2 `git ls-files | grep -E "\.(key|pem|env|secret)$"` -> empty.
- SEC-G3 `ss -ltnp` during a paper run shows the HTTP port on 127.0.0.1 only.
- SEC-G4 fuzz targets (itch, tape, oms, ws, book_load) 60 s each clean in CI, each with
  `-artifact_prefix=` into `$RUNNER_TEMP/artifacts` and an upload on failure.
- SEC-G4a every input that has ever crashed a fuzzer lives in `fuzz/corpus/<fuzzer>/` and is
  replayed by `ctest -R Fuzz` (`fuzz/CMakeLists.txt`, `-runs=0`): a fixed bug that returns is a
  red test, not a rediscovery.
- SEC-G4b weekly ten minutes per fuzzer (`.github/workflows/fuzz-weekly.yml`, Mondays 04:17 UTC),
  corpus cached between runs and grown each week; totals go to the run summary and a crash leaves
  its input as a 90-day artifact.
  needs-verify: the first scheduled run and its totals (no runner is reachable from here; the
  workflow and every `run:` block are syntax-checked, and the 60 s local run of all five fuzzers
  in the dev container was clean).
  Local 60 s each, inside the dev container (Ubuntu 24.04, clang 18.1.3), zero artifact files: itch
  7,635,108 executions / 78 blocks, tape 106,232 / 760, oms 180,979 / 834, ws 254,269 / 191,
  book_load 39,026 / 557. itch is low because it decodes one message layout and drops the rest by
  design; that is the contract under test, not a hole in it.
- SEC-G5 `grep -rnE 'std::system\(|\bsystem\(\s*"|popen\(|\bexec[lv]p?e?\(' src apps` -> no hits. (First form `system\(` also matched the ITCH writers' system-event methods.)
- SEC-G1, G2, G5 run as scripts/security_gates.sh (CI job `gates`); G4 in the CI fuzz job; G3 is a runtime check, done at E4.5 (127.0.0.1 only).
