#!/usr/bin/env bash
# Proves the day-resolution rule in scripts/lib/day_resolve.sh: of the last N calendar days, weekends
# skipped, the newest one that is present wins; older present days are ignored; nothing present is a
# loud failure. The fixture is a directory tree, so no store and no network are needed.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
. "$root/scripts/lib/day_resolve.sh"

fails=0
ok() { printf 'ok %d - %s\n' "$1" "$2"; }
bad() { printf 'not ok %d - %s\n' "$1" "$2"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1" "$4"; else bad "$1" "$4 (want [$3], got [$2])"; fi; }

fx=$(mktemp -d "${TMPDIR:-/tmp}/lobiq-resolve-XXXXXX") || exit 1
trap 'rm -rf "$fx"' EXIT

# The names the resolver builds, unchanged by the move out of daily.sh.
check 1 "$(remote_name 2025-12-12)" "S121225-v50.txt.gz" "2025-12-12 names S121225-v50.txt.gz"
check 2 "$(date_of S121225)" "2025-12-12" "S121225 is 2025-12-12"

days=7
mapfile -t cands < <(candidate_days "$days")
if [ "${#cands[@]}" -ge 5 ]; then ok 3 "${#cands[@]} trading days in a 7-day window"; else bad 3 "only ${#cands[@]} candidates"; fi
weekend=$(for d in "${cands[@]}"; do case $(date -d "$d" +%u) in 6 | 7) echo "$d" ;; esac; done)
check 4 "$weekend" "" "the window holds no weekend"
check 5 "$(printf '%s\n' "${cands[@]}" | sort -r | head -1)" "${cands[0]}" "candidates are newest first"

# A store on disk is the only thing the predicate looks at, exactly as `-d "$store"` does in daily.sh.
remote_present() {
    local d
    for d in "$@"; do [ -d "$fx/$d" ] && printf '%s\n' "$d"; done
}
mkdir -p "$fx/${cands[2]}" "$fx/${cands[4]}"
check 6 "$(resolve_day)" "${cands[2]}" "picks the newest present day, not the older present one"
rmdir "$fx/${cands[2]}"
check 7 "$(resolve_day)" "${cands[4]}" "falls through to the next present day when the newest goes"
rmdir "$fx/${cands[4]}"

# Present, but outside the window: the window is what is being tested.
outside=$(trading_day 30) || outside=$(date -d "-30 day" +%Y-%m-%d)
mkdir -p "$fx/$outside"
out=$(resolve_day); rc=$?
check 8 "$rc" "1" "all seven missing is a failure even with a store 30 days back"
check 9 "$out" "" "and it prints no day"
rmdir "$fx/$outside"

# The production path asks the server 25 dates per request. A fake curl keeps that shape without a
# network: a hit in the second chunk must still be found, and the newest of two hits wins.
mkdir -p "$fx/bin"
cat >"$fx/bin/curl" <<'EOS'
#!/usr/bin/env bash
for a in "$@"; do
    case $a in
        *S[0-9][0-9][0-9][0-9][0-9][0-9]-v50.txt.gz)
            s=${a##*/}
            s=${s%%-v50.txt.gz}
            case " ${FAKE_HAVE:-} " in *" $s "*) code=200 ;; *) code=404 ;; esac
            printf 'PROBE %s %s\n' "$code" "$a"
            ;;
    esac
done
EOS
chmod +x "$fx/bin/curl"
base=/unused
. "$root/scripts/lib/day_resolve.sh"
days=60
mapfile -t wide < <(candidate_days "$days")
check 15 "$(( ${#wide[@]} > 27 ? 1 : 0 ))" "1" "a 60-day window spans more than one chunk"
got=$(PATH="$fx/bin:$PATH" FAKE_HAVE="$(remote_name "${wide[27]}" | sed "s/-v50.txt.gz//")" resolve_day)
check 16 "$got" "${wide[27]}" "a hit in the second chunk of 25 is still found"
got=$(PATH="$fx/bin:$PATH" FAKE_HAVE="$(remote_name "${wide[32]}" | sed "s/-v50.txt.gz//") $(remote_name "${wide[28]}" | sed "s/-v50.txt.gz//")" resolve_day)
check 17 "$got" "${wide[28]}" "two hits in one chunk: the newer wins"
# The entry point still resolves, still fails loudly, and still refuses a bad flag.
msg=$(LOBIQ_BASE=http://127.0.0.1:1 LOBIQ_DATA="$fx" LOBIQ_REPORTS="$fx/reports" \
    "$root/scripts/daily.sh" --days 7 --no-fetch 2>&1); rc=$?
check 10 "$rc" "1" "daily.sh --days 7 against a dead base exits 1"
case $msg in *"no published day in the last 7 days"*) ok 11 "and says which window it searched" ;;
*) bad 11 "no window message: $msg" ;; esac

msg=$(LOBIQ_DATA="$fx" LOBIQ_REPORTS="$fx/reports" "$root/scripts/daily.sh" --no-fetch S121225 2>&1 >/dev/null); rc=$?
check 12 "$rc" "1" "daily.sh --no-fetch with no store exits 1"
case $msg in *"no store for S121225"*"$fx/store-S121225-v50"*) ok 13 "and names the day and the store" ;;
*) bad 13 "wrong message: $msg" ;; esac

msg=$("$root/scripts/daily.sh" --nope 2>&1 >/dev/null); rc=$?
check 14 "$rc" "2" "an unknown option is exit 2"

printf '\n%s\n' "$([ "$fails" = 0 ] && echo 'all day-resolution checks passed' || echo "$fails check(s) failed")"
[ "$fails" = 0 ]