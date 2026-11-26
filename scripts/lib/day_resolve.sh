#!/usr/bin/env bash
# Day resolution for scripts/daily.sh, kept in its own file so the rule can be tested against a
# fixture instead of the network: the newest of the last N calendar days, weekends skipped, that a
# `present` command says exists. Sourcing this only defines functions; nothing runs here.

# A calendar date as the file name Nasdaq uses: 2025-12-12 -> S121225 (the century two digits).
remote_name() {
    if [[ $1 =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})$ ]]; then
        echo "S${BASH_REMATCH[2]}${BASH_REMATCH[3]}${BASH_REMATCH[1]:2:2}-v50.txt.gz"
    elif [[ $1 =~ ^S[0-9]{6}$ ]]; then
        echo "$1-v50.txt.gz"
    else
        return 1
    fi
}
date_of() {  # S121225 -> 2025-12-12
    local s=$1
    echo "20${s:5:2}-${s:1:2}-${s:3:2}"
}
trading_day() {  # days ago -> a date, or nothing on a weekend
    local d
    d=$(date -d "-$1 day" +%Y-%m-%d 2>/dev/null) || return 1
    case $(date -d "$d" +%u 2>/dev/null) in 6 | 7) return 1 ;; esac
    echo "$d"
}
candidate_days() {  # days -> the trading days to consider, newest first
    local off d
    for ((off = 0; off <= $1; off++)); do
        d=$(trading_day "$off") || continue
        printf '%s\n' "$d"
    done
}
newest_present() {  # present_cmd day... -> the newest of those present; 1 when none is
    local present=$1 got
    shift
    got=$("$present" "$@" | sort -r | grep . | head -n 1) || true
    [ -n "$got" ] || return 1
    printf '%s\n' "$got"
}
# HEAD only, no download, newest-first in chunks of 25 dates per request (one TLS handshake per chunk;
# ~1 s each here, against ~2.5 s per single probe). Two measured reasons for the chunking: the
# publisher can lag this clock by months (2026-11-24: newest day on the server 2026-06-12, 165 days
# back, so a seven-day probe finds nothing), and publication is not a contiguous prefix (2026-06-11
# exists, 2026-06-10 does not), so "first hit walking backwards" is not the same as "newest day".
remote_present() {  # day... -> the days the server answered 200 for
    local urls=() d out
    for d in "$@"; do urls+=("$base/$(remote_name "$d")"); done
    out=$(curl -s -I --http1.1 -m 30 -o /dev/null -w 'PROBE %{http_code} %{url_effective}\n' "${urls[@]}") || return 1
    printf '%s\n' "$out" | awk '/^PROBE 200 / { print $3 }' | sed 's|.*/S||; s|-v50.txt.gz||' |
        while read -r s; do date_of "S$s"; done
}
resolve_day() {  # -> the newest available day within `days`; status 1 when there is none
    local cands=() i d
    mapfile -t cands < <(candidate_days "$days")
    for ((i = 0; i < ${#cands[@]}; i += 25)); do
        d=$(newest_present remote_present "${cands[@]:i:25}") && { printf '%s\n' "$d"; return 0; }
    done
    return 1
}