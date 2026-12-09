# Module `collections.text` (Layer 2 — P2)

`import collections.text`

UTF-8 validated text structures with explicit byte vs rune offsets: `Rope`,
`TextIndex`, bounded `Interner` (`SymbolId`), and `GapBuffer`. Runtime
dependencies: `collections.hash`, `memory`, `base.errors`, `sync.stdatomic`.

## Error Codes (`20700..20799`)

| Constant | Code | `base.errors.Code` | Meaning |
|---|---|---|---|
| `err_invalid_config` | `20701` | `.invalid_input` | Non-positive `chunk_size`, `max_bytes`, `max_symbols`, or `initial_cap > max_bytes` |
| `err_uninitialized` | `20702` | `.invalid_input` | Operation called on zero-value or destroyed structure |
| `err_invalid_utf8` | `20703` | `.invalid_input` | Malformed UTF-8 byte sequence (overlong, surrogate, truncated, invalid continuation) |
| `err_not_char_boundary` | `20704` | `.invalid_input` | Byte offset falls inside a multi-byte UTF-8 code point |
| `err_out_of_bounds` | `20705` | `.invalid_input` | Byte offset, line index, or range (`start > end`) out of bounds |
| `err_limit_exceeded` | `20706` | `.limit_exceeded` | Operation would exceed `max_bytes` or `max_symbols` |
| `err_invalid_symbol` | `20707` | `.invalid_input` | Zero-value or out-of-range `SymbolId` |
| `err_store_mismatch` | `20708` | `.conflict` | `SymbolId` originated from a different `Interner` |
| `err_buffer_too_small` | `20709` | `.invalid_input` | Output slice `out.len < required_bytes` in `slice_into`/`copy_into` (atomic: `out` unchanged) |

## Shared UTF-8 Helpers
- `pub fn is_valid_utf8(bytes []u8) bool` — strict RFC 3629 UTF-8 validation (0 allocations).
- `pub fn count_runes(s string) !int` — validates UTF-8 and returns exact Unicode scalar value count.

## Public Types & API

### `Rope`
Balanced chunk tree (weighted binary/B-tree chunks of validated UTF-8 bytes)
with explicit `chunk_size` and `max_bytes` ceiling. Not thread-safe. Single
owner (`destroy()` idempotent).
- `pub struct RopeConfig { pub: chunk_size int; max_bytes int }` (`chunk_size >= 8`, `max_bytes >= chunk_size`)
- `pub fn new_rope(cfg RopeConfig, initial string) !Rope` — validates UTF-8 and `initial.len <= max_bytes`.
- `pub fn (mut r Rope) insert(byte_pos int, s string) !` — validates UTF-8, `0 <= byte_pos <= byte_len`, code-point boundary (`err_not_char_boundary`), and `byte_len + s.len <= max_bytes` before mutating.
- `pub fn (mut r Rope) delete_range(start_byte int, end_byte int) !` — validates `[start_byte, end_byte)` bounds and UTF-8 boundaries before mutating.
- `pub fn (r &Rope) slice_into(start_byte int, end_byte int, mut out []u8) !int` — overwrites `out[0..n]` (`n = end_byte - start_byte`, requires `out.len >= n`, never appends/reallocates; fails atomically with `err_buffer_too_small` leaving `out` unchanged if too small).
- `pub fn (r &Rope) to_string() !string` — allocates an owned UTF-8 `string` (caller owns and must free under `-gc none`).
- `pub fn (r &Rope) snapshot() !Rope` — produces an independent isolated copy of the current rope state; mutating the original never affects the snapshot.
- `pub fn (r &Rope) byte_len() int`, `rune_len() int`, `line_count() int`
- `pub fn (mut r Rope) destroy()`

### `TextIndex`
Immutable owned UTF-8 text and LF-only (`\n`) line-prefix index (1-to-1
correspondence between byte offsets, 0-based line numbers, byte columns, and
rune columns).
- **LF-only boundary semantics:** empty string `""` has `line_count() == 1`
  with `line_at(0) -> (0, 0, 0)` and `line_bounds(0) -> [0, 0)`; `"a\n"` has
  `line_count() == 2` with `line_at(2) -> (1, 0, 0)` and `line_bounds(1) -> [2, 2)`;
  `"a\r\n"` excludes only `\n` so `line_bounds(0) -> [0, 2)` (retaining `\r`).
