# GUI Display Scene

`DisplayScene` is the renderer-owned retained representation of a painted `Box` tree. Every
`Window` frame goes through it: the Metal path encodes the committed scene with `frame-metal`, and
the fallback path, on platforms that can show one, replays it into a retained CoreGraphics surface
with `frame`.

## Frame phases

Scene use has three non-interleaved phases:

1. `build` or `update` mutates the working view. Paint invalidation selects chunks to re-record,
   invalid-below prunes descent, and the Box child-list generation detects membership changes.
2. `commit` publishes that complete view.
3. `frame` reads the committed view and replays damage. It cannot invoke maintenance or any Box
   paint hook.

`maintain` is the Window-facing convenience operation for the first two phases.

## Stable packed item layout

Every `DisplayChunk.items` list is one contiguous, z-ordered store of `DisplayItem` values. The
layout is the native bulk-encode seam and must not be replaced with per-item FFI calls:

| Offset | Field | Type | Meaning |
| ---: | --- | --- | --- |
| 0 | `kind` | `U8` | quad, border, glyph, vector, image, opaque, shadow, styled, canvas image, backdrop, canvas pattern, sprite, backdrop shader, or quad batch |
| 1 | `flags` | `U8` | kind-specific presence and representation flags |
| 2 | `aux` | `U16` | kind-specific small value, currently text alignment |
| 4 | `x` | `F32` | logical geometry |
| 8 | `y` | `F32` | logical geometry |
| 12 | `width` | `F32` | logical geometry |
| 16 | `height` | `F32` | logical geometry |
| 20 | `value` | `F32` | kind-specific scalar, currently border width |
| 24 | `data0` | `U32` | packed RGBA8, handle index, or side-table index |
| 28 | `data1` | `U32` | handle generation or secondary payload |
| 32 | `data2` | `U32` | packed RGBA8, palette offset, or tint |
| 36 | `data3` | `U32` | palette count or clip side-table index |

The record is exactly 40 bytes, aligned to four bytes, with no padding or managed reference.
RGBA8 words use little significance order: red in bits 0–7, green 8–15, blue 16–23, alpha
24–31.

Vector geometry and images use `(index, generation)` resource handles. The CoreGraphics-era glyph
item may index the chunk's retained `TextLayout` side table. `DisplayGlyphRegistrar` is the
record-time extraction seam: when a registrar returns a handle, the same item stores its index and
generation instead, without re-recording any surrounding display data.

## Quad batches

`Canvas.quads` draws a list of `Quad` records, each a rounded rectangle with a packed RGBA8 color:
five `F32` fields and a `U32`, 24 bytes with no padding. The recorder copies the list into the
chunk side table's `quads` and adds one quads item whose geometry is the batch's bounds and whose
`data1` and `data2` give the start and count. The Metal renderer turns that range into a single
packet op and fills its instances in one loop, with the clip, scissor, and blend resolved once.
CoreGraphics replay draws each record as an outline. A `DisplayFrame` carries the records in its
`quads` table, and `draw-frame` re-records each batch under the mapped state.

Under a fill paint, a shape fill, or a transform that is not a translation, the recorder records
each quad as its own item instead, so both forms render identically.

## Chunks, groups, and opaque paint

A painting box has up to two chunks: pre contains background plus self; post contains border plus
scroll indicators. Empty recordings append neither a chunk nor an item. Groups preserve ordered
membership and carry clip/scroll properties. Their ink union is published onto the Box
`LayoutIndex` sidecar, alongside its layout bounds.

The recorder captures both packed supported items and raw CoreGraphics commands. If a hook uses a
path, oval, transform, or another non-item operation, its chunk is marked opaque and replay
interprets the captured commands. Opaque replay never calls `Box.paint`, `paint-self`, or any other
managed paint callback.

## Item culling

Chunk bounds come from per-state ink unions: a recording adds each item's ink to its state's
`local-ink`, or to the side table's `root-ink` for state 0, and `refresh-bounds` maps one union per
state through the state's matrix. A transform-only change refreshes bounds without touching items.

Before encoding, `expand-damage` grows damage that touches a backdrop to cover what the backdrop
samples, and damage that touches a filtered layer to the layer's outer bounds, until neither adds
more. `frame-metal` then clamps damage to the surface. A layer with filters encodes its members
over the group's outer bounds, so filter sampling still reaches past the damage. A chunk of `display-cull-minimum` or more items without
mask or blur layers builds a `DisplayCullIndex` on its second encode after a recording, when the
damage does not cover its bounds. The index keeps one grid for items under the content transform,
in content space, and one for the rest, so pan and zoom query it without rebuilding. Each frame
selects the items whose ink touches the damage and hands the renderer their indices in paint order;
when the grids estimate that half or more of the items are in view, the chunk draws everything.
Drawability is checked from per-state requirements computed with the index, so it never depends on
which items are visible.

