# Procedural Plant Geometry (`graphics3d`)

Import `/graphics3d` (or `/graphics3d/plants`) for deterministic, parameterized procedural plant
meshes in Z-up, right-handed coordinates using `/units` (`Meters`) and `/math` (`Degrees`).

## Vertex Color Column And `MeshLevels`

`MeshVertex` carries a fourth per-vertex column `color: Vec4` in linear RGBA alongside `position`,
`normal`, and `uv`. `MeshBuilder.add-vertex` and `add-point` default `color` to `(1, 1, 1, 1)` so
existing primitives remain neutral when multiplied against material `base-color`.
`with-smooth-normals` and `with-flat-normals` preserve vertex colors.

`Mesh.checksum` hashes vertex counts, index counts, canonical F32 bit patterns of all four vertex
columns, and index values into a deterministic `U64`.

`MeshLevels` is a `Closable` 3-mesh container holding `lod0`, `lod1`, and `lod2` with `.level(index)`
for indexed access.

## Generators

Species are parameter sets on three growth-form value types. Every generator exposes
`.mesh(seed, lod, arena)` and `.levels(seed, arena)` returning `MeshLevels`, plus static
`.max-triangles(lod)`:

```text
(call (. (call GrassTuft (:blades 88) (:height 0.52meters) (:curvature 62°)) levels) 22)
(call (. (call RosettePlant (:leaves 14) (:leaf-length 0.55meters) (:droop 40°)) levels) 7)
(call (. (call BranchingPlant (:height 2.05meters) (:depth 3) (:branch-angle 40°) (:taper 0.66) (:leaf-density 1.35)) levels) 202)
```

- `GrassTuft`: low-discrepancy Vogel/Van der Corput tuft of tapered, arching, twisting blades with
  height/width/color variation. Bulk blade vertex math widens in `for-all` over SoA `Table` storage.
- `RosettePlant`: phyllotaxis-arranged (default golden angle `137.507764°`) leaves radiating from a
  crown with whorl elevation progression, petiole-to-blade contour, droop, transverse curl/cupping,
  and optional margin ruffle. Bulk vertex geometry and smooth normal offsets widen in `for-all`.
- `BranchingPlant`: recursive multi-level tapered branch skeleton with root flare, parallel-transport
  frames, phototropism (positive ascending or negative weeping on outer twigs), and foliage sprays.
  Bulk double-sided V-cupped leaf geometry widens in `for-all`.

All foliage blades and leaves are emitted double-sided with opposite normals and a 0.4 mm half-thickness
offset so undersides shade accurately and render cleanly under back-face culling without coplanar
overlap. Same seed produces identical `.checksum` across runs; LOD levels share deterministic per-element
sub-seeds for spatial coherence.

## Triangle Budgets

Generators strictly enforce per-LOD triangle budgets even under extreme parameters, scaling segment
density and subsampling evenly while widening kept blades/leaves to preserve silhouette density:

| Generator | LOD0 Max Triangles | LOD1 Max Triangles | LOD2 Max Triangles |
| --- | ---: | ---: | ---: |
| `GrassTuft` | 2,500 | 500 | 64 |
| `RosettePlant` | 3,000 | 500 | 64 |
| `BranchingPlant` | 4,000 | 700 | 72 |

Budget constants are exported from `/graphics3d/plants`:
`grass-tuft-lod{0,1,2}-max-triangles`, `rosette-plant-lod{0,1,2}-max-triangles`, and
`branching-plant-lod{0,1,2}-max-triangles`.

## Verification And Specimen Sheet

- `brix/stdlib/graphics3d/tests/plants.bx` checks per-vertex color columns, `MeshLevels`, deterministic
  checksums, strict triangle budgets (including extreme parameters), monotonic LOD reduction, finite
  attributes, unit normals, outward winding, non-degenerate triangles, and Z-up grounding.
- `brix/examples/graphics3d/plant-specimen-sheet.bx` renders a headless 4-row contact sheet (four
  parameter variants per growth form plus a side-by-side LOD0/LOD1/LOD2 row) using `ForwardRenderer`
  and writes a PNG to the path passed on the command line (default
  `.tmp/plant-specimen-sheet/specimen-sheet.png`).

