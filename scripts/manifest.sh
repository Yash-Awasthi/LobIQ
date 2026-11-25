#!/usr/bin/env bash
# The stored days' manifest: sha256 per file, with each day's symbols, messages and date.
#
#   scripts/manifest.sh [--data DIR] [--file PATH] [--write | --check]
#
# --write hashes every file of every `store-S*-v50` day and writes one tab-separated row per file
# with the day's date, its listed-symbol count and its every chunk index's messages summed (the
# total `lobiq replay` prints). --check, the default, re-hashes and exits 1 on a changed, missing
# or extra file, so one command answers whether these are still the days the manifest describes.
# Dates come from the store names, as everywhere else here; nothing else records them.
set -euo pipefail

data=${LOBIQ_DATA:-$HOME/data}
manifest=
mode=check
while [ $# -gt 0 ]; do
    case "$1" in
    --data)
        [ $# -ge 2 ] || { echo "manifest: --data needs a directory" >&2; exit 2; }
        data=$2
        shift 2
        ;;
    --file)
        [ $# -ge 2 ] || { echo "manifest: --file needs a path" >&2; exit 2; }
        manifest=$2
        shift 2
        ;;
    --write | --check)
        mode=${1#--}
        shift
        ;;
    -h | --help)
        sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
        exit 0
        ;;
    *)
        echo "manifest: unknown argument '$1' (try --write or --check)" >&2
        exit 2
        ;;
    esac
done
[ -d "$data" ] || { echo "manifest: no such directory: $data" >&2; exit 2; }
manifest=${manifest:-${LOBIQ_MANIFEST:-$data/manifest.tsv}}
data=$(cygpath -w "$data" 2>/dev/null || printf '%s' "$data")  # Windows python cannot open /c/...
manifest=$(cygpath -w "$manifest" 2>/dev/null || printf '%s' "$manifest")

python3 - "$data" "$manifest" "$mode" <<'PY'
import hashlib
import os
import struct
import sys

data, path, mode = sys.argv[1], sys.argv[2], sys.argv[3]
entry = struct.Struct("<QIIIIQQ")  # IndexEntry: offset, comp, raw, n_msgs, reserved, first_ts, first_seq
header = ["day", "date", "symbols", "messages", "file", "bytes", "sha256"]
preamble = "# lobiq manifest 1: one row per file, sha256 over its bytes"


def fail(message, code=2):
    print(message, file=sys.stderr)
    sys.exit(code)


def date_of(store):  # store-S010725-v50
    s = store.split("store-", 1)[1]
    return f"20{s[5:7]}-{s[1:3]}-{s[3:5]}"


def symbols_of(store_dir):
    tsv = os.path.join(store_dir, "symbols.tsv")
    if not os.path.exists(tsv):
        fail(f"manifest: {tsv} is missing (ingest writes it; lobiq days lists what is here)")
    with open(tsv, encoding="utf-8") as stream:
        return len([line for line in stream if line.split()])


def messages_of(store_dir):
    total = 0
    for name in sorted(os.listdir(store_dir)):
        if not name.endswith(".idx"):
            continue
        with open(os.path.join(store_dir, name), "rb") as stream:
            blob = stream.read()
        if len(blob) % entry.size:
            fail(f"manifest: {store_dir}/{name}: {len(blob)} bytes is not a multiple of {entry.size}")
        total += sum(entry.unpack_from(blob, off)[3] for off in range(0, len(blob), entry.size))
    return total


# One row per regular file of every stored day, days and files sorted so a diff is a real change.
rows = []
for name in sorted(os.listdir(data)):
    store_dir = os.path.join(data, name)
    if not (name.startswith("store-S") and name.endswith("-v50") and os.path.isdir(store_dir)):
        continue
    day, date = name[len("store-") : -len("-v50")], date_of(name)
    nsym, nmsg = symbols_of(store_dir), messages_of(store_dir)
    for file in sorted(os.listdir(store_dir)):
        full = os.path.join(store_dir, file)
        if not os.path.isfile(full):
            continue
        with open(full, "rb") as stream:
            blob = stream.read()
        rows.append((day, date, nsym, nmsg, file, len(blob), hashlib.sha256(blob).hexdigest()))

if not rows:
    fail(f"manifest: no stored days in {data} (lobiq days lists them)")

dates = sorted({row[1] for row in rows})
range_of = dates[0] if len(dates) == 1 else f"{dates[0]}..{dates[-1]}"
per_day = {}
for row in rows:
    files, size = per_day.get(row[0], (0, 0))
    per_day[row[0]] = (files + 1, size + row[5])
total = sum(row[5] for row in rows)
body = "\n".join([preamble, "\t".join(header)] + ["\t".join(str(value) for value in row) for row in rows]) + "\n"

if mode == "write":
    with open(path, "w", encoding="utf-8", newline="\n") as stream:
        stream.write(body)
    print(f"manifest: wrote {path}: {len(rows)} files, {total} bytes, dates {range_of}")
    sys.exit(0)

if not os.path.exists(path):
    fail(f"manifest: no manifest at {path}; write one with --write")

with open(path, encoding="utf-8", newline="") as stream:
    recorded = [line.rstrip("\r\n").split("\t") for line in stream if line.strip() and not line.startswith("#")]
if not recorded or recorded[0] != header:
    fail(f"manifest: {path} is not a manifest this script wrote (its header is not {header})")
recorded = recorded[1:]

problems = 0
have = {(row[0], row[4]): row for row in rows}
seen = set()
for row in recorded:
    if len(row) != len(header):
        print(f"manifest: {path}: malformed row with {len(row)} columns: {row}", file=sys.stderr)
        problems += 1
        continue
    key = (row[0], row[4])
    seen.add(key)
    now = have.get(key)
    if now is None:
        print(f"manifest: {row[0]}/{row[4]}: in the manifest, not on disk", file=sys.stderr)
        problems += 1
    elif row[6] != now[6]:
        print(f"manifest: {row[0]}/{row[4]}: is {now[6]}, the manifest has {row[6]}", file=sys.stderr)
        problems += 1
    elif row[1:4] != [str(value) for value in now[1:4]] or row[5] != str(now[5]):
        print(f"manifest: {row[0]}/{row[4]}: date, symbols, messages or bytes differ from disk", file=sys.stderr)
        problems += 1
for key in sorted(set(have) - seen):
    print(f"manifest: {key[0]}/{key[1]}: on disk, not in the manifest", file=sys.stderr)
    problems += 1
if problems:
    fail(f"manifest: {problems} problem(s) against {path}", 1)

print(f"manifest: {path}: {len(rows)} files over {len(per_day)} days match, dates {range_of}")
PY