Code that edits a recorded chunk's items in place must set its `cull-index` to null.

## Raster tiles

A chunk whose owner sets `caches-raster` can draw its content subtree from raster tiles instead of
encoding its items each frame.

**Eligibility.** `raster-view` accepts a chunk when:
- its content state's matrix is a uniform positive scale plus a translation;
- the states above the content state are plain clips or translations, and the groups above the
  chunk only translate;
- the items under the content state are contiguous in paint order;
- nothing under the content state reads beneath the chunk: no backdrop, no blend mode other than
  normal, and no blur.

Items before and after the content range draw directly around the tiles. Anything else draws
directly.

**Tiled or direct.** An eligible chunk draws tiled while either holds:
- its level lands exactly, meaning the scale is a power of two;
- its visible items cost at least `raster-tiled-cost`. Once tiled, it stays tiled until the cost
  falls below the lower of `raster-direct-cost` and `raster-tiled-cost`.

The cost is the cull index's estimate of visible items, or the raster range's item count when the
chunk has no index, times the chunk's mean item cost:
- **A path item** costs the segments it sends to the fill pipeline: its path's verbs once for a
  fill and once for a stroke, summed over a vector geometry's spans. A shadowed path doubles its
  segment cost for the exclusion and mask passes and adds a shadow weight (1,000 unblurred, or
  4,500 plus 100 per point of blur up to 64).
- **A shape shadow** costs 64.
- **Every other item** costs 1, as do quads, text and text bars.
- **The mean** is computed from the chunk's items the first time a decision needs it after a
  recording, and kept until `path-generation` changes.

Both thresholds are `DisplayScene` properties, 132,000 and 66,000 by default.

**Grids and keys.**
- **Octave level:** level ℓ = round(log2 scale) rasterizes 2^ℓ points per content unit. A cell
  is 508 device pixels of content, and its texture is 512 × 512 with a 2 px gutter of real
  content.
- **Settle level:** after `raster-settle-delay` without a scale change, and with no goal, the
  drawing grid becomes a grid at exactly the display scale. A settle grid whose visible tiles are
  already present starts at once.
- **Keys:** octave keys are (chunk, level, column, row), and settle keys carry the scale and a flag
  bit. Tiles are valid for the chunk's `path-generation`.

The scene has no clock. The host sets `frame-time` each frame. When `raster-settle-wait` is not
null, the host requests a frame that far ahead, and calls `take-raster-settle` when it arrives.
`Window` and `SurfaceWindow` do all three.

**Drawing.** Each visible cell draws from one source: its own tile, or else a cover displayed
within 2.83×.
- **Covers:** the parent's quarter, the four children, the octave tiles under a settle cell, or
  the previous settle level's tiles.
- **No cover:** if any visible cell lacks one, the chunk draws directly that frame.

`PacketOpRasterTile` draws a tile as an axis-aligned quad. It samples nearest, with placement
rounded to device pixels, when the tile displays at 1:1, and through the area sampler otherwise.

A paint's `paper` coordinate is in points. Inside a box's own painting under its
`content-transform`, it is measured from the device position of the content origin, rounded to a
whole device pixel, and scaled by 2^ℓ / z, where z is the content scale and ℓ = round(log2 z) is
its octave level. Grain therefore follows the content while panning and zooming: within an octave
it grows and shrinks with the content, up to 1.41× either way, and it is replaced when the zoom
crosses into the next octave. A tile frame applies the same rule to its own scale, so an octave
tile draws grain at its level's size and a settle tile draws what direct drawing does. Everything
else measures from the surface origin at screen size, including child boxes, which paint outside
their parent's content transform. The CoreGraphics fallback measures from its canvas.

**Wants and rendering.** Encoding lists the tiles it wants, in order:
1. the visible tiles, nearest the viewport center first;
2. the goal level's tiles over the viewport, when `Box.content-transform-goal` reports where an
   eased transform is heading and the goal would tile;
3. the strip a pan will sweep in the next 0.2 s;
4. while zooming with no goal, the next level.

`render-raster-tiles`, at the start of the next `frame-metal`, renders them into the staging
texture's slots. Each tile draws only the items its cull selection touches.
- **Item budget:** visible tiles stop at 40,000 items a frame, and the others at 16,000. The
  first tile always renders.
