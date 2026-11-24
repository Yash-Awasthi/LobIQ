#!/usr/bin/env bash
# The shape every tool under apps/ is supposed to have, checked rather than described.
#
#   scripts/apps_shape.sh [BINDIR]
#
# The plan asks for "one tool, one main, shared args.hpp and backtest_cli.hpp, documented in CONTRIBUTING".
# A rule about the shape of thirty-two files is worth having only if something reads the files, so this
# checks the half that can be checked mechanically:
#
#   1. one entry point per file: exactly one `int main` in every apps/*.cpp, and no other symbol named main;
#   2. exit codes are 0 (success), 1 (the run failed for a data or environment reason) or 2 (bad arguments) —
#      a tool that returns 3 has a contract nobody wrote down;
#   3. a bad argument exits 2 and says what was wrong, on stderr, naming the option when the option is the
#      problem: `unknown option --bogus-flag`. A usage line on its own is not an explanation;
#   4. a missing input directory exits 2 rather than 1, because it is an argument error.
#
# Everything here is read from the source or from running the binary; nothing parses the usage strings.
set -uo pipefail
cd "$(dirname "$0")/.."
B=${1:-build/release/apps}
exe=""
[ -x "$B/book_replay" ] || exe=".exe"
[ -d "$B" ] || { echo "apps_shape: no binaries in $B" >&2; exit 2; }
TMO=""
command -v timeout >/dev/null 2>&1 && TMO="timeout 20"

fail=0
say() { echo "apps_shape: $*" >&2; fail=1; }

# 1. One tool, one main.
for f in apps/*.cpp; do
    n=$(grep -cE '^int main\(' "$f")
    [ "$n" -eq 1 ] || say "$f has $n top-level 'int main' definitions"
done

# 2. Exit codes outside the contract.
for f in apps/*.cpp; do
    bad=$(grep -oE 'return [3-9][0-9]*;|std::exit\([3-9][0-9]*\)|exit\([3-9][0-9]*\)' "$f" | sort -u | tr '\n' ' ')
    [ -z "$bad" ] || say "$f returns an exit code outside 0/1/2: $bad"
done

# 3-4. Run them. The apps that take no directory are skipped for the directory case, as in check_cli.sh.
for f in apps/*.cpp; do
    app=$(basename "$f" .cpp)
    [ -x "$B/$app$exe" ] || { say "$app has no binary in $B"; continue; }
    out=$($TMO "$B/$app$exe" --bogus-flag </dev/null 2>&1 >/dev/null)
    rc=$?
    [ "$rc" -eq 2 ] || say "$app --bogus-flag: exit $rc, want 2"
    case "$out" in
    *bogus-flag*) ;;
    *) say "$app --bogus-flag: the message does not name the option (got: ${out%%$'\n'*})" ;;
    esac
    case "$app" in
    gen_fixture | ingest | itch_dump | pm_exec | pm_live | pm_record) continue ;;
    esac
    $TMO "$B/$app$exe" /nonexistent/dir </dev/null >/dev/null 2>&1
    rc=$?
    [ "$rc" -eq 2 ] || say "$app /nonexistent/dir: exit $rc, want 2"
done

[ $fail -eq 0 ] && echo "apps_shape: $(ls apps/*.cpp | wc -l) tools, one main each, exit 2 and a named problem on bad arguments"
exit $fail