Single owner (`destroy()` idempotent).
- `pub struct LinePos { pub: line int; col_bytes int; col_runes int }`
- `pub struct ByteRange { pub: start int; end int }`
- `pub fn new_text_index(content string) !TextIndex` — validates UTF-8 and clones content + builds line-start prefix table.
- `pub fn (t &TextIndex) line_at(byte_offset int) !LinePos` — O(log L + col); validates `0 <= byte_offset <= byte_len` and UTF-8 boundary (`err_not_char_boundary`).
- `pub fn (t &TextIndex) line_bounds(line int) !ByteRange` — O(1); half-open byte range `[start, end)` of line `line` (excluding trailing `\n`), failing with `err_out_of_bounds` if `line < 0 || line >= line_count()`.
- `pub fn (t &TextIndex) byte_len() int`, `rune_len() int`, `line_count() int`
- `pub fn (mut t TextIndex) destroy()`

### `Interner` & `SymbolId`
Bounded UTF-8 string deduplicator assigning opaque `SymbolId` handles tagged
with a checked process-unique atomic `store_id` (`sync.stdatomic`, failing
before `u64` wraparound). Pre-allocates its contiguous `max_bytes` byte arena
at construction so `intern()` never relocates existing bytes and previously
resolved strings remain valid until `Interner.destroy()`. Not thread-safe per
instance (concurrent construction of distinct `Interner` instances is safe).
Single owner (`destroy()` idempotent).
- `pub struct SymbolId` (private `store_id u64`, `index u32`; `is_valid() bool`, `index() u32`, `equals(other SymbolId) bool`)
- `pub struct InternerConfig { pub: max_symbols int; max_bytes int; seed hash.HashSeed }` (`max_symbols >= 1`, `max_bytes >= 1`)
- `pub fn new_interner(cfg InternerConfig) !Interner`
- `pub fn (mut it Interner) intern(s string) !SymbolId` — validates UTF-8; returns existing `SymbolId` on duplicate, or stores new symbol rejecting `len >= max_symbols` or `used_bytes + s.len > max_bytes` (`err_limit_exceeded`, state unchanged).
- `pub fn (it &Interner) lookup(s string) ?SymbolId` — O(1) average; does not mutate.
- `pub fn (it &Interner) resolve(id SymbolId) !string` — returns **borrowed** `string` view (**never free**; valid until `Interner.destroy()`); rejects invalid (`err_invalid_symbol`) or cross-interner (`err_store_mismatch`) IDs.
- `pub fn (it &Interner) copy_into(id SymbolId, mut out []u8) !int` — overwrites `out[0..n]` (`out.len >= n`, `err_buffer_too_small` atomic if too small).
- `pub fn (it &Interner) contains_id(id SymbolId) bool`, `len() int`, `used_bytes() int`, `store_id() u64`
- `pub fn (mut it Interner) destroy()`

### `GapBuffer`
Cursor-centric editable UTF-8 buffer with explicit `initial_cap <= max_bytes`.
Not thread-safe. Single owner (`destroy()` idempotent).
- `pub struct GapBufferConfig { pub: initial_cap int; max_bytes int }` (`1 <= initial_cap <= max_bytes`)
- `pub fn new_gap_buffer(cfg GapBufferConfig) !GapBuffer`
- `pub fn (mut g GapBuffer) move_cursor(byte_pos int) !` — validates `0 <= byte_pos <= byte_len` and UTF-8 boundary.
- `pub fn (mut g GapBuffer) insert(s string) !` — validates UTF-8 and `byte_len + s.len <= max_bytes` before mutating; advances cursor past inserted bytes.
- `pub fn (mut g GapBuffer) delete_before(byte_count int) !` — validates `0 <= byte_count <= cursor` and that `cursor - byte_count` is a UTF-8 boundary (`err_not_char_boundary`) before mutating.
- `pub fn (mut g GapBuffer) delete_after(byte_count int) !` — validates `0 <= byte_count <= byte_len - cursor` and that `cursor + byte_count` is a UTF-8 boundary (`err_not_char_boundary`) before mutating.
- `pub fn (g &GapBuffer) copy_into(mut out []u8) !int` — overwrites `out[0..byte_len]` (`out.len >= byte_len`, `err_buffer_too_small` atomic if too small).
- `pub fn (g &GapBuffer) to_string() !string` — allocates a **caller-owned** UTF-8 `string` (caller must free under `-gc none`).
- `pub fn (g &GapBuffer) cursor() int`, `byte_len() int`, `cap() int`
- `pub fn (mut g GapBuffer) clear()`, `pub fn (mut g GapBuffer) destroy()`
