# The three day-stores

<!-- result-header
machine: x86-64 20-core, Ubuntu 24.04.5 LTS, g++ 13.3.0 (Docker container, WSL2 host)
date: 2026-11-26
commit: 5bfaaad
seed: none
train: none
test: none
chosen: none
command: sha256sum /data/<day>.NASDAQ_ITCH50.gz; gzip -t /data/<day>.NASDAQ_ITCH50.gz; ingest /build/data/store-<day> /data/<day>.NASDAQ_ITCH50.gz
raw: public Nasdaq ITCH 5.0 sample days 01302019, 03272019, 12302019 from https://emi.nasdaq.com/ITCH/Nasdaq%20ITCH, not in the repository
-->

How the three stores used by the execution results were obtained and checked, with the download defect
that cost one full re-download on 2026-11-26. Every number here is either printed by `ingest` into a log
under `/build` or computed by the command named beside it.

## Days

| day | gz bytes | gz sha256 | raw bytes | store | symbols | ingest s |
|---|---|---|---|---|---|---|
| 2019-01-30 (01302019) | 4,764,426,091 | 8c97b5b13bc451c012c2466fb7e258da134dab29aa47b67fe7b0088c78e870be | 14,192,816,164 | 4.9 GiB | 8,713 | 1,286 |
| 2019-03-27 (03272019) | 5,510,131,732 | 7997025b9e09dd6c2ecb0bfa48a856197e6e800711ab67367ee0f2ab724b9ba8 | 16,252,419,421 | 5.6 GiB | 8,712 | 1,370 |
| 2019-12-30 (12302019) | 3,524,013,057 | ef03df46a27e6bda4dead017f84c2e3979df7211f02c7868b51d53fceb99c689 | 10,401,366,149 | 3.6 GiB | 8,906 | 866 |

The gz sha256 values were computed on 2026-11-26 with `sha256sum /data/<day>.NASDAQ_ITCH50.gz`; the
sizes were read with `ls -l`. Raw bytes, symbol count and ingest seconds are the fields `ingest` writes
into `/build/ingest19.log`, `/build/ingest27.log` and `/build/ingest30.log`; each log also records
`bad 0`, `trailing_bytes 0` and `INGEST-EXIT 0` on the frames it read (368,366,634 / 422,264,305 /
268,744,780). The store column is the store directory size (`du -sh`), the same 4.9, 5.6 and 3.6 GiB the
ingest logs print.

## How they were obtained

The three files are Nasdaq's public ITCH 5.0 sample days, fetched from
`https://emi.nasdaq.com/ITCH/Nasdaq%20ITCH/<day>.NASDAQ_ITCH50.gz` into `/data`, each checked with
`gzip -t` and then read by `ingest` into `/build/data/store-<day>`. `ingest` prints the SHA-256 of the
gzip it consumed as `source_sha256`, so each log ties the store to the download it came from:

```
source_sha256 8c97b5b13bc451c012c2466fb7e258da134dab29aa47b67fe7b0088c78e870be   (01302019)
source_sha256 7997025b9e09dd6c2ecb0bfa48a856197e6e800711ab67367ee0f2ab724b9ba8   (03272019)
source_sha256 ef03df46a27e6bda4dead017f84c2e3979df7211f02c7868b51d53fceb99c689   (12302019)
```

All three files pass `gzip -t` today, and the sha256 above (computed now) equals the `source_sha256`
each ingest log recorded, so the stores on disk are the ones those logs describe.

## Downloader defect, 2026-11-26

**Cause.** The ranged fetcher's retry loop appended onto a file that was already longer than the
server's declared length. The second pass therefore wrote only the tail it thought was missing, and the
concatenation came out at exactly the right size while the bytes in the middle were wrong. Size matching
Content-Length is not proof of content, and the fetcher had treated it as proof.

**Detection.** `gzip -t` failed with `invalid compressed data--format violated` after the file size
already matched the Content-Length. The 2019-12-30 day is the case that caught it: `/build/day3.log`
shows the size check passing and the gzip check failing, `/build/day3b.log` shows the retry path
truncating an over-long 3,992,722,381-byte file to 3,524,013,057 and still failing, and `/build/day3c.log`
shows the acceptance run.

**Fix.** The fetcher writes its `.done` marker only after `gzip -t` passes; an on-disk file longer than
the declared length is deleted and fetched from zero instead of truncated or resumed; and
`scripts/ingest_day.sh` now refuses to resume an over-long file and runs `gzip -t` before ingest. The
last point is the general lesson: a size plus a gzip magic byte is not proof of a whole stream, which
that failure demonstrated by passing both checks.

**Cost.** One full re-download of 3,524,013,057 bytes, about 30 minutes at the server's ~2 MB/s.

## The guard's proof

A local HTTP fixture (`python3 -m http.server`) served a 78-byte valid gzip. A 4,000-byte random
leftover was placed where the download would land, and `scripts/ingest_day.sh` was run against the
fixture:

```
local file is 4000 bytes, server says 78: re-downloading from zero
```

after which the downloaded file was 78 bytes and:

```
IDENTICAL to the served file
```

The second case served a right-sized corrupt stream (100 bytes beginning with the gzip magic bytes and
then zeros). The size and magic checks passed; the CRC walk did not:

```
gzip CRC/length check failed, removed the file: corrupt.gz
```

The script exited 1, the corrupt file was removed, and no `.done` marker was written. Both messages above
are verbatim from the run.

The patched `scripts/ingest_day.sh` is part of this commit; the two checks it adds are the oversize
refusal and the `gzip -t` gate.
