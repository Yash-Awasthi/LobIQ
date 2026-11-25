#!/usr/bin/env bash
# Every stored day in one table, with the mean across days and a 95% bootstrap interval.
#
#   scripts/cross_day.sh [--data DIR]
#
# A day's messages are every chunk index in it summed - `<locate>.idx`, the 40-byte entries ingest
# writes - which is the total `lobiq replay` prints. Symbols are the locates `symbols.tsv` lists, not
# index files: one of those holds the day's system messages. The interval is the percentile bootstrap
# used elsewhere here: seed 1, 10000 resamples, the 2.5% and 97.5% points. Nothing replays a day, so
# this runs on a machine with no built tools.
set -euo pipefail

data=${LOBIQ_DATA:-$HOME/data}
while [ $# -gt 0 ]; do
    case "$1" in
    --data)
        [ $# -ge 2 ] || { echo "cross_day: --data needs a directory" >&2; exit 2; }
        data=$2
        shift 2
        ;;
    -h | --help)
        sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
        exit 0
        ;;
    *)
        echo "cross_day: unknown argument '$1' (usage: scripts/cross_day.sh [--data DIR])" >&2
        exit 2
        ;;
    esac
done
[ -d "$data" ] || { echo "cross_day: no such directory: $data" >&2; exit 2; }
data=$(cygpath -w "$data" 2>/dev/null || printf '%s' "$data")  # Windows python cannot open /c/...

python3 - "$data" <<'PY'
import os
import random
import struct
import sys

data = sys.argv[1]
entry = struct.Struct("<QIIIIQQ")  # IndexEntry: offset, comp, raw, n_msgs, reserved, first_ts, first_seq


def date_of(store):  # store-S010725-v50
    s = store.split("store-", 1)[1]
    return f"20{s[5:7]}-{s[1:3]}-{s[3:5]}"


def fail(message):
    print(message, file=sys.stderr)
    sys.exit(2)


def symbols_of(store_dir):
    path = os.path.join(store_dir, "symbols.tsv")
    if not os.path.exists(path):
        fail(f"cross_day: {path} is missing (ingest writes it; lobiq days lists what is here)")
    with open(path, encoding="utf-8") as tsv:
        return [int(line.split()[0]) for line in tsv if line.split()]


def messages_of(store_dir):
    total = 0
    for name in sorted(os.listdir(store_dir)):
        if not name.endswith(".idx"):
            continue
        idx = os.path.join(store_dir, name)
        with open(idx, "rb") as f:
            blob = f.read()
        if len(blob) % entry.size:
            fail(f"cross_day: {idx}: {len(blob)} bytes is not a multiple of {entry.size}")
        total += sum(entry.unpack_from(blob, off)[3] for off in range(0, len(blob), entry.size))
    return total


days = []
for name in sorted(os.listdir(data)):
    store_dir = os.path.join(data, name)
    if not (name.startswith("store-S") and name.endswith("-v50") and os.path.isdir(store_dir)):
        continue
    days.append((name[len("store-") : -len("-v50")], date_of(name), len(symbols_of(store_dir)), messages_of(store_dir)))

if not days:
    fail(f"cross_day: no stored days in {data} (lobiq days lists them)")


def mean(values):
    return sum(values) / len(values)


def interval(values):
    rng = random.Random(1)
    n = len(values)
    means = sorted(mean([values[rng.randrange(n)] for _ in range(n)]) for _ in range(10000))
    return means[249], means[9749]  # the 2.5% and 97.5% points of 10000 resamples


print(f"Messages over every stored day in {data}, with 95% bootstrap intervals over days:")
print()
print("| day | date | symbols | messages | messages/symbol |")
print("|---|---|---|---|---|")
for day, date, nsym, msgs in days:
    per_symbol = f"{msgs / nsym:.0f}" if nsym else "-"
    print(f"| {day} | {date} | {nsym} | {msgs} | {per_symbol} |")
print()
print("| | n | Mean | 95% interval |")
print("|---|---|---|---|")
for label, values in (
    ("messages/day", [d[3] for d in days]),
    ("messages/symbol/day", [d[3] / d[2] for d in days if d[2]]),
):
    if not values:
        continue
    lo, hi = interval(values)
    print(f"| {label} | {len(values)} | {mean(values):.0f} | [{lo:.0f}, {hi:.0f}] |")
PY
