# Module `collections.spatial` (Layer 2 — P2)

`import collections.spatial`

UI-independent spatial indexes and checked Morton Z-order encoding:
`morton2`/`unmorton2`, `morton3`/`unmorton3`, `SpatialGrid[T]`, bounded
`QuadTree[T]`, and conservative `Bvh[T]` over minimal self-contained indexing
descriptors (`Point2`, `Bounds2`, `Bounds3`, `Ray3`). **Not a replacement for
future `geometry` algebra** — zero external geometry dependency. Runtime
dependencies: `memory`, `base.errors`, `math`.

## Error Codes (`21000..21099`)

| Constant | Code | `base.errors.Code` | Meaning |
|---|---|---|---|
| `err_invalid_config` | `21001` | `.invalid_input` | Invalid grid dimensions, cell size `<= 0` / non-finite, `max_depth <= 0`, `bucket_cap <= 0`, or `max_items <= 0` |
| `err_uninitialized` | `21002` | `.invalid_input` | Operation called on zero-value or destroyed spatial index |
| `err_invalid_coords` | `21003` | `.invalid_input` | `NaN` / `Inf` coordinate, inverted bounds (`min > max`), or zero-length ray direction |
| `err_out_of_bounds` | `21004` | `.invalid_input` | Item bounds completely outside index world extent, or Morton coordinate exceeds axis bit limit |
| `err_limit_exceeded` | `21005` | `.limit_exceeded` | Insertion exceeded `max_items` |
| `err_overflow` | `21006` | `.invalid_input` | Grid cell count or allocation overflow |
| `err_buffer_too_small` | `21007` | `.invalid_input` | Output slice `out.len < hit_count` in `query_into` / `intersect_into` / `query_bounds_into` (atomic: `out` unchanged) |

## Self-Contained Coordinate Descriptors (0 Heap)
Every index entry point (`insert`, `query_into`, `intersect_into`,
`query_bounds_into`, `new_bvh`) re-validates incoming `Bounds2`, `Bounds3`, and
`Ray3` values against `NaN`/`Inf`, inverted extents (`min > max`), and
zero-direction rays so struct literals cannot bypass safety checks.
- `pub struct Point2 { pub: x f64; y f64 }`
- `pub struct Bounds2 { pub: min_x f64; min_y f64; max_x f64; max_y f64 }`
  - `pub fn new_bounds2(min_x f64, min_y f64, max_x f64, max_y f64) !Bounds2` — rejects `NaN`/`Inf` and `min > max`. Zero-area point/segment items (`min == max`) are valid items; index `world` bounds require strictly positive finite width and height (`max_x > min_x && max_y > min_y` with finite `max_x - min_x` and `max_y - min_y`).
  - `pub fn (b Bounds2) intersects(other Bounds2) bool` (closed inclusive interval overlap `[min, max]`)
- `pub struct Bounds3 { pub: min_x f64; min_y f64; min_z f64; max_x f64; max_y f64; max_z f64 }`
  - `pub fn new_bounds3(min_x f64, min_y f64, min_z f64, max_x f64, max_y f64, max_z f64) !Bounds3`
  - `pub fn (b Bounds3) intersects(other Bounds3) bool`
- `pub struct Ray3 { pub: ox f64; oy f64; oz f64; dx f64; dy f64; dz f64; t_min f64; t_max f64 }`
  - Scalar fields (no `[3]f64` array) to remain 0-leak under V 0.5.3 `-gc none`.
  - `pub fn new_ray3(ox f64, oy f64, oz f64, dx f64, dy f64, dz f64, t_min f64, t_max f64) !Ray3` — rejects `NaN`/`Inf`, zero direction (`dx == 0 && dy == 0 && dz == 0`), `t_min < 0`, or `t_min > t_max`.

## Public Types & API

### Checked Morton Z-Order Codes
**Normative bit-interleaving convention:**
- `morton2(x, y)`: `x` bits occupy **even** bit positions (`0, 2, 4, …, 62`); `y` bits occupy **odd** positions (`1, 3, 5, …, 63`). Example: `morton2(1, 0) == 1`, `morton2(0, 1) == 2`, `morton2(3, 5) == 0b100111` (`39`).
- `morton3(x, y, z)`: `x` at `3k` (`0, 3, …`), `y` at `3k+1` (`1, 4, …`), `z` at `3k+2` (`2, 5, …`). Example: `morton3(1, 0, 0) == 1`, `morton3(0, 1, 0) == 2`, `morton3(0, 0, 1) == 4`.
- `pub const morton2_max_coord = u32(0xFFFF_FFFF)` (32 bits per axis -> `u64`)
- `pub const morton3_max_coord = u32(0x001F_FFFF)` (21 bits per axis -> `u64`)
- `pub fn morton2(x u32, y u32) u64` — total, infallible bit interleave over all 32-bit `(x, y)`.
- `pub fn unmorton2(code u64) (u32, u32)` — exact inverse of `morton2`.
- `pub fn morton2_bounded(x u32, y u32, bits u8) !u64` — enforces `1 <= bits <= 32` and `u64(x) < (u64(1) << bits)` (avoiding `u32` shift overflow at `bits == 32`), rejecting out-of-range axes with `err_out_of_bounds`.
- `pub fn morton3(x u32, y u32, z u32) !u64` — enforces `x, y, z <= morton3_max_coord` (`21`-bit limit per axis), rejecting larger coordinates with `err_out_of_bounds`.
- `pub fn unmorton3(code u64) (u32, u32, u32)` — exact inverse for 63-bit Morton3 codes.

