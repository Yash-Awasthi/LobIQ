#!/usr/bin/env bash
# UI baselines: one screenshot per studio page at 1440/768/360 px into docs/img/ui/before.
# --write builds a read-only snapshot from a local out/ tree, serves it, renders each tab with
# headless Chrome and records size, md5 and the PNG's real dimensions in manifest.tsv.
# --check verifies the committed shots against that manifest and needs no browser, no python and
# no data, so CI can run it.
#
# Manifest columns (tab separated): page, viewport width, bytes, md5, png width, png height.
set -Eeuo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=${LOBIQ_UI_SOURCE:-$ROOT/out}
DEST=$ROOT/docs/img/ui/before
PAGES=${UI_PAGES:-"overview backtest paper live leaderboard book predict models analysis jobs"}
WIDTHS=${UI_WIDTHS:-"1440 768 360"}
HEIGHT=${UI_HEIGHT:-900}
CHROME=${CHROME_BIN:-}

die() { echo "ui_shots: $*" >&2; exit 1; }
note() { echo "ui_shots: $*"; }
warn() { echo "ui_shots: warning: $*" >&2; }

mode=${1:---check}
case "$mode" in --write|--check) ;; *) die "usage: scripts/ui_shots.sh [--write|--check] [DEST]";; esac
if [ $# -ge 2 ]; then DEST=$2; fi

md5of() { md5sum "$1" | cut -d' ' -f1; }
bytesof() { wc -c < "$1" | tr -d ' '; }

# od prints one indented row per 16 bytes; collapse it to "b0 b1 ..." for comparison.
bytes_at() { od -An -tu1 -j "$2" -N "$3" "$1" 2>/dev/null | tr -s ' \n' ' ' | sed 's/^ //; s/ $//'; }

# png_ok FILE -> 0 when the file is a complete PNG; on success PNG_W and PNG_H hold its size.
# One od for the first 33 bytes (signature, IHDR type, dimensions) and one for the IEND chunk.
PNG_W=; PNG_H=
png_ok() {
  local sz b
  [ -s "$1" ] || return 1
  sz=$(bytesof "$1")
  read -r -a b <<< "$(bytes_at "$1" 0 33)"
  [ "${#b[@]}" -eq 33 ] || return 1
  [ "${b[0]} ${b[1]} ${b[2]} ${b[3]} ${b[4]} ${b[5]} ${b[6]} ${b[7]}" = "137 80 78 71 13 10 26 10" ] || return 1
  [ "${b[12]} ${b[13]} ${b[14]} ${b[15]}" = "73 72 68 82" ] || return 1
  [ "$(bytes_at "$1" $(( sz - 12 )) 8)" = "0 0 0 0 73 69 78 68" ] || return 1
  PNG_W=$(( (b[16] << 24) | (b[17] << 16) | (b[18] << 8) | b[19] ))
  PNG_H=$(( (b[20] << 24) | (b[21] << 16) | (b[22] << 8) | b[23] ))
  [ "$PNG_W" -gt 0 ] && [ "$PNG_H" -gt 0 ]
}

# ---------------------------------------------------------------- check (no browser, no python)

if [ "$mode" = --check ]; then
  [ -d "$DEST" ] || die "no directory at $DEST"
  [ -f "$DEST/manifest.tsv" ] || die "no manifest at $DEST/manifest.tsv"
  bad=0; n=0
  seen=" "
  while IFS=$'\t' read -r page vw bytes md5 pw ph; do
    case "$page" in page) continue;; esac            # header
    [ -n "$page" ] || continue
    # A Windows checkout can hand the manifest back with CRLF; strip the CR so the gate is portable.
    page=${page%$'\r'}; vw=${vw%$'\r'}; bytes=${bytes%$'\r'}
    md5=${md5%$'\r'}; pw=${pw%$'\r'}; ph=${ph%$'\r'}
    for v in "$vw" "$bytes" "$pw" "$ph"; do
      case "$v" in ''|*[!0-9]*) die "malformed manifest row: $page $vw $bytes $md5 $pw $ph";; esac
    done
    [ -n "$md5" ] || die "malformed manifest row: missing md5 for $page-$vw"
    case " $PAGES " in *" $page "*) ;; *) die "manifest names unknown page $page";; esac
    case " $WIDTHS " in *" $vw "*) ;; *) die "manifest names unknown width $vw for page $page";; esac
    case "$seen" in *" $page-$vw "*) die "duplicate manifest row for $page-$vw";; esac
    seen="$seen$page-$vw "
    n=$((n + 1))
    f="$DEST/$page-$vw.png"
    if [ ! -f "$f" ]; then die "missing $page-$vw.png"; fi
    got=$(md5of "$f")
    size=$(bytesof "$f")
    if [ "$got" != "$md5" ]; then echo "ui_shots: $page-$vw.png md5 $got, want $md5" >&2; bad=1; fi
    if [ "$size" != "$bytes" ]; then echo "ui_shots: $page-$vw.png $size bytes, want $bytes" >&2; bad=1; fi
    if ! png_ok "$f"; then echo "ui_shots: $page-$vw.png is not a complete PNG" >&2; bad=1; continue; fi
    gw=$PNG_W; gh=$PNG_H
    if [ "$gw" != "$pw" ] || [ "$gh" != "$ph" ]; then
      echo "ui_shots: $page-$vw.png is ${gw}x${gh}, manifest says ${pw}x${ph}" >&2; bad=1
    fi
    if [ "$gw" != "$vw" ]; then echo "ui_shots: $page-$vw.png width $gw, want viewport $vw" >&2; bad=1; fi
    if [ "$gh" -lt 400 ]; then echo "ui_shots: $page-$vw.png height $gh looks wrong" >&2; bad=1; fi
  done < "$DEST/manifest.tsv"
  want=$(( $(echo $PAGES | wc -w) * $(echo $WIDTHS | wc -w) ))
  if [ "$n" != "$want" ]; then echo "ui_shots: manifest has $n rows, want $want" >&2; bad=1; fi
  for page in $PAGES; do
    for w in $WIDTHS; do
      case "$seen" in *" $page-$w "*) ;; *) echo "ui_shots: manifest is missing $page-$w" >&2; bad=1;; esac
    done
  done
  extra=$(find "$DEST" -maxdepth 1 -name '*.png' | wc -l | tr -d ' ')
  if [ "$extra" != "$n" ]; then echo "ui_shots: $extra PNG files, manifest names $n" >&2; bad=1; fi
  if [ "$bad" != 0 ]; then die "check failed for $DEST"; fi
  note "$n shots, every md5, size and IHDR dimension matches $DEST/manifest.tsv"
  exit 0