## Gardens, Sky And Frame Timings

`brix/examples/graphics3d/garden.bx` plants about 200,000 instances as a composed garden: a striped
lawn, tiered borders, a planted island, a hedge, a wildflower meadow, specimen trees and a woodland
ring. Species are rows of a `PlantSpecies` preset table (`garden-scene.bx`) naming a growth form, a
site, a spacing, a scale range and a tint variation, so the plants stay data and the scene markup
only groups them into `SceneGroup`s whose `SurfaceStyle` rules set foliage shading per layer.

- `Terrain.to-mesh(arena, palette, colors)` takes an optional `Array'Vec3` of linear vertex colors,
  one per heightfield sample, which overrides the palette. The garden paints lawn stripes, paths
  and mulch this way.
- `Scene.sky` takes a `Sky` (`zenith-color`, `horizon-color`, `haze-density`, `haze-start`,
  `sun-glow`). With a sky the renderer draws a gradient behind the scene, with a glow around the
  sun, and fades geometry beyond `haze-start` into the horizon color.
- `ForwardRenderer.last-timings` and `Graphics3DView.last-timings` are `FrameTimings`: `settle-ns`,
  `cull-ns` (classify and gather), `shadow-cull-ns` (the same for every shadow cascade),
  `encode-ns`, `gpu-ns` (GPU time of the whole frame), `shadow-gpu-ns` (the shadow passes' share
  of it), `scene-gpu-ns` (the rest), `frame-ns`, and `cpu-ns` for settle, both culls and encode.
- The `graphics3d/garden-frame` benchmark renders 64 orbiting 4x MSAA frames of a 200K-plant scene,
  and `brix/stdlib/graphics3d/tests/sky-and-timings.bx` checks vertex colors, the sky and timings.
- The `graphics3d/garden-scale` benchmark tiles the garden example ten times over one terrain,
  about 2M plants in one `Instances` node per species, and renders 32 hero and eye-level orbit
  frames at 1600x900 with 4x MSAA and sun shadows, where per-instance culling and far LOD2
  geometry dominate the frame.

## Sun Shadows

`Scene.shadows` takes a `SunShadows`, on by default; set it to `null` to turn shadows off. The
directional light casts cascaded shadow maps: each cascade renders the scene's depth from the sun
through the same instanced draw path, wind and culling as the main pass, and the lit shader blends
between cascades and fades the last one out toward `distance`.

- `SunShadows` holds `cascades` (1 to 4, default 3), `resolution` (texels per side, default 2048),
  `distance` (how far from the camera shadows reach, default 60 m), `split-blend` (0 spaces the
  cascades evenly, 1 geometrically), `softness` (filter width; penumbras also widen with distance
  from the caster), `strength`, `bias` and `fade` (the fraction of `distance` over which shadows
  fade out). The garden uses 4 cascades over 100 m.
- Each cascade is a sphere around its slice of the view frustum, so its size does not change as
  the camera turns, and its center snaps to whole shadow texels, so edges do not shimmer as the
  camera moves. `shadow-cascade-splits` and `fit-shadow-cascades` expose the math.
- The `casts-shadows` style prop (default `true`) keeps a node or `SceneGroup` out of the shadow
  passes while it still receives shadows.
- Shadow culling classifies every cascade in one pass over the instance rows: it projects each
  row into light space once (cached while the instances and the sun stay put),
  `classify-cascade-instances` packs a 2-bit LOD or culled code per cascade into one byte per row,
  and `gather-cascade-instances` fills every cascade's LOD lists in one sweep. A cascade's
  `CascadeCullBounds` drops instances whose bounding radius is under 1.5 of its texels and raises
  their LOD as texels coarsen. `ForwardRenderer` reports `last-shadow-cascades`,
  `last-shadow-draw-calls` and `last-shadow-instance-count`.
- Shaders build in two variants, with and without shadows, so the shadows-off output matches a
  build without shadow code bit for bit. The shadowed variant computes positions and wind in
  safe math, so the main and shadow passes place vertices identically.
- `brix/stdlib/graphics3d/tests/sun-shadows.bx` checks the split math, texel snapping, a shadowed
  pixel against a lit one, and the one-pass cascade classify against per-cascade frustum culling.