### `SpatialGrid[T]`
Uniform 2D grid index with strictly positive finite `world` extents, cell counts,
and `max_items`. Items partially overlapping `world` are admitted and indexed in
every covered cell within `world`; queries outside `world` return only items
whose overlapping cells intersect the clipped query region (items completely
outside `world` are rejected on `insert` with `err_out_of_bounds`).
Deduplication uses a bounded per-query insertion-ID bitset (`ceil(len / 64)`
words, freed before return) so two distinct inserts with identical payloads are
both returned while multi-cell spanning items are never duplicated. Not
thread-safe. Single owner (`destroy()` idempotent).
- `pub struct SpatialGridConfig { pub: world Bounds2; cols int; rows int; max_items int }` (`world` valid with strictly positive finite width/height, `cols >= 1`, `rows >= 1`, `max_items >= 1`)
- `pub struct SpatialHit2[T] { pub: bounds Bounds2; item T }`
- `pub fn new_spatial_grid[T](cfg SpatialGridConfig) !SpatialGrid[T]`
- `pub fn (mut g SpatialGrid[T]) insert(bounds Bounds2, item T) !` — validates finite/ordered `bounds`, overlap with `world` (`err_out_of_bounds` if completely outside), and `len < max_items`.
- `pub fn (g &SpatialGrid[T]) query_into(query Bounds2, mut out []SpatialHit2[T]) !int` — validates `query`; overwrites `out[0..n]` (`out.len >= n`, never appends/reallocates; fails atomically with `err_buffer_too_small` leaving `out` unchanged if too small).
- `pub fn (g &SpatialGrid[T]) len() int`, `cols() int`, `rows() int`
- `pub fn (mut g SpatialGrid[T]) clear()`, `pub fn (mut g SpatialGrid[T]) destroy()`

### `QuadTree[T]`
Bounded-depth 2D quadtree with strictly positive finite `world` extents,
explicit `max_depth`, `bucket_cap`, and `max_items`. Splitting stops strictly
at `max_depth` (never infinite recursion even on identical coincident boxes!).
Not thread-safe. Single owner (`destroy()` idempotent).
- `pub struct QuadTreeConfig { pub: world Bounds2; max_depth int; bucket_cap int; max_items int }` (`world` strictly positive finite width/height, `max_depth in 1..20`, `bucket_cap >= 1`, `max_items >= 1`)
- `pub fn new_quad_tree[T](cfg QuadTreeConfig) !QuadTree[T]`
- `pub fn (mut q QuadTree[T]) insert(bounds Bounds2, item T) !` — validates `bounds` intersecting `world` and `len < max_items`.
- `pub fn (q &QuadTree[T]) query_into(query Bounds2, mut out []SpatialHit2[T]) !int` — validates `query`; overwrites `out[0..n]` with 100% exact recall (`out.len >= n`, `err_buffer_too_small` atomic if too small).
- `pub fn (q &QuadTree[T]) len() int`, `max_depth() int`
- `pub fn (mut q QuadTree[T]) clear()`, `pub fn (mut q QuadTree[T]) destroy()`

### `Bvh[T]` (3D Bounding Volume Hierarchy)
Immutable static BVH built over validated `BvhItem[T]` inputs with conservative
parent AABBs (`parent.bounds` encloses every descendant AABB) and IEEE-754
parallel-safe slab ray-box intersection (handles `dx == 0.0` / `-0.0` explicitly
before division, avoiding `0 * Inf = NaN`). Single owner (`destroy()` idempotent).
- `pub struct BvhItem[T] { pub: bounds Bounds3; item T }`
- `pub struct BvhHit[T] { pub: t_near f64; bounds Bounds3; item T }`
- `pub fn new_bvh[T](items []BvhItem[T], max_leaf_items int) !Bvh[T]` — validates all item bounds (rejects `NaN`/`Inf`/inverted) and `max_leaf_items >= 1`.
- `pub fn (b &Bvh[T]) intersect_into(ray Ray3, mut out []BvhHit[T]) !int` — validates `ray`; overwrites `out[0..n]` (`out.len >= n`, `err_buffer_too_small` atomic if too small) in **normative deterministic ascending `t_near` order** (breaking exact `t_near` ties by original input index) for all items hit in `[ray.t_min, ray.t_max]`.
- `pub fn (b &Bvh[T]) query_bounds_into(query Bounds3, mut out []BvhItem[T]) !int` — validates `query`; overwrites `out[0..n]` (`out.len >= n`, `err_buffer_too_small` atomic if too small).
- `pub fn (b &Bvh[T]) root_bounds() ?Bounds3`, `len() int`, `node_count() int`
- `pub fn (mut b Bvh[T]) destroy()`