fi

# ---------------------------------------------------------------- write (snapshot, serve, shoot)

[ -d "$SRC" ] || die "no source tree at $SRC (set LOBIQ_UI_SOURCE)"
command -v py >/dev/null 2>&1 || die "py -3 is required to build the snapshot"
command -v curl >/dev/null 2>&1 || die "curl is required to wait for the preview server"
command -v timeout >/dev/null 2>&1 || die "timeout is required to bound each Chrome run"
[ -n "$CHROME" ] || die "CHROME_BIN is not set; source .fleet/env.sh first"
[ -x "$CHROME" ] || die "CHROME_BIN is not executable ($CHROME)"

WORK=$(mktemp -d) || die "could not create a temp snapshot directory"
SRV=
cleanup() {
  local rc=$?
  trap - EXIT INT TERM ERR
  if [ -n "$SRV" ]; then kill "$SRV" 2>/dev/null || true; wait "$SRV" 2>/dev/null || true; fi
  if [ -n "$WORK" ] && [ -d "$WORK" ]; then
    rm -rf "$WORK" 2>/dev/null || warn "could not remove $WORK (a Chrome profile may still be open)"
  fi
  exit "$rc"
}
on_err() {
  local rc=$?
  echo "ui_shots: error at line ${BASH_LINENO[0]} (exit $rc): ${BASH_COMMAND}" >&2
}
trap cleanup EXIT
trap 'echo "ui_shots: interrupted" >&2; exit 130' INT TERM
trap on_err ERR

