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

## The studio's capability token (SEC12)

The studio is a local web page that can start the tools, so the question is not "who may reach port
8000" (that is SEC3's loopback bind) but "which page in the browser may drive it". A page can address
127.0.0.1 without being same-origin with it: a hostile tab, a proxied preview, an embedded iframe.

- SEC12 The server mints one random token per process (`secrets.token_urlsafe`), renders it only into
  the page it serves itself, requires it on every mutation in an `X-Lobiq-Token` header, and compares
  it with `hmac.compare_digest`. A cross-origin page cannot read the token (it cannot read the studio's
  HTML), and cannot set a custom header on a simple request without a preflight, which is refused by
  the same-origin check. Loops: the origin check (`Origin` must match `Host`), the token, then the run.
- SEC12a The token is not a user password and is not persisted: restarting the studio invalidates every
  tab, which is the intended behaviour (`401 missing or stale capability token: reload the studio page`).
- SEC12b The test suite pins the refusals rather than the happy path: `test_foreign_host_refused`,
  `test_cross_origin_post_refused`, `test_form_post_refused`, and a 401 for a request without the
  header (`studio/test_studio.py`, class `Security`).

## The container (SEC13)

The image is a delivery vehicle for the same paper tools, so its threat surface is what it can reach
rather than what it contains: no order entry (SEC6), no secrets (SEC7), no shell-outs (SEC10).

- SEC13 The runtime stage runs as `USER lobiq` (uid 10001, no shell, no sudo) and owns exactly two
  directories: `/lobiq/out` (reports) and `/lobiq/data` (stored days, `LOBIQ_DATA`). Everything else is
  root-owned and only readable, which is what makes `--read-only` possible.
- SEC13a The documented run line drops the capabilities that would let it grow: `--read-only
  --cap-drop=ALL --security-opt=no-new-privileges --tmpfs /tmp`. The demos still pass under those flags
  with the pinned totals (the CI `container` job).
- SEC13b `scripts/security_gates.sh` fails when the runtime stage loses its `USER` line (SEC-G7) or when
  a documented command asks for `--privileged`, `--cap-add=ALL`, `--userns=host` or `--pid=host`
  (SEC-G8). A README that recommends `--privileged` is a gate failure, not a style issue.
- SEC13c The studio inside the container binds `0.0.0.0` only because the port is published to the
  host's loopback by the reader's own `-p 8000:8000`; the token (SEC12) is unchanged by that.

## The supply chain (SEC14)

- SEC14 C++ dependencies come from vcpkg at a pinned `builtin-baseline` in `vcpkg.json`, so a build
  either gets the audited versions or fails; the baseline is bumped deliberately, not by drift.
- SEC14a `vcpkg.json` is the only manifest: no `pip install`, no `npm install`, no fetched binary in
  the build. The studio and the scripts are Python 3 standard library and bash.
- SEC14b The image pins `ubuntu:24.04` by tag and `VCPKG_COMMIT` by commit. Pinning by digest is
  recorded as future work in plan.md, with the reason there: the tag is what a rebuild-from-README
  reader can actually reproduce.
- SEC14c Gate SEC-G2 refuses a tracked key by extension and SEC-G6 refuses credential-shaped content,
  so a committed secret is caught by the same command that catches an order endpoint: `scripts/security_gates.sh`
  runs in CI's `gates` job and in `scripts/verify.sh`.
- SEC14d The pin has a date on it. `scripts/vcpkg_baseline.sh --check` fails when `vcpkg.json`'s
  baseline is not the one in `docs/results/vcpkg-baseline.tsv`, when the dependency set moved without a
  record, and when the record is more than 120 days old. The policy is one bump per quarter with the
  dependency diff in the PR and a full test run before it lands; the script holds the part of that a
  machine can hold, and a stale record is the reminder that a person cannot be the only mechanism.

## Dependency and image scanning (SEC15)

- SEC15 `scripts/deps_scan.sh` fails on three things: a HIGH or CRITICAL vulnerability in the image
  that is not allowlisted, an allowlist row past its expiry date, and an allowlist row whose finding
  has gone (a permission nobody needs any more is not a permission). The allowlist is
  `scripts/vuln_allowlist.tsv`, one line per package and severity, with the reason and the date the
  reason stops being enough. `scripts/security-weekly.yml` runs it on Mondays against the freshly built
  runtime image.
- SEC15a The first scan, 2026-11-25, found **164 findings, all of them in one package**:
  `linux-libc-dev` (152 HIGH, 12 CRITICAL). The reason it is allowlisted is that the package is kernel
  headers — build-time text, no object code, and the kernel that runs the container is the host's, not
  anything from the image. That reason lives in the allowlist row rather than only here, because the
  row is what fails when it expires on 2027-02-24.
- SEC15b The studio has no third-party Python at all, and that is checked rather than claimed:
  `deps_scan.sh` parses every `studio/*.py` and fails on an import that is not in
  `sys.stdlib_module_names` or a sibling module. A `requirements.txt` that ever appears moves the check
  to `pip-audit`, which the same job installs; if it appears without `pip-audit` available, the gate
  fails rather than skipping.
- SEC15c `gitleaks detect` over all 168 commits found nothing, and the check has teeth: a synthetic
  repository holding a `ghp_…` token exits 1 with rule `github-pat`. The AWS documentation key
  (`AKIA…EXAMPLE`) is allowlisted inside gitleaks itself — that is not a leak, and it is why SEC-G6
  keeps its own patterns instead of relying on gitleaks alone.
- SEC15d What the scanners do not cover: a truncated fake private key (`-----BEGIN RSA PRIVATE KEY-----`
  with no key material) is invisible to gitleaks' private-key rule. SEC-G6's PEM-header pattern and
  SEC-G2's extension gate are what catch that shape, which is why all three exist rather than one.

## Gates, as run

| Gate | Command | Where |
|---|---|---|
| SEC-G1 | `grep -rnE '[/"]clob\.|"/orders?\b|private_key|secp256k1|keccak|signTypedData' src apps` | `security_gates.sh`, CI `gates` |
| SEC-G2 | `git ls-files \| grep -E '\.(key\|pem\|p12\|pfx\|keystore\|env\|secret)$'` | `security_gates.sh`, CI `gates` |
| SEC-G3 | `ss -ltnp` shows the studio on 127.0.0.1 only | run by hand (E4.5) |
| SEC-G4 | five fuzzers, 60 s each, corpus replayed by `ctest -R Fuzz` | CI `fuzz`, weekly |
| SEC-G5 | `grep -rnE 'std::system\(\|\bsystem\(\s*"\|\bpopen\(\|\bexec[lv]p?e?\(' src apps` | `security_gates.sh`, CI `gates` |
| SEC-G6 | `git grep` for private-key headers, AWS/GitHub/Slack/OpenAI token shapes | `security_gates.sh`, CI `gates` |
| SEC-G7 | the last `FROM` stage of `Dockerfile` declares a non-root `USER` | `security_gates.sh`, CI `gates` |
| SEC-G8 | no `--privileged`, `--cap-add=ALL`, `--userns=host`, `--pid=host` in docs or scripts | `security_gates.sh`, CI `gates` |
| SEC-G9 | `trivy` HIGH/CRITICAL in the runtime image, allowlist with expiry, stdlib-only `studio/` | `deps_scan.sh`, CI `security-weekly` |
| SEC-G10 | `gitleaks detect` over the whole history | CI `security-weekly` |
