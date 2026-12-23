# Terrain Field And Clip Stack (`graphics3d`)

Import `/graphics3d` (or `/graphics3d/terrain-field`) for `TerrainField`, the CPU-side heightfield
model that layers ordered elevation sources, composable grading modifiers, and slope-scaled
fractal detail into a camera-centered clip stack with conservative min/max pyramids.

## Coordinate Frame And Sampling API

- **World coordinates:** right-handed Z-up (`+X` east, `+Y` north, `+Z` up) in `F64` meters.
- **Heights and normals:** heights are `F32` meters; normals are unit `Vec3` pointing `+Z`.
- **Single source of truth:** `height-at`, `normal-at`, and `sample-at` read the finest valid
  published clip-stack level whose window contains `(x, y)`, falling back to direct source,
  modifier, and fractal evaluation when no published level covers `(x, y)`.

```text
(let h (call (. field height-at) wx wy))
(let n (call (. field normal-at) wx wy))
(let (tuple z normal) (call (. field sample-at) wx wy))
(let (tuple lz lnormal) (call (. field sample-level) 2 wx wy))
(let exact-h (call (. field evaluate-height) wx wy))
```

- `finest-valid-level-at(x, y)` returns the finest published level index `0..level-count-1` whose
  valid rectangle covers `(x, y)`, or `-1` if none does.
- `level(index)` returns the currently published `ClipLevelBuffer` for level `index`.

## Reading Terrain Tiles (Carpets, Scatter, And Patches)

Downstream systems (such as plant carpets, tile scatter, and patch renderers) read terrain tiles
either directly from `TerrainField` or from a pinned `TerrainSnapshot`:

- `field.sample-tile-heights(min-x, min-y, cols, rows, cell-size, out)` fills a row-major
  `cols * rows` `(of Array F32)` starting at `(min-x, min-y)` with spacing `cell-size`. When a
  published clip level covers the tile at matching cell spacing and aligned grid origin, it copies
  rows directly out of the toroidal buffer; otherwise it bilinearly samples the finest covering
  level (or evaluates directly if uncovered).
- `buf.copy-tile-heights(min-gx, min-gy, cols, rows, dst)` extracts a row-major tile in global
  integer cell coordinates `(min-gx, min-gy)` from a `ClipLevelBuffer`, handling toroidal wrap and
  clamping at the window edges.
- `buf.copy-linear-heights(dst)` linearizes the full `window-size * window-size` toroidal height
  buffer into row-major order starting at `(buf.origin-x, buf.origin-y)`.
- `field.bake-terrain(width, depth, cell-size, origin)` evaluates sources and modifiers directly
  onto a `Terrain` grid for export or legacy mesh paths.

For in-flight frame safety, acquire a snapshot at frame start and release it when the frame finishes:

```text
(let snap (call (. field acquire-snapshot)))
(finally
  (call (. snap release))
)
(let lvl0 (call (. snap level) 0))
(let h (call (. snap height-at) wx wy))
```

`TerrainSnapshot` implements both `Closable` and `(of Usable Void)` and pins every level's
`ClipLevelBuffer` so background worker updates never overwrite buffers while an earlier frame reads
them.

## Ordered Height Sources

`TerrainSource` is a union of four value types:

- `ConstantHeightSource(height, resolution)`: flat reference elevation (`resolution` defaults to
  `1e9` m, acting as the coarsest base).
- `NoiseHeightSource.create(amplitude, frequency, octaves, seed, height-offset, resolution, lacunarity, persistence)`:
  infinite procedural fBm using 64-bit global integer lattice coordinates.
- `GridHeightSource.create(columns, rows, cell-size, heights, origin-x, origin-y, feather, height-offset, clamp-outside, resolution)`
  and `GridHeightSource.from-terrain(terrain, feather, height-offset, origin-x, origin-y, clamp-outside)`:
  wraps a `Terrain` or F64-origin elevation grid with optional feathered edge blending and NaN void
  fall-through to coarser sources beneath.
- `FunctionHeightSource(sampler, resolution, bounds, feather)`: analytic `F64 -> F32` height source
  with optional finite bounds and edge feathering.

Sources are stably sorted from coarsest to finest by `resolution` (ties keep caller order so later
sources win). Inside a bounded source past its `feather` margin, the finer source wins completely;
across the `feather` border it blends smoothly with cubic smoothstep over inward edge distance.

## Composable Modifiers

`TerrainModifier` is a union of immutable value types applied in list order after sources. Every
modifier precomputes a world `TerrainBounds` (`modifier-bounds`) for row culling and regional
invalidation:

- `FlattenPolygon.create(points, height, feather)` / `from-list(...)`: flattens the polygon
  interior to `height` and smoothly feathers outward over `feather` meters.
- `CutPath.create(points, half-width, feather, depth, elevations)` / `from-list(...)`: carves a
  polyline path by `depth` (relative mode when `elevations` is `null`) or grades the path flat to
  interpolated per-vertex `elevations - depth`.
