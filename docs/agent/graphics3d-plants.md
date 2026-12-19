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
