#!/usr/bin/env bash
# Every app refuses an unknown option and a missing input directory with its usage and exit 2.
B=${1:-$(dirname "$0")/../build/native/apps}
fail=0
# Windows builds put the suffix on the binary; the loop below names tools without it.
exe=""
[ -x "$B/book_replay" ] || exe=".exe"
# `timeout` is a coreutils program and Git Bash does not ship it; without one the tool is run bare.
TMO=""
command -v timeout >/dev/null 2>&1 && TMO="timeout 10"
for app in book_replay checkpoint gen_day gen_fixture ingest itch_backtest itch_latency itch_count itch_dump \
           itch_study itch_leadlag itch_book itch_markov itch_mlofi itch_lobster itch_realism itch_surveil itch_bestex itch_today itch_vol itch_hawkes itch_regime itch_alpha options pm_arb pm_exec pm_live pm_mm pm_record pm_stats store_cat transcode; do
  for args in "--bogus-flag" "/nonexistent/dir"; do
    case "$app $args" in
      "gen_fixture /nonexistent/dir"|"ingest /nonexistent/dir"|"itch_dump /nonexistent/dir"|"pm_exec /nonexistent/dir"|"pm_live /nonexistent/dir"|"pm_record /nonexistent/dir") continue;;  # no input directory first
    esac
    $TMO "$B/$app$exe" $args </dev/null >/dev/null 2>&1
    rc=$?
    [ $rc -eq 2 ] || { echo "$app $args: exit $rc, want 2"; fail=1; }
  done
done
[ $fail -eq 0 ] && echo "cli: all apps refuse bad arguments"
exit $fail