- **Text:** tile frames rasterize glyphs at the exact scale, leave glyph run motion state alone,
  and draw no stand-ins. A missing glyph rejects the packet.

**Damage and termination.** Frames keep coming while visible tiles fill:
- A cell drawn by a cover, or a chunk drawn directly while its visible tiles fill, adds tile
  damage, which keeps `has-pending-textures` true.
- A want that cannot progress adds none: a key marked failed, a want over the memory cap, or a
  chunk whose resources, index or tile commit failed that frame.
- The renderer publishes each packet of pyramid tiles it rejects for a missing glyph or a fill
  overflow, through `take-tile-rejection`. The scene keeps the strikes: a tile rejected while
  alone in its packet takes one, and three at one generation mark the key failed.
- A rejected packet of several tiles makes the next packet render one tile.

**Memory.** The tile budget is the pyramid cap and the sprite cap together. The pyramid cap is 192
MB, or three quarters of a thirty-second of the device's memory when that is less.
- **Level choice:** a chunk whose visible tiles at its level would exceed the cap renders one
  level coarser. It checks every frame and keeps the coarser level until the level or the
  surface changes.
- **Eviction:** first settle tiles, then other pyramid tiles, then sprites and CPU tiles. The
  tiles of every kind that the last window frame drew are never taken, even when they pass the
  budget: a visible tile that is evicted has to be rendered again the next frame, and evicts
  another. Each reservation also passes `tile-reserve` a frame and keeps the tiles reserved since
  then: goal wants keep what was reserved since the goal began, wants ahead of the view keep the
  last 120 frames' tiles, and visible wants keep the last 16 frames' tiles. Without that, two
  wanted tiles that do not fit together evict each other every frame, and a settle grid that takes
  several frames to fill evicts its own first tiles.
- **Low water:** once the tiles pass the budget, one sorted pass frees them in that order, oldest
  first, down to seven eighths of the budget. A full cache of many small sprites then does not
  scan every tile again for each new one.
- **Stats:** `Window.tile-bytes`, `pyramid-tile-bytes` and `pyramid-cap-bytes`.

`stdlib/gui/parity/raster-tile-parity.bx` checks tiles against direct drawing offscreen: 1:1 at
whole-pixel and fractional offsets, exact landing, between levels, settled, text in tile frames,
and paper grain.

## Sprites

A `DisplaySprite` is a recorded picture that the GPU keeps as a texture and that any number of
sprite items draw. Its key holds the sprite's serial and its scale step, a quarter octave apart, and
its texture is valid for the sprite's `version`.

**Pages.** Sprites of up to 512 pixels a side share 1024 × 1024 pages, each cut into square cells of
one size, so sprites side by side draw in one call and small ones waste no texture alignment. A page
is freed with its last sprite. Larger sprites have a texture each.

**What draws.** A sprite item draws its own step when that is rendered. Otherwise it draws the
nearest step of the same version, up to 12 steps away, and failing that the nearest step of an older
version. `DisplaySprite.is-awaited` is true while a visible sprite has nothing at all to draw, which
lets an owner keep its previous picture up until the new one is ready. To change a picture without a
gap, record it again into the same sprite.

`end` raises the version, which makes every rendered step stale. Pass it `keeps-rendered` to record
again and keep the version: the steps already rendered stay as they are and only the steps rendered
from then on show the new recording. That suits a picture drawn in more detail for larger steps, or
one whose frame alone moved, where the rendered steps are still right.

**Pacing.** `render-sprites`, at the start of `frame-metal`, renders what the frame wants in this
order:
1. visible sprites with nothing to draw, first those that cost under a thirty-second of the room,
   then the rest. They may take the most the budget can ever be, whatever the pace says, because
   a blank sprite is worse than a late frame;
2. visible sprites that a nearby step or older version stands in for, until the budget is spent;
3. sprites outside the surface that fit in half the budget, while total tiles are under three
   quarters of the tile budget and sprites are under three quarters of the sprite cap (matching the
   trim low-water mark so hidden sprites are not rendered, trimmed, and rendered again).

Costs are estimates, and many small sprites draw far fewer segments than their paths hold. When
the first packet drew under half of the most, a second packet in the same frame takes the blank
sprites that are still waiting. There is no third: each packet is a command buffer, and beginning a
fourth while three are in flight blocks until the GPU finishes one.

