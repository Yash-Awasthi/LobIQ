#!/usr/bin/env bash
# Static security gates (docs/exec/SECURITY.md SEC-G1, G2, G5, G6, G7, G8). Exit 1 on any hit.
cd "$(dirname "$0")/.."
fail=0
gate() {
  local name=$1 hits=$2
  if [ -n "$hits" ]; then echo "$name FAILED:"; echo "$hits"; fail=1; else echo "$name ok"; fi
}
# G1: no order entry: trading API host, order endpoint paths, keys or signing (D1, SEC6).
gate SEC-G1 "$(grep -rnE '[/"]clob\.|"/orders?\b|private_key|secp256k1|keccak|signTypedData' src apps)"
# G2: no secrets tracked (SEC7), by extension rather than by content: a key that is committed is
# committed whether or not the value is still live.
gate SEC-G2 "$(git ls-files | grep -E '\.(key|pem|p12|pfx|keystore|env|secret)$|(^|/)id_(rsa|ed25519)$')"
# G6: no credential-shaped string in a tracked file. This is what gitleaks would find, without
# requiring a scanner on the reader's machine: four token formats that are unambiguous enough to have
# no false positives here, plus private-key headers. This script and docs/ are excluded because they
# contain the patterns themselves, and any test that plants one builds it from pieces at runtime.
gate SEC-G6 "$(git grep -nIE -- '-----BEGIN [A-Z ]*PRIVATE KEY-----|AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{20,}|xox[abpsr]-[0-9A-Za-z-]{10,}|sk-[A-Za-z0-9]{32,}' \
    -- . ':!scripts/security_gates.sh' ':!docs/' 2>/dev/null)"
# G5: no shell-outs (SEC10).
gate SEC-G5 "$(grep -rnE 'std::system\(|\bsystem\(\s*"|popen\(|\bexec[lv]p?e?\(' src apps)"
# G7: the runtime image does not run as root (SEC11). The last stage is the dev image, a shell for a
# developer, not what ships; the stage named `release` is the runtime image, so its USER matters.
release_from=$(awk '/^FROM / && $NF == "release" { n = NR } END { print n + 0 }' Dockerfile)
[ "$release_from" -gt 0 ] || release_from=$(awk '/^FROM / { n = NR } END { print n + 0 }' Dockerfile)
runtime_user=$(awk -v from="$release_from" 'NR <= from { next } /^FROM / { exit } /^USER / { u = $2 } END { print u }' Dockerfile)
case "$runtime_user" in
    '' | root | 0 | root:*)
        gate SEC-G7 "Dockerfile: the runtime stage has no non-root USER (found '${runtime_user:-none}')" ;;
    *) echo "SEC-G7 ok (USER $runtime_user)" ;;
esac
# G8: no container flag that undoes the isolation the image assumes (SEC11). This file names the
# flags it looks for, so its own lines are dropped from the result.
gate SEC-G8 "$(grep -rnE -- '--privileged|--cap-add[= ]ALL|--userns[= ]host|--pid[= ]host' \
    README.md docs/*.md scripts Dockerfile Dockerfile.dev 2>/dev/null | grep -v '^scripts/security_gates.sh:')"
exit $fail