- `DigBasin.create(points, depth, slope-width, floor-height)` / `from-list(...)`: excavates inside
  a closed polygon with smooth inward banks over `slope-width`, never raising ground outside or
  below `floor-height`.
- `RaiseBed.create(points, height, feather, absolute)` / `from-list(...)`: raises a closed polygon
  region additively (`absolute = false`) or up to at least `height` (`absolute = true`), feathering
  outward over `feather` meters.

Modifiers are composable values and can be updated later with regional invalidation:

- `field.add-modifier(modifier)` appends a modifier and invalidates only `modifier-bounds(modifier)`.
- `field.set-modifiers(modifiers)` replaces the modifier list and invalidates all levels.
- `field.invalidate(bounds)` invalidates either a specific `TerrainBounds` or all cells when `null`.

## Slope-Scaled Fractal Detail

`FractalDetail.create(amplitude, persistence, slope-min, slope-max, flat-scale, max-octaves, seed)`
synthesizes sub-source elevation relief below each cell's blended source resolution down to the
Nyquist spacing (`2 * level-cell-size`):

- Octaves lie on the global dyadic integer lattice (`2 * base-cell-size * 2^k` meters, so
  `0.5 * 2^k` at the default `base-cell-size`), hashed directly from 64-bit global integer cell
  coordinates so heights are bit-identical across thread counts, strip fill orders, and camera
  paths. Streamed level 0 and direct evaluation use the same octaves, whatever `base-cell-size` is.
- Displacement scales smoothly with base+modified terrain slope from `flat-scale` at `slope-min` to
  `1.0` at `slope-max`, keeping flattened pads and flat ground untouched when `flat-scale = 0`.
- High-resolution sources (`resolution <= 2 * cell-size`) receive zero fractal displacement.

## Clip Stack, Channels, And Min/Max Pyramid

`TerrainFieldConfig` configures:

- `window-size`: power of two `>= 16`, default `1024`.
- `level-count`: `1..16`, default `10`. Level `L` has `cell-size = base-cell-size * 2^L`
  (`0.25 m` at level 0 up to `128 m` at level 9, covering a 65 km half-extent at `W = 1024`).
- `base-cell-size`: default `0.25` m.
- `snap-step`: power of two window shift step in cells, default `16`, with hysteresis so windows do
  not oscillate at snap boundaries.
- `worker-threads` (default `8`) and optional external `worker` pool (`0` runs synchronously).

Each `ClipLevelBuffer` stores:

- `heights`: `(of Array F32)` (`R32F`), length `W * W`, toroidally addressed as
  `((gy & (W - 1)) * W) + (gx & (W - 1))`.
- `pyramid`: `MinMaxPyramid`, flat SoA `mins` and `maxs` arrays across `log2(W)` mips in
  window-local coordinates. Mip `0` (`(W/2) x (W/2)`) reduces each `2x2` cell block's `3x3`
  vertices, and higher mips reduce `2x2` children up to a `1x1` root. Every interpolated height in
  the valid window is guaranteed to lie inside its pyramid node bounds at every mip.
- `colors`: `(? (of Array U32))` (`RGBA8`, square-root encoded linear color), filled when the field
  has a `color-sampler` and `null` otherwise.
- `material-weights-0`: `(? (of Array U32))` (`RGBA8`), the weights of up to four material layers,
  scaled to add up to one. Filled when the field has a `material-sampler` and `null` otherwise.
  [Detail maps](graphics3d-detail-maps.md) describes how terrain draws them.
- Reserved optional `(? (of Array U32))` (`RGBA8`) channel slots (`normal-visibility`,
  `material-weights-1`, `canopy`), left `null` until later steps populate them.
- `last-full-refill`, `dirty-strip-count`, `dirty-strip-0`, and `dirty-strip-1` recording the
  global cell rectangles recomputed in the last update for region upload.

Conservative bounds queries:

- `field.bounds-for-world-rect(min-x, min-y, max-x, max-y, min-level)`
- `buf.bounds-for-world-rect(min-x, min-y, max-x, max-y)`
- `buf.bounds-for-cell-rect(gx0, gy0, gx1, gy1)`
- `pyr.node-bounds(mip, bx, by)` and `pyr.root-bounds`

## Streaming And Frame-Boundary Publish

- `request-update(x, y)`: non-blocking. Updates the camera target and schedules a background
  coordinator on the `Worker` pool. Levels update coarsest-first (`level-count - 1` down to `0`),
  evaluating only newly exposed strips with `for-all` over rows split across worker stripes.
- `publish()`: non-blocking frame-boundary swap of completed `ClipLevelBuffer`s into the published
  front array. Returns the number of levels published.
- `wait-until-ready(min-level)`: waits until levels `min-level..level-count-1` match the latest
  request and calls `publish()`.
- `update-sync(x, y)`: synchronous full update and publish.
- `is-level-ready(level)` and `is-settled`: query convergence against the latest target.
- `close()`: stops the coordinator and any pool owned by the field.