note "snapshot inputs from $SRC"
for d in "$SRC"/*/; do
  [ -d "$d" ] || continue
  b=$(basename "$d")
  case "$b" in
    studio) note "skip $b (the snapshot writes its own copy)"; continue;;
    lfsrc)
      if [ -d "$d/data/reports" ]; then
        mkdir -p "$WORK/lfsrc/data" || die "mkdir $WORK/lfsrc/data failed"
        cp -r "$d/data/reports" "$WORK/lfsrc/data/" || die "copy $d/data/reports failed"
        note "copy $b/data/reports (the exec reports; day stores are large and unused)"
      else
        note "skip $b/data/reports (not present)"
      fi
      continue;;
  esac
  cp -r "$d" "$WORK/" || die "copy $d failed"
  note "copy $b"
done

if ! py -3 studio/server.py --snapshot "$WORK" >"$WORK/snapshot.log" 2>&1; then
  echo "ui_shots: snapshot failed; last lines of the log:" >&2
  tail -n 20 "$WORK/snapshot.log" >&2
  exit 1
fi
cat "$WORK/snapshot.log"
[ -f "$WORK/studio/index.html" ] || die "snapshot wrote no index.html"
[ -f "$WORK/studio/snapshot.json" ] || die "snapshot wrote no snapshot.json"
rows=$(py -3 -c 'import json,sys; print(len(json.load(open(sys.argv[1], encoding="utf-8")).get("leaderboard", [])))' \
  "$WORK/studio/snapshot.json") || die "could not read the leaderboard rows from snapshot.json"
note "snapshot has $rows leaderboard rows"
if [ "$rows" = 0 ]; then warn "the leaderboard page will render its empty state"; fi

PORT=
for try in 1 2 3 4 5; do
  p=$(( 8800 + (RANDOM % 150) ))
  py -3 -m http.server "$p" --bind 127.0.0.1 --directory "$WORK/studio" >"$WORK/server-$p.log" 2>&1 &
  SRV=$!
  ok=0
  for i in $(seq 1 40); do
    if ! kill -0 "$SRV" 2>/dev/null; then break; fi
    if curl -fsS "http://127.0.0.1:$p/index.html" >/dev/null 2>&1; then ok=1; break; fi
    sleep 0.25
  done
  if [ "$ok" = 1 ]; then PORT=$p; note "preview server on 127.0.0.1:$p"; break; fi
  kill "$SRV" 2>/dev/null || true; wait "$SRV" 2>/dev/null || true; SRV=
  echo "ui_shots: preview server did not answer on port $p (attempt $try); log:" >&2
  tail -n 5 "$WORK/server-$p.log" >&2
done
[ -n "$PORT" ] || die "could not start the preview server on any of 5 ports"

mkdir -p "$DEST" || die "mkdir $DEST failed"
: > "$DEST/manifest.tsv" || die "could not truncate $DEST/manifest.tsv"
printf 'page\tviewport\tbytes\tmd5\tpng_width\tpng_height\n' >> "$DEST/manifest.tsv" \
  || die "could not write the manifest header"

for page in $PAGES; do
  for w in $WIDTHS; do
    f="$DEST/$page-$w.png"
    rm -f "$f" || die "could not remove the old $f"
    winf=$(cygpath -w "$f") || die "cygpath failed for $f"
    done_ok=0
    for attempt in 1 2 3; do
      prof="$WORK/prof-$page-$w-$attempt"
      log="$WORK/chrome-$page-$w-$attempt.log"
      rm -rf "$prof" 2>/dev/null || warn "could not clear the old profile $prof"
      crc=0
      timeout 90 "$CHROME" --headless=new --disable-gpu --no-sandbox --hide-scrollbars \
        --disable-dev-shm-usage --virtual-time-budget=5000 \
        --user-data-dir="$(cygpath -w "$prof")" --window-size="$w,$HEIGHT" \
        --screenshot="$winf" "http://127.0.0.1:$PORT/index.html#$page" \
        >"$log" 2>&1 || crc=$?
      for i in $(seq 1 40); do
        if png_ok "$f"; then done_ok=1; break; fi
        sleep 0.25
      done
      [ "$done_ok" = 1 ] && break
      echo "ui_shots: attempt $attempt for $page at ${w}px failed (chrome rc=$crc, file $( [ -f "$f" ] && bytesof "$f" || echo missing ) bytes)" >&2
      if [ -s "$log" ]; then tail -n 5 "$log" >&2; fi
      rm -f "$f"
    done
    [ "$done_ok" = 1 ] || die "no usable screenshot for $page at ${w}px after 3 attempts"
    pw=$PNG_W; ph=$PNG_H
    if [ "$pw" != "$w" ]; then
      die "$page at ${w}px rendered ${pw}px wide; Chrome did not honour the viewport"
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$page" "$w" "$(bytesof "$f")" "$(md5of "$f")" "$pw" "$ph" \
      >> "$DEST/manifest.tsv" || die "could not append $page-$w to the manifest"
    note "$page at ${w}px -> ${pw}x${ph}, $(bytesof "$f") bytes"
  done
done

total=$(($(wc -l < "$DEST/manifest.tsv") - 1))
note "$total shots written to $DEST"
