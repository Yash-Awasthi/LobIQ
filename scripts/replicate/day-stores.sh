#!/usr/bin/env bash
# rebuilds: the three public day-stores' download sizes, sha256s, store sizes, symbol counts and
# ingest fields, from the gz files and the ingest logs the doc names.
source "$(dirname "$0")/lib.sh"
need_doc
cmd=$(hdr command)
raw=$(hdr raw)
[ -n "$cmd" ] || fail "the result-header has no command: field"
[ -n "$raw" ] || fail "the result-header has no raw: field"
say "header command: $cmd"
say "header raw: $raw"

case "$cmd" in
sha256sum\ /data/*) ;;
*) fail "the header command is not the /data sha256/gzip/ingest line: $cmd" ;;
esac
[ -d /data ] || skip "needs the three public gz files under /data; this host has no /data"
logs=$(ls /build/ingest*.log 2>/dev/null)
[ -n "$logs" ] || skip "needs the ingest logs under /build (ingest19.log, ingest27.log, ingest30.log); this host has none"

block "$doc" 1 >"$work/table.md"
tail -n +3 "$work/table.md" >"$work/rows.txt"
[ -s "$work/rows.txt" ] || fail "the doc's day table has no rows"

# The table is the measurement; the gz bytes and sha256 are recomputed from the download, and the
# raw bytes, symbols and ingest seconds are the fields the named ingest log recorded. Nothing is
# re-ingested: a second ingest would print the seconds of this host's I/O, not the doc's.
while IFS= read -r line; do
    cell() { printf '%s\n' "$line" | awk -F'|' -v k="$1" '{ v = $k; gsub(/^ +| +$/, "", v); print v }'; }
    day_cell=$(cell 2)
    day=$(printf '%s' "$day_cell" | grep -oE '[0-9]{8}' | head -1)
    [ -n "$day" ] || fail "the table row '$day_cell' names no 8-digit day"
    want_gz=$(cell 3 | tr -d ',')
    want_sha=$(cell 4)
    want_raw=$(cell 5 | tr -d ',')
    want_store=$(cell 6)
    want_syms=$(cell 7 | tr -d ',')
    want_secs=$(cell 8 | tr -d ',')

    gz=/data/$day.NASDAQ_ITCH50.gz
    [ -f "$gz" ] || skip "needs the public gz $gz named by the doc; this host does not have it"
    store="$data/store-$day"
    [ -d "$store" ] || skip "needs the built store $store; this host does not have it"
    log=$(grep -l "^source_sha256 $want_sha\$" $logs 2>/dev/null | head -1)
    [ -n "$log" ] || skip "needs the ingest log that recorded source_sha256 $want_sha for $day"

    if [ "$dry" = 1 ]; then
        say "ready: $day has its gz, store and ingest log"
        continue
    fi

    say "hashing $gz"
    got_gz=$(stat -c %s "$gz")
    [ "$got_gz" = "$want_gz" ] || fail "$day gz bytes: doc says $want_gz, the file is $got_gz"
    got_sha=$(sha256sum "$gz" | awk '{ print $1 }')
    [ "$got_sha" = "$want_sha" ] || fail "$day gz sha256: doc says $want_sha, the file is $got_sha"

    got_raw=$(awk '$1 == "raw_bytes" { print $2; exit }' "$log")
    [ "$got_raw" = "$want_raw" ] || fail "$day raw bytes: doc says $want_raw, $log says $got_raw"
    got_syms=$(awk '$1 == "symbols" { print $2; exit }' "$log")
    [ "$got_syms" = "$want_syms" ] || fail "$day symbols: doc says $want_syms, $log says $got_syms"
    got_secs=$(awk '$1 == "INGEST-EXIT" && $2 == "0" { print $4; exit }' "$log")
    [ "$got_secs" = "$want_secs" ] || fail "$day ingest s: doc says $want_secs, $log says $got_secs"
    for field in bad trailing_bytes; do
        v=$(awk -v f="$field" '$1 == f { print $2; exit }' "$log")
        [ "$v" = 0 ] || fail "$day $field: $log says ${v:-missing}, the doc's table requires 0"
    done

    case "$want_store" in
    *" GiB") want_du="${want_store% GiB}G" ;;
    *" MiB") want_du="${want_store% MiB}M" ;;
    *) want_du=$want_store ;;
    esac
    got_du=$(du -sh "$store" | awk '{ print $1 }')
    [ "$got_du" = "$want_du" ] || fail "$day store: doc says $want_store, du -sh says $got_du"
    say "$day: gz $want_gz bytes / $want_sha, raw $want_raw, store $want_store, $want_syms symbols, ingest ${want_secs}s"
done <"$work/rows.txt"

[ "$dry" = 1 ] && exit 0
say "three day-stores match the doc from the gz files and the ingest logs"
