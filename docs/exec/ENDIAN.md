# Endianness and alignment

The tree is little-endian only. `src/data/store.hpp:23` makes that a compile-time requirement, and
the binary formats below are host-order structs copied with `memcpy`, not a named on-disk byte order.
The one format that names a byte order is the ITCH payload, decoded field by field as big-endian. A
big-endian host is unsupported; the exact break sites are in the last section. No qemu big-endian
target and no cross build exists here, so this is documentation, not a test result. The layouts
themselves are in [FORMATS.md](FORMATS.md).

## Formats

| Format | Where | Byte order | Padding / alignment | Enforced by |
|---|---|---|---|---|
| ITCH message payload | inside tape records, `.gz` input and framed slices | big-endian fields, read by name: `load_be16/32/48/64` (src/feed/itch.hpp:195-232) | no struct cast; fixed byte offsets | decoder is byte-wise (src/core/endian.hpp:10-47); no static_assert needed or present |
| tape record header | `.zst`/`.lz4` records: `{u64 seq, u16 len}` (src/data/store.cpp:26, 167-168 write, 88-89 read) | host order, `memcpy` of the integers | 10 bytes, no padding | no assert on the header; the build is gated by src/data/store.hpp:23 |
| tape index | `<locate>.idx`, array of `IndexEntry` (src/data/store.hpp:25-33) | host order, raw struct read/write (src/data/store.cpp:46-47, 132, 200) | natural layout; `sizeof` 40 | `static_assert(sizeof(IndexEntry) == 40)` src/data/store.hpp:34; little-endian assert store.hpp:23 |
| book checkpoint data | `<locate>.ckp`, zstd frames of a `TickBook` image (apps/checkpoint.cpp:60-73) | host order, `memcpy` of `Header`, bitmaps, pools (src/book/tick_book.hpp:307-314) | natural layout; `Header` is 64 bytes with no padding, not asserted | same-build caveat src/book/tick_book.hpp:292-294; no size or endian assert |
| book checkpoint index | `<locate>.cki`, array of `CheckpointEntry` (src/data/checkpoint.hpp:18-25) | host order, raw struct (apps/checkpoint.cpp:73 write; src/data/checkpoint.hpp:39 read) | natural layout; `sizeof` 32 | `static_assert(sizeof(CheckpointEntry) == 32)` src/data/checkpoint.hpp:26; no endian assert |
| book image internals | `Hot`/`Cold` order records, ID-table `Slot`s, `Level`, `OverLevel` (src/book/order_store.hpp:66-75, src/book/id_map.hpp:68-82) | host order, `memcpy` through `detail::put/get` (src/book/order_store.hpp:20-34) | natural layout; `Hot` 16 and `Slot` 8 asserted, `Cold` and `Level` not | `static_assert(sizeof(Hot) == 16)` src/book/order_store.hpp:81; `static_assert(sizeof(Slot) == 8)` src/book/id_map.hpp:39 |
| session | `session.tsv`, `markets.tsv`, `c0/*.jsonl.zst` (src/pm/session.hpp:53, 149-150) | text: decimal integers, UTF-8 | none | no assert; the JSON key matcher assumes little-endian (src/pm/msg.hpp:61-66, 86-112) |
| report | `report.html`, `summary.csv`, `timeline.csv` (src/pm/report.hpp:48-51) | text: decimal via `report::num` and `std::to_string` | none | no assert |
| pool memory | every `Pool<T>` (src/core/pool.hpp:72-91) | host order; anonymous mapping, never a file | natural alignment of `T` | `static_assert(std::is_trivially_copyable_v<T>)` src/core/pool.hpp:36 |

No format struct uses `#pragma pack` or a `packed` attribute, so each row's layout is the compiler's
natural layout and the size asserts above are the only layout checks. `.cki` and the tape index are
read by casting the file bytes into a struct array (src/data/checkpoint.hpp:39, src/data/store.cpp:46-47);
`.ckp` is read back through `detail::get` into the same structs (src/book/tick_book.hpp:321-335). The
ITCH decoder never reinterprets a message as a struct; it constructs host-order fields from named
big-endian loads (src/feed/itch.hpp:195-232).

## Big-endian

Unsupported. The formats are not portable between hosts of different byte order, and a big-endian
build stops before it can read one:

- `src/data/store.hpp:23` is
  `static_assert(std::endian::native == std::endian::little, "store format is little-endian");`
  so any target that includes the store header fails to compile. This is the reason a big-endian
  qemu run does not exist: there is no binary to run.
- If that assert were removed, the record header would be read and written in host order
  (src/data/store.cpp:88-89 and 167-168). A tape written on a little-endian host would deliver a
  byte-swapped `seq` and `len`; `parse_record` would then reject the record as overrunning its
  chunk (src/data/store.cpp:90) and report `"corrupt record"` (src/data/store.cpp:232, 345).
- The tape index would be misread: `read_index` fills `IndexEntry` by a raw stream read
  (src/data/store.cpp:46-47), so `offset`, `comp_size` and `raw_size` are byte-swapped.
  `read_chunk` would seek to the swapped offset and size the buffers from the swapped sizes
  (src/data/store.cpp:65-71), giving `"short read on chunk"` or a huge allocation.
- The checkpoint index would be misread the same way: `read_checkpoints` reads `CheckpointEntry`
  raw (src/data/checkpoint.hpp:39), so `read_state` seeks and resizes from swapped fields
  (src/data/checkpoint.hpp:45-48) and reports `"short checkpoint read"` or `"corrupt checkpoint"`.
- A `.ckp` image is self-consistent only on the host that wrote it: `save` copies the `Header`
  (src/book/tick_book.hpp:307) and `load` copies it back (src/book/tick_book.hpp:321), but the magic
  itself is host-order. A little-endian image on a big-endian host fails `h.magic != kMagic`
  (src/book/tick_book.hpp:321, magic at 348) and is reported as `"corrupt checkpoint"`
  (apps/itch_book.cpp:82).
- The book image internals follow the same header: the ID table copies a `capacity,size` head and
  then the slots (`src/book/id_map.hpp:69-81`), and the order store copies `Hot`/`Cold` arrays
  (`src/book/order_store.hpp:66-74`). The swapped head fails the `has_single_bit` check
  (`src/book/id_map.hpp:76`), so a foreign image is rejected rather than silently used.
- Two text paths are endian-dependent even though their files are text. The PM JSON parser builds
  little-endian comparison words in `lit` (`src/pm/msg.hpp:61-66`) and compares them against native
  loads (`src/pm/msg.hpp:86-112`), so on a big-endian host every field name would miss and the
  session would decode as empty fields. `itch_refs` byte-swaps unconditionally
  (`src/data/lookahead.hpp:76-80`), so it would return swapped references; it is used only by
  `bench/book_study.cpp:366,372`.

The ITCH decoder is not the blocker: `be16_to_host`, `be32_to_host` and `be64_to_host` branch on
`std::endian::native` (src/core/endian.hpp:10-32), so the payload reads identically on either order.
Everything wrapped around that payload is little-endian by construction or by assert.