The budget is in fill segments (4,000 to 60,000) and aims at 5 ms of GPU time a frame. It follows
the fastest pace measured lately, in nanoseconds a segment, and not the average. The GPU interval of
a tile command buffer usually comes to about 5 ms whether it drew 2,000 segments or 40,000, so an
average says the budget just spent is all the GPU can do and walks it down to its least. The held
pace rises 2% a sample, so a GPU that really slows is followed, and the budget grows by at most
half a sample. After any failed command buffer or rejected tile packet, the budget drops to its
least and grows back as frames succeed.

A visible sprite whose cost exceeds the budget is split into 16-pixel-aligned horizontal bands
across frames into a pending texture, keeping any earlier version or nearby step on screen until the
final band completes and promotes it to rendered. Sprites with shadows, blur or mask layers,
backdrops, surface-relative `Paint` shaders, or fewer than 32 pixels of height cannot be split
safely and render whole as the sole sprite of a packet. What is left over adds damage to its own
area, so frames keep coming until all of it is drawn. A chunk whose sprites are all rendered is not
looked at again until its paths or the renderer's `tile-epoch` change.

**Trimming.** The sprite cap is 1 GB, or a sixteenth of the device's memory when that is less. Once
sprites pass it, those no frame has drawn for 120 frames are freed, oldest first, down to three
quarters of it. A frame with partial damage draws only the sprites inside the damage, so every
eighth pass `render-sprites` marks the tiles of the sprites on the surface as used; otherwise a
still scene beside a blinking caret would lose the sprites it is showing.

## GPU failures

A frame can fail after it is encoded: the GPU can run out of memory, time out, or be refused to an app
in the background. The window must always paint again afterwards.

- **Failed commands:** each command buffer's status is read when it completes. After an error the
  renderer marks that packet's tiles (and any pending sprite bands from that packet) as not
  rendered, drops the sprite budget to its least, resets incremental present tracking for failed
  window frames, drains in-flight command buffers before making a new command queue if the errors
  repeat or access was revoked, and asks the window for a full redraw. Only out-of-memory errors
  (`OutOfMemory`, `Memoryless`) and OS memory pressure shed unused tiles, images and piece memory;
  a GPU timeout leaves cached tiles and piece memory intact. The wait before recovery doubles from
  16 ms to about 1 s while errors go on.
- **No drawable:** the frame still renders into the retained target, and the window is asked for
  another frame to present it.
- **Rejected packets:** `Window` tries again with the same growing wait, and makes a new renderer
  after six failures in a row. It leaves Metal for the CoreGraphics surface only when the platform
  shows that surface in the window, which macOS does and iOS does not.
- **Piece memory:** the fill pipeline's piece buffer follows what recent frames needed, within a
  share of the device's memory, and shrinks after a spike. On overflow, tiles whose pieces fit and
  interior backdrop tiles still draw (neither fill batches nor coverage-clipped instances are
  blanked). If the buffer can still grow, the renderer asks for a redraw and rejects overflowed
  tiles to retry at the larger size; at the memory limit, the frame draws what fits and sprites
  accept what fit without asking for another.
- **Stats:** `failed-commands` and `missed-presents` on `MetalOffscreenRenderer`.

## Frame times

After each committed frame, `Window.last-frame-times` holds a `FrameTimes` with the main-thread
time the frame spent in each phase:

| Part | Covers |
| --- | --- |
| `input` | event handling since the previous frame, plus resampled scroll dispatch |
| `tick` | the window clock, the animations it steps, and the `(on tick frames)` loops they run |
| `update` | the markup checkpoint, focus, and settling for paint |
| `layout` | `layout`, or popup placement alone |
| `record` | `maintain` |
| `encode` | `frame-metal` or `frame`; `walk` and `native` are the renderer's packet walk and its native expand and encode within it |
| `commit` | handing the frame to the window |

`total` runs from the start of the frame to its end and adds the input handled before it, so it is
at least the sum of the parts; popups, geometry sync, and the opening frame's layout show only in
it. `frame` is the Metal frame id, or -1 when the frame did not go through Metal.

`FrameTicks` sends each tick with `AsyncOnDemandChannel.deliver`, so a loop on `frames` runs
inside the tick part, before update, under the instant motion cause, and what it changes draws in
the same frame. A loop that waits stalls the frame.

`metal-frame-input-latency-nanos` gives the time from the first pointer or touch event that left
work for a frame to that frame's presentation; key and text events carry no timestamp, so they do
not count. It returns -1 when no such input came or the frame has not presented yet, and may return
-1 for a frame more than 16 frames old. Presentation trails the commit by several frames, so ask
about a frame some frames back.
