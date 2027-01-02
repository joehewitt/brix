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

## Plant Kit (`PlantProfile` And `PlantModel`)

Species are plain, hashable data (`PlantProfile`) with no callbacks, using `/units` distances
(`Meters`, accepting `cm`, `ft`, etc.), `/math` angles (`Degrees`), botanical glossary enums, and
seed-sampled trait ranges (`DistanceRange`, `AngleRange`, `ScalarRange`). Grow a `PlantModel` and
pass it directly to `Instances.mesh` (or `Instances.plant`):

```text
(call (. PlantModel grow) (call (. PlantProfile grass-tuft) (:blades 88) (:height 0.52meters) (:curvature 62°)) 22u64 0 arena)
(call (. PlantModel grow) (call (. PlantProfile rosette) (:leaves 14) (:leaf-length 0.55meters) (:droop 40°)) 7u64 0 arena)
(call (. PlantModel grow) (call (. PlantProfile grass-tuft) (:blades 88) (:height 0.52meters) (:curvature 62°)) 22u64 0 arena)
(call (. PlantModel grow) (call (. PlantProfile rosette) (:leaves 14) (:leaf-length 0.55meters) (:droop 40°)) 7u64 0 arena)
(call (. PlantModel grow) (call (. PlantProfile branching) (:height 2.05meters) (:trunk-diameter 0.11meters) (:architecture (. ArchitectureModel rauh)) (:branch-angle 40°) (:leaf-density 1.35)) 202u64 0 arena)
```

The kit is split across these modules re-exported from `/graphics3d/plants` and `/graphics3d`:

- `plant-profile.bx`: `PlantProfile` blocks (`PlantSize`, `TrunkProfile`, `BarkProfile`,
  `ShootProfile`, `GrowthProfile`, `CrownProfile`, `FrondProfile`, `LeafForm`, `LeafPosture`,
  `LeafAppearance`, `PlantPhenology`, `FlowerProfile`, `FruitProfile`, `PlantQuality`), seed-sampled
  ranges (`DistanceRange`, `AngleRange`, `ScalarRange`, `CountRange`), botanical glossary enums
  (`GrowthHabit`, `ArchitectureModel`, `TerminalBudFate`, `LateralOrientation`, `StemHabit`,
  `BarkRecipe`, `BranchingArchitecture`, `GrowthRhythm`, `BranchingGradient`, `FrondForm`,
  `FrondFold`, `LeafletArrangement`, `Phyllotaxis`, `CrownShape`, `LeafComposition`, `LeafShape`,
  `LeafTip`, `LeafBase`, `LeafMargin`, `LeafLobing`, `VenationClass`, `FoliageHabit`,
  `InflorescenceType`, `FlowerCarriage`, `OrganPosition`, `FruitShape`, `LeafHabitOptics`) with
  human-readable `.title` getters and numeric mappings, `validate` (`PlantProfileError`), `resolved`
  returning `ResolvedPlantProfile` (`profile`, `provenance`, `hash`) with typed
  `PlantProfileProvenance` (`FieldSource`: `.supplied`, `.architecture-default`, `.habit-default`,
  `.crown-default`, `.derived`), stable `hash`, `leaf-optics`, nine generic presets (`grass-tuft`,
  `rosette`, `branching`, `decussate-shrub`, `tiered-conifer`, `distichous-plant`,
  `pinnate-compound`, `unbranched-crown`, `weeping-tree`), and six reference species profiles
  (`plinia-cauliflora`, `cocos-nucifera`, `bismarckia-nobilis`, `mangifera-indica`,
  `musa-acuminata`, `plumeria-rubra`).
  - **`ArchitectureModel` (Hallé–Oldeman switches and monocot routing):** `rauh`, `scarrone`,
    `massart`, `roux`, `aubreville`, `troll`, `leeuwenberg`, `champagnat` (woody branching trees
    and shrubs), plus `corner` and `tomlinson` (routing via `.is-monocot` to the monocot / palm /
    rosulate path). Each model defines five discrete botanical switches: `terminal-bud-fate`
    (`indeterminate`, `determinate-lateral`, `determinate`), `rhythm` (`rhythmic`, `continuous`),
    `lateral-orientation` (`orthotropic`, `plagiotropic`), `lateral-position` (`basitonic`,
    `mesotonic`, `acrotonic`), and `basal-reiteration` (`Bool`), along with defaults for apical
    dominance `λ`, shedding threshold, tropism, pipe exponent `n` (validated in `[2.0, 2.5]`),
    fork height fraction, insertion angle, and twig radius threshold.
  - **Size:** `PlantSize` holds `height`, `spread`, `growth-rate`, `lifespan-years`, and
    `height-per-spread` (`(? ScalarRange)`, `0.1..4`). When `height-per-spread` and `spread` are
    both set, woody growth samples the spread and takes the height as that spread times a sampled
    ratio, clamped to `height`, so tall and wide stay tied for each seed. The mango preset uses
    `0.74..0.96`, so an open-grown mango is about as wide as it is tall or wider.
  - **Blocks and acaulescent plants:** `TrunkProfile` carries `woody`, `stem-habit` (`solitary`,
    `multi-stemmed`, `clustering`, `acaulescent`), `stem-count` (`CountRange`), `diameter`,
    `basal-flare`, `fluting`, `fork-height`, and `lean`. Setting `stem-habit` to `.acaulescent` or
    `stem-count` to `CountRange.fixed(0)` requests an acaulescent plant. On a palm, `fork-height`
    is the clear trunk below the crownshaft and `0m` is a palm without a trunk; the height of the
    whole plant follows from the trunk, crownshaft, and leaves. Without a `fork-height`, a palm's
    trunk is `size.height` less `palm-crown-rise`. An acaulescent palm grows through the palm
    generator, its fronds rising from the ground. `BarkProfile` holds `recipe` (`BarkRecipe`,
    including `exfoliating-mottled`, `furrowed`, `fissured`, `peeling`, `ringed`, `lenticellate`,
    `sheathed`), `primary-color`, `secondary-color`, `accent-color`, `twig-color`, and `age-blend`. `ShootProfile` holds
    `internode-length`, `phyllotaxis`, `twig-radius-threshold`, and `insertion-angle`.
    `GrowthProfile` holds `cycles`, `stop-height`, `apical-dominance`, `shedding-threshold`,
    `tropism`, `wood-density`, `flexibility`, `pipe-exponent`, `petiole-flexibility`,
    `twig-orders` (`(? Size)`, `0..6`), and `twig-spacing` (`(? Meters)`, `0.02..4 m`).
    `grows-twigs` is true when `twig-orders` is above zero, or when it is unset and `twig-spacing`
    is set; `0` turns fine twigs off.
    `FrondProfile` (optional, filled automatically for monocots and acaulescent plants) holds
    `form` (`pinnate`, `palmate`, `costapalmate`, `bipinnate`, `strap`, `banana-oblong`), `fold`
    (`induplicate`, `reduplicate`), `leaflet-arrangement` (`regular`, `grouped`), `frond-count`,
    `leaflet-pairs`, `petiole-length`, `rachis-length`, `blade-length`, `fused-fraction`,
    `declination`, `rachis-arch`, `rachis-twist`, `crownshaft`, `crownshaft-length`,
    `persistent-leaf-bases`, `has-hastula`, `blade-tearing`, and `sheath-remains` (`0` to `1`: how
    much dry leaf sheath a young crownshaft palm keeps wrapped around its base; unset leaves two
    small torn leaf bases at the foot at most, and none on stems under 4 cm thick), and `feather`.
    A `FeatherTrim` in `feather` dresses a feather palm. `tip-width` (`0` pointed to `1` blunt and
    slanted) shapes leaflet ends on any feather palm. The rest needs a trunk without a crownshaft:
    `old-bases` is the length of trunk below the crown that keeps cut leaf bases, each `base-stub`
    long and leaning out by `base-lean`; `fiber` is the length of trunk below the crown wrapped in
    leaf-sheath fiber; `spines` is the spine length; `cover-color` colors the fiber and spines; and
    `dead-fronds` counts the dry fronds hanging against the trunk. `petiole-spines` is the length of
    the spines along the back of each leaf stalk, on any feather palm.
    A `PaddleBlade` in `paddle` draws each leaf of a palm as one undivided, forked or lobed blade.
  - **Leaf extensions:** `LeafPosture` adds `cupping`, `margin-waviness`, and
    `margin-wave-frequency`; `LeafForm` adds `lobe-count` and `lobe-depth`; `VenationClass` adds
    `intramarginal` (`has-intramarginal-vein`, characteristic of Myrtaceae and Apocynaceae);
    `LeafAppearance` adds `flush-color` and `midrib-color`, plus the inks and pattern picture
    described in "Leaf Inks And Pattern Pictures" below.
  - **LAI-driven crown foliage and scale-aware budgets:** `CrownProfile.target-lai` (`(? F64)`,
    default `null`) defaults from `GrowthHabit.default-target-lai(crown.shape)` (roughly 3.3–4.6
    for broadleaf trees, 5.0 for conifers, 3.5 for shrubs). When `LeafForm.blade-count` is unset on
    a woody plant, `resolved` derives whole-leaf count from the projected crown footprint, effective
    LAI (`target-lai * crown.density`), and single-leaf area (`LeafShape.area-fill-factor`), and
    `PlantQuality`'s optional `lod0/1/2-max-triangles` and `prefix-scale-cap` scale automatically
    for dense crowns while honoring any explicit values supplied by the caller.
  - **Ceiling:** `PlantQuality.ceiling` (`(? PlantCeiling)`, default `null`) caps the near and middle
    budgets of every candidate a plan resolves, after a species module has chosen its own, for
    devices short of memory. With `shares-near-wood`, the finished model's `wood-lod0` and `wood-lod1`
    are one mesh, stored once and uploaded once. This is a promise about the finished model: some
    generators still build near wood in the generation arena, then replace it with the middle mesh.
  - **Viewing allowance:** `PlantQuality.allowance` (`PlantAllowance.garden`, `.specimen` or
    `.tuft`, default `garden`) says how the plant is viewed. Garden budgets are unchanged. A woody,
    non-monocot `specimen` with no explicit `lod0/1/2-max-triangles` gets budgets sized to its
    grown leaf count (LOD0 `40000 + 27·leaves`, LOD1 `8000 + 5·leaves`, LOD2 `480 + 0.45·leaves`,
    clamped), so a single plant viewed up close draws every leaf at true size and keeps its crown
    outline and density across detail levels. `PlantProfile.grows-fine-twigs` is true only when
    `growth.grows-twigs` holds and the allowance is `specimen`. `tuft` is for groundcover drifts;
    see "Tufts For Drifts" below.
  - **Compound whole-leaf length:** `LeafForm.blade-length` (`(? DistanceRange)`, default `null`)
    and `LeafForm.whole-leaf-length` (`(? DistanceRange)`, default `null`) allow compound-leaf
    callers to pass the whole-leaf / rachis-plus-blade length directly; `resolved` derives leaflet
    `blade-length` using `LeafComposition.leaflet-length-divisor` and `petiole-length` (marking
    `provenance.blade-length == .derived`) while using `whole-leaf-length` to size emitted rachises.
  - **Glossary geometry vs hints:** `CrownShape.tiered` shapes rhythmic horizontal whorled tiers;
    `LeafShape.oblanceolate`, `reniform`, `falcate`, and `peltate`, `LeafTip.cuspidate`,
    `LeafBase.oblique` and `sagittate`, and `LeafMargin.serrulate`, `doubly-serrate`, and `sinuate`
    all alter leaf outline or 3D organ geometry; `BarkRecipe` supplies bark colors, roughness, and
    age blend. `FlowerProfile` shapes flower heads on cane shoots, petiolate crowns, tank rosettes
    and soft herbs only (see `plant-heads.bx` and `plant-blooms.bx` below); on every other plant it is a stored botanical
    trait hint, as `FruitProfile` is everywhere, because those organ meshes are not yet generated.
  - **Botanical sources for the schema and six reference species:**
    - Hallé, F., Oldeman, R. A. A., & Tomlinson, P. B. (1978). *Tropical Trees and Forests: An
      Architectural Analysis*. Springer-Verlag (architectural models: Rauh, Scarrone, Massart,
      Roux, Aubréville, Troll, Leeuwenberg, Champagnat, Corner, Tomlinson).
    - Palubicki, W., Horel, K., Longay, S., Runions, A., Lane, B., Měch, R., & Prusinkiewicz, P.
      (2009). Self-organizing tree models for image synthesis. *ACM Transactions on Graphics*,
      28(3), Article 58, 1–10 (self-organising shadow propagation, Borchert–Honda vigour allocation
      with apical dominance `λ`, shedding threshold, tropism, pipe exponent).
    - Borchert, R., & Honda, H. (1984). Control of development in the bifurcating branch system of
      *Tabebuia rosea*: a computer simulation. *Botanical Gazette*, 145(2), 184–195 (basipetal
      light flux summation and acropetal vigour allocation).
    - Shinozaki, K., Yoda, K., Hozumi, K., & Kira, T. (1964). A quantitative analysis of plant
      form — the pipe model theory. I. Basic analyses & II. Further evidence of the theory and its
      application in forest ecology. *Japanese Journal of Ecology*, 14(3), 97–105 & 14(4),
      133–139 (bottom-up pipe-model radius accumulation).
    - Dransfield, J., Uhl, N. W., Asmussen, C. B., Baker, W. J., Harley, M. M., & Lewis, C. E.
      (2008). *Genera Palmarum: The Evolution and Classification of Palms*. Kew Publishing
      (induplicate vs reduplicate folding, costapalmate hastula, crownshafts, persistent leaf
      bases).
    - Kissling, W. D., Balslev, H., Baker, W. J., Dransfield, J., Göldel, B., Lim, J. Y.,
      Onstein, R. E., & Svenning, J.-C. (2019). PalmTraits 1.0, a species-level functional trait
      database of palms worldwide. *Scientific Data*, 6, 178.
    - Ellis, B., Daly, D. C., Hickey, L. J., Johnson, K. R., Mitchell, J. D., Wilf, P., &
      Wing, S. L. (2009). *Manual of Leaf Architecture*. Cornell University Press / New York
      Botanical Garden (leaf shape, apex, base, margin, lobing, and intramarginal venation).
    - Reference species trait values (`plinia-cauliflora`: multi-stemmed Myrtaceae with fluted
      exfoliating-mottled bark, opposite decussate 3–7 cm lanceolate intramarginal-veined leaves,
      cauliflorous fascicles and berries; `cocos-nucifera`: Corner model, leaning ringed trunk
      14–22 m, 25–35 reduplicate pinnate fronds 4.5–6 m with 95–115 leaflet pairs;
      `bismarckia-nobilis`: Corner model, glaucous costapalmate induplicate fan fronds 2.4–3.1 m
      with 2.0–2.8 m petioles and persistent split bases; `mangifera-indica`: Scarrone model,
      fissured trunk, spiral 15–30 cm undulate lanceolate leaves with bronze-red flush;
      `musa-acuminata`: Tomlinson clustering pseudostems 3–5 m, 8–15 banana-oblong blades
      1.6–2.5 m with wind tearing; `plumeria-rubra`: Leeuwenberg rhythmic dichotomous/trichotomous
      branching, thick smooth grey stems, spiral 18–34 cm obovate leaves with intramarginal
      venation) follow *Genera Palmarum*, PalmTraits 1.0, PROTA4U, Missouri Botanical Garden,
      NTBG, World Agroforestry, and UF/IFAS Extension species monographs.
- `plant-growth.bx`: deterministic self-organising woody growth simulation (`grow-woody-tree`,
  `WoodyGrowthResult`, `GrownNode`, `TwigNode`, `GrownWindGroup`, `GrownLeafSite`,
  `clear-plant-growth-cache`, `plant-growth-cache-count`) following Palubicki et al. (2009) and
  Hallé–Oldeman architectural models (`rauh`, `scarrone`, `massart`, `roux`, `aubreville`, `troll`,
  `leeuwenberg`, `champagnat`). Each growth cycle deposits canopy occupancy into a voxel shadow
  grid, propagates shade top-down, sums live-bud light basipetally, allocates vigour acropetally
  via Borchert–Honda with `apical-dominance` `λ` and lateral-position weights, steers growing
  metamers by light gradients and tropism, spawns architectural buds (including multi-stem low
  forks, equal 2–3-way Leeuwenberg forks, and Champagnat basal reiteration), and sheds shaded
  interior twigs (`order >= 2`). Post-passes compute exact bottom-up pipe-model radii
  (`r^n = Σ r_i^n` using `growth.pipe-exponent`), cantilever gravity sag from `wood-density` and
  `flexibility`, real cycle-prefix `age-stage` snapshots (`0..3`), phyllotactic leaf attachment
  sites with voxel-grid light exposure, and retained `TwigNode`s (`frame`, `length`, `radius`,
  `age`, `light-exposure`, `wind-group`) for shoot organs. Results are cached thread-safely on
  `(profile-hash, seed, age-stage, organ-area)`.
  When `PlantProfile.grows-fine-twigs` holds, the simulation grows a coarser scaffold sized so the
  crown shell (an ellipsoid, `0.75·4π` times the Knud Thomsen mean) ends in about
  `area / twig-spacing²` terminal twigs after `twig-orders - 1` generations of fine wood. The
  crown envelope is a superellipse dome (exponent 2.2) over straight sides in the lowest quarter
  of the crown. Scaffold units kink at each start and fork into near-equal relays, low limbs
  spread flat to carry the skirt, limbs stop when they would ride outward above the dome, and no
  scaffold segment descends steeper than about 27°. Crown density does not change the
  simulation; it scales only the shoot seats on a fixed structure, so a denser crown never sheds
  twigs. Fine twigs sprout from scaffold tips and from outer-shell scaffold nodes; 96 equal-area
  shell bins share the tip target so every part of the crown surface fills evenly, and light
  sharpens the share inside a bin. A coverage map of the crown side (azimuth by height) lets
  twigs beside an empty patch grow longer, branch more and lean into it. Foliage masses about a
  sixth of the crown wide, centred on outer scaffold tips, pull more twigs and push the envelope
  out, leaving shaded creases between them. Lower twigs droop outward to a skirt whose floor
  undulates around the crown, and twigs that would hang steeply are shortened. Each terminal
  twig carries up to ten shoot seats (a twig plus its leaf whorl) weighted by light, outer-shell
  position and mass, with the seat count set by `target-lai · crown.density` over the crown
  footprint. Twigs and seats keep their scaffold branch's wind group, so a branch cluster can be
  gathered by wind group.
- `plant-monocot.bx` fan palms: `FrondProfile.fan` is a `FanBlade`, and `blade-length` is the
  measure across the blade, not from the stalk to a tip. `span` is the angle the blade fills around
  the stalk, `leaflet-pairs` counts its segments, `folds` is the pleats in each, and
  `fused-fraction` is how far out they stay joined (`0.90` or more draws one undivided blade).
  Past the join a segment is widest at `widest`, fills `fill` of its share there, and ends
  `tip-width` wide. `cup` raises the sides of the blade, `tilt` bends it down from the stalk on the
  youngest to the oldest leaf, and the leaf posture's `droop` bends the segment tips.
  `dead-leaves` hang against the trunk, over the share of it that `skirt` gives, and `is-fibrous`
  wraps the trunk in hair. Every leaf stays at every detail level, and the farthest level keeps at
  least three quarters of each blade's area.
  Without a `fan`, an undivided blade opens in front of its stalk and other blades go around it.
- `plant-paddle.bx` palms with whole leaves: `FrondProfile.paddle` is a `PaddleBlade`, used by a
  palm of any `form`. The blade is `rachis-length` long, or `blade-length` on a fan form, measured
  from the stalk to the tips, and `breadth` of that wide at `widest`. `base-curve`, `tip-curve` and
  `shoulder` shape its edges, `tip-width` is the width left at the tip, and `notch` is the depth of
  the fork. `veins` counts the pleats on each side; those in the first `wedge` of the edge start at
  the stalk and the rest leave the midrib in turn. `lobes` cuts each side into broad segments,
  `lobe-depth` toward the midrib and `lobe-gap` apart, with `end-lobe` of the edge kept for the last
  one. `tooth` notches the edge between pleats, and `splits` tears older blades along their pleats.
  `cup` raises the two halves and `sag` lowers them with age. `litter` fills the crown with fallen
  leaves, and `dead-leaves` hang against the trunk. Every leaf stays at every detail level, and
  farther levels draw it with fewer triangles over the same area. A young palm has fewer lobes,
  veins and splits.
- `plant-monocot.bx` palms: a young palm is not a small adult. `PalmMaturity` (`trunk`, `girth`,
  `leaf-length`, `leaf-count`, each a share of the mature size) reshapes a profile with
  `PalmMaturity.shape`, so a young palm has a few short leaves on a full-width base and gains its
  trunk last. The generator uses `PalmMaturity.at-stage` for `age-stage` 1 to 3. For finer ages,
  shape a profile that has a `fork-height` yourself and grow it at `age-stage` 0. `frond-count`
  counts open fronds; a crownshaft palm adds its spear to them. Leaflets hang lower on older
  fronds, by the posture's `droop`. Feather palms set `fill-leaf-budgets` on their parts, which
  spends the whole `lod2` triangle budget on leaflets and keeps at least half of them at `lod1`
  where its budget allows, so a crown stays full at a distance.
  On a feather palm without a crownshaft (`plant-feather.bx`), fronds attach along a stretch of
  upper trunk set by `feather-crown-zone`, and leaflets widen where the leaflet limit draws fewer
  than the palm has. A `bipinnate` frond gets fishtail pinnae. Leaflets go to
  `add-raw-attachment-layer` with `in-sequence`, which keeps their order along each frond, so the
  prefix kept at a distance samples every frond evenly.
- `plant-organs.bx`: unified leaf/blade outline evaluator (`evaluate-leaf-outline`) and
  `OrganMeshLevels` builder emitting single-sheet organ meshes at 3 detail levels (`lod0`, `lod1`,
  `lod2`) with cupping, margin waviness, `+Z` outward winding, and `for-all` normal/bounds
  finalization.
- `plant-blade.bx` (provisional API, with internal `plant-blade-cdt.bx`): general leaf blade
  mesher turning arbitrary 2D outlines in real metres (`BladeOutline`: CCW `outer` loop, any number
  of CW `holes`, stalk `attachment` on the boundary or inside the blade for peltate leaves, an
  optional `ribs` tree of `BladeRib` (`midrib`, `basal`, `lateral` with parent index), and optional
  `BladeLandmarks` for `tip` and `lobe-tips`) into `OrganMeshLevels` via `mesh-leaf-blade` (or
  `BladeOutline.to-organ-mesh-levels`).
  - **Validation (`BladeOutline.validate`, `BladeOutlineError`):** rejects non-finite coordinates,
    absurd spans (`< 1 mm` or `> 25 m`) or degenerate area, repeated points, wrong winding (outer
    must be CCW, holes CW), self-crossing loops or ribs, holes outside or touching/overlapping the
    outer loop or other holes, invalid attachment/landmarks/rib parent cycles, and invalid shape or
    budget parameters, naming the offending field and problem.
  - **Trace cleanup (`BladeOutline.simplified`, `BladeOutline.resampled`):** simplifies dense
    outlines and rib polylines to a stated `Millimeters` error while preserving pinned landmarks,
    winding, and non-crossing topology, or resamples loops and ribs to a target `Millimeters`
    spacing while preserving sharp corners.
  - **Constrained meshing and LODs (`BladeMeshBudget`):** planarizes the boundary, holes, and rib
    tree (synthesizing a midrib from attachment to tip when `ribs` is empty) and builds a 2D
    Constrained Delaunay Triangulation with interior quality refinement so rib creases land on mesh
    edges and asymmetric outlines are never mirrored. `lod0` (default budget 500 tris) keeps all
    slits and holes as real geometry; `lod1` (default budget 120 tris) keeps deep slits and the
    largest holes; `lod2` (default budget 6 tris) emits a 2–6 triangle outer-envelope or radial-fan
    silhouette. `lod1` and `lod2` uniformly scale around the `(0, 0, 0)` stalk attachment to
    preserve `lod0.area`.
  - **Measurable 3D shaping (`BladeShape`, `blade-midrib-arc`):** shapes vertices using physical
    `Meters` and `Degrees` inputs only — an arc-length-parameterized 3D `midrib-curve` (`(list
    Point3)`), `fold-angle` along primary ribs, `lateral-fold-angle` along primary laterals,
    circular-arc `cupping` (radial around interior attachment for peltate leaves, transverse across
    the midrib otherwise), and `margin-wave-amplitude` / `margin-wave-wavelength` in metres with
    exponential inward decay `λ / (2π)`.
  - **Stable blade coordinates `(u, v)`:** `v` normalizes blade-local `y` across `[min-y, max-y]`
    along the attachment-to-tip axis, and `u` normalizes signed offset from the midrib centerline
    against the left and right horizontal spans of the outer loop's 2D convex hull (`0.5` on the
    midrib, `0.0` at the left outer hull, `1.0` at the right outer hull). Because the convex hull
    bridges slits and ignores interior holes, vertices on lobes, slit margins, and hole rims keep
    identical `(u, v)` coordinates across hole/slit variations and across all three LODs.
- `plant-heads.bx`: the flower heads that cane shoots, petiolate crowns and tank rosettes share.
  Soft herbs draw theirs with `plant-blooms.bx`, which uses the bract heads and blossoms from here.
  `resolve-flower-head` turns a `FlowerProfile` into a `FlowerHeadSpec`, and a `FlowerHeadMount`
  over a plant's three wood levels draws it at the end of a stem at every level.
  - **Kinds:** `inflorescence` picks the shape, and types missing here draw nothing:

    | `InflorescenceType` | Head |
    | --- | --- |
    | `bract-cone`, `capitulum` | Overlapping bract cone or torch |
    | `bract-rachis` | Zig-zag rachis of boat-shaped bracts, in two ranks or a spiral |
    | `bract-star` | Upright star of long bracts that open wider toward the bottom |
    | `spadix` | Upright spadix in front of one curved spathe |
    | `plume`, `spike`, `raceme`, `panicle`, `cyme` | Plume of petals |
    | `solitary` | One open blossom: a ring of petals around an eye |
    | `glomerule` | Round button of tightly packed florets |
    | `bract-wand` | Long arching stem with whorls of broad bracts that shrink toward the tip |

  - **Shape:** `carriage` holds the head `erect`, `nodding` or `pendant`. `head-length`,
    `stalk-length`, `bract-length`, `bract-count` and `bract-spread` default per kind. On a spadix,
    `head-length` is the spadix, `bract-length` the spathe, `bract-color` colors the spathe and
    `color` the spadix. On a blossom, `flower-size` is its width, `bract-count` the petals (3–12),
    `bract-spread` how far they open, `color` and `bract-tip-color` their base and tip, and
    `bract-color` the eye. On a button, `flower-size` is its width, `head-length` its height,
    `bract-count` the florets, `bract-length` the length of a floret and `bract-color` the shade
    underneath.
  - **Rachis:** on a `bract-rachis`, `bract-arrangement` (`BractArrangement`) sets the bracts in two
    ranks (`distichous`, the default) or all the way around (`spiral`), and `rachis-color` colors the
    rachis and the top of its stalk, which otherwise take a shade between the stem and the bracts.
    `bract-profile` (`BractProfile`) shapes each bract: `width` and `depth` as shares of its length,
    how far it narrows before the tip (`taper`), and how its tip bends (`curl`). `zigzag` swings the
    rachis from side to side as a share of the gap between bracts, and `hair` is the length of fine
    hairs as a share of the bract, drawn at LOD0 only. Its presets are `broad`, `slender`,
    `stacked` (deep bracts that overlap) and `open` (bracts far apart on a winding rachis).
  - **Spathe:** `FlowerProfile.spathe` (`SpatheProfile`: `width` as a share of its length, basal
    `lobes`, `wrap` around the spadix, `lean`, `curl` and `fold`) has the presets `flat-heart` (the
    default), `hooded` and `funnel`.
  - **Petals:** `FlowerProfile.petals` (`PetalProfile`) reshapes a blossom, which otherwise has broad
    petals around a raised eye. `width` is a share of a petal's length, `sweep` how far it turns
    around the flower from base to tip, counterclockwise when positive, `ruffle` crimps its edges,
    `hook` cuts a notch beside its tip, and `eye` is the eye's share of the flower's width. The
    petals start in `bract-color`. The `pinwheel` preset has slim swept petals with open gaps and a
    small throat, as in *Tabernaemontana*. Soft herbs ignore it.
  - **Finish:** bracts and petals are double-sided opaque sheets with vertex colors in the wood
    mesh, so they add no draw. `bract-finish` (`PetalFinish`) sets how they shade, apart from bark
    and stems: `satin` is thin and glows most against the sun, `waxy` is glossier and glows less,
    and `fleshy` lets no light through. Plumes default to `satin` and the rest to `waxy`.
  - **Detail levels:** heads thin their bracts at LOD1. At LOD2 a star keeps a few wide bracts, a
    spathe a few triangles, and cones and plumes become a tapered silhouette. A blossom becomes a
    flat star at LOD1 and a square at LOD2, or keeps simpler petals when it has a `PetalProfile`. A
    button becomes a plain ball, and both drop stalks shorter than 6 cm at LOD2. Plumes with a
    `flower-size` below 1 cm draw simpler florets at every level. On a tuft, each level takes the
    most detailed head that leaves room for the plant's other heads, down to a three-sided
    silhouette in the head's own colors.
- `plant-blooms.bx`: the flowers of soft herbs. A `BloomPainter` draws one `BloomForm` into a wood
  level at a `BloomFrame`, which holds where the bloom sits, which way it faces, and the `nod` that
  curves a long head over. `SoftStalk` is the curved stem under it.
  - **Forms:** `bloom-form-for(flowers, usual)` picks the form from the `FlowerProfile`, and `usual`
    decides where an inflorescence could be several:

    | `BloomForm` | Flower | Chosen by |
    | --- | --- | --- |
    | `rays`, `double`, `pompon` | Daisy, layered or ball-shaped head | `capitulum` with up to 14, 44 or more petals (`bract-count`) |
    | `sun` | Wide dark disc in a ring of rays | `capitulum` when `usual` is `sun` |
    | `globe` | Round button of florets | `glomerule` |
    | `plume`, `spike` | Feathery plume, or whorls of petals up a spike | `plume` and `spike` when `usual` is set |
    | `florets` | Spray of small flowers | `raceme`, `panicle`, `cyme`, and `plume` or `spike` without a `usual` |
    | `blossom` | One small open flower | `solitary` |
    | `clusters` | Loose hanging or upright cluster of broad flowers | `cyme` when `usual` is `clusters` |
    | `haze`, `trumpet`, `pea`, `star`, `lotus`, `spider` | Airy seed head, trumpet, pea flower, cluster of waxy stars, water lily, spider lily | `usual` alone |
    | `spurred` | Balsam flower: five petals, a pouch and a spur | `usual` alone |
    | `bract-candle` | Spike of shingled bracts in four ranks, with two-lipped flowers between them | `bract-cone` when `usual` is `bract-candle` |
    | `bract-plume` | The same spike with arms from its base | `bract-cone` when `usual` is `bract-plume` |
    | `hooded-plume` | Plume of curved two-lipped flowers over small bracts | `bract-cone` when `usual` is `hooded-plume` |

  - **Color:** petals take `flowers.color` and hearts `bract-color`. `tones` mixes other petal
    colors into the same plant. Where the bracts are the show (`shows-bracts`: `bract-candle` and
    `bract-plume`), `tones` mixes the bracts instead.
  - **Detail levels:** forms have five levels of detail. A garden plant uses the first, third and
    fourth, and a tuft the second, fourth and fifth.
- `plant-spurred.bx`: the `spurred` form, for balsams. A `SpurredBloom` shapes the flower and
  `append-spurred-bloom` draws it. Every length and width is a share of the flower's half width, so
  `flower-size` scales the whole flower.
  - **Petals:** `top` is one `PetalCut`, and `sides` and `lower` are each mirrored into a pair.
    `angle` turns a petal away from the top one, `notch` splits its tip, `lift` tips it toward the
    viewer, and `curl` and `cup` bend it along and across. Lift the top petal far for a hood. A cut
    with no `color` takes the flower's own.
  - **Face:** `facing` tilts the flower up from the horizontal. `throat` colors the eye out to
    `throat-reach`, and `streak` runs veins out to `streak-reach`.
  - **Pouch and spur:** the pouch sits behind the petals, `pouch-depth` long and `pouch-width` wide.
    From a `pouch-width` of 0.3 it also gets an open mouth. The spur leaves its end, `spur-drop`
    below level, and bends through `spur-curl`; past 180° it hooks.
- `plant-bract-spikes.bx`: the heads behind `bract-candle`, `bract-plume` and `hooded-plume`, for
  shrimp plants, zebra plants and their kin. A `BractSpike` reads its sizes from the
  `FlowerProfile`, and `append-bract-spike` or `append-hooded-plume` draws it along a curve.
  - **Sizes:** `head-length` is the spike, `bract-length` a bract and `flower-size` a whole flower,
    tube and lips. `bract-count` sets how many bracts or hooded flowers it holds; without one,
    bracts overlap by two thirds.
  - **Bracts:** `bract-spread` runs from the top of the spike to its base. In `bract-profile`, a
    negative `curl` cups the tips in and `flowering` is the share of bracts with an open flower.
    The `shingled` preset is broad and cupped.
  - **Color:** `bract-color` paints the bracts, `bract-tip-color` their tips and the young top, and
    `color` the flowers.
  - **Carriage:** `carriage` (`FlowerCarriage`) keeps the spike `erect`, arches it over (`nodding`)
    or hangs it (`pendant`).
- `plant-cane.bx`: cane shoots (`CaneShootPlantGenerator`), the generator for caulescent monocots
  that are neither palms nor bananas: gingers, spiral gingers, heliconias, cordylines and dracaenas.
  A `CaneSpecies` holds the traits: `clump` (`CaneClumpSpec`: shoots, footprint, age mix), `stem`
  (`CaneStemSpec`: sheathed or ring-scarred `surface`, lean, arch, corkscrew), `leaves`
  (`CaneLeafSpec`: phyllotaxis, where leaves start, size gradient, tearing), `tuft`, `blade`
  (`LeafForm`: outline, petiole, posture), `appearance` and `flowers`. Nine generic species ship as
  statics: `cone-ginger`, `torch-ginger`, `plume-ginger`, `spiral-cane`, `erect-paddle-cane`,
  `pendant-paddle-cane`, `ringed-cane`, `tufted-cane` and `sword-tuft-cane`. `height` sets the drawn
  height; `spread` only states the usual width, which follows from the clump radius, lean, arch and
  leaf length.
  - **Modules:** `cane-shoot-general-module` is in `standard-plant-modules` and derives a species
    from any matching profile with `cane-species-from-profile`. `cane-shoot-module(rank, name,
    species)` plans a taxon with a species of your own. `with-blade`, `with-stem`, `with-leaves` and
    `with-flowers` replace one stage of the generator.
  - **Apical tufts:** set `tuft` (`CaneTuftSpec`) to pack every leaf into a rosette at the top of
    each cane and leave the rest bare. `depth` is the length of cane the tuft covers, whatever the
    cane's height, and replaces `zone-start` and `zone-end`. Leaves run from the low end of
    `blade.posture.elevation` at the bottom of the tuft to the high end at its heart, spaced evenly
    over the sphere, so a range such as `-20°..85°` gives a full pinwheel. They droop from the high
    end of `posture.droop` at the bottom to the low end at the heart. `base-width` is the share of
    the blade's width kept where it joins the cane: about `0.3` for stalked leaves, `1` or more for
    clasping swords. `heart-color`, `heart-strength` and `heart-share` tint the youngest leaves.
    Tufts ignore `tearing`. Use a spiral `phyllotaxis` and a `ring-scarred` surface.
  - **Flower heads:** a `basal` `position` puts heads on leafless stalks beside the canes, and every
    other position draws them at the cane tips. `flowering-share` sets how many mature canes flower.
  - **Detail levels:** LOD1 keeps every leaf on simpler blades and LOD2 keeps about 85% of them.
- `plant-crown.bx`, with the blade mesher `plant-crown-blade.bx`: petiolate crowns
  (`PetiolateCrownGenerator`), one or more crowns of stalked leaves with ribs, veins and back-face
  color, for aroids (*Anthurium*, *Alocasia*, *Philodendron*) and prayer plants (*Calathea*,
  *Goeppertia*, *Maranta*, *Stromanthe*) alike. A `CrownSpecies` holds `shoot` (`CrownShootSpec`:
  crown, ring-scarred or creeping stem, leaf count, suckers, aerial roots), `petiole`
  (`CrownPetioleSpec`: length, sheath, groove, pulvinus as `geniculum`, lean by age, bands), `blade`
  (`CrownBladeSpec`: `CrownBladeForm` outline, `BladeVeins`, pitch by age, colors, `optics`),
  `height`, `spread` and `flowers`. Three generic species ship as statics: `flat-spathe-crown`,
  `hooded-spathe-crown` and `prayer-leaf-crown`. `petiolate-crown-module(rank, name, species)` plans
  a taxon with one.
  - **Drawn blades:** set `blade.outline` to a `BladeOutline`, with the stalk joint at the origin and
    the tip toward positive y, to mesh that contour and those ribs instead of the outline that
    `blade.form` makes. Keep `form` at the same size, because the crown still scales by it.
  - **Leaves that change with age:** `blade.young-outlines` lists smaller leaf shapes as
    `YoungBladeOutline`s, smallest first, for plants whose young leaves are whole and old ones split
    or holed. A leaf below `until` of full size takes that outline, so a young plant and a sucker
    show the young shape. `blade.other-outline` gives every other mature leaf a second shape, and
    `blade.first-size` sets the size of the oldest open leaves, below 0.9 for a plant whose leaves
    get larger as it grows.
  - **Colored new leaves:** set `blade.young-color` to draw the youngest leaf of the main crown in that
    color, for plants whose leaves open red or bronze. Suckers open green. Veins and pattern stay
    visible over the color. The leaf shader has one such color, so old leaves then keep the leaf
    color instead of yellowing toward `senescent-color`.
  - **Leaf shapes and draw calls:** every leaf shape in a model costs a draw at each detail level and
    shadow cascade, drawn or not. A crown makes a folded new leaf, two mature shapes and a yellowing
    old leaf by default. In a scene of many species, set `blade.mixes-shapes` to false for one mature
    shape and `shoot.old-leaves` to 0 for no yellowing leaf. `blade.other-outline` and
    `blade.young-color` still add their own shapes.
  - **Half-marked leaves:** a model has one leaf picture. For a plant whose leaves are marked on one
    half here and plain there, paint the odd half on the right and set `blade.plain-share` to the share
    of leaves that show the left half on both sides. It adds one leaf shape and no picture.
  - **Creeping stems:** the `creeping` `CrownStemForm` lays the stem along the ground, `stem-height`
    long, and lifts its tip by `stem-lean`. Leaves stand along the last `crown-depth` of it, on
    alternate sides, and suckers creep away in evenly spread directions.
  - **Flower heads:** `flowers` is null by default, which draws none. Heads rise from the leaf axils
    at `age-stage` 0 and 1, never on the younger stages 2 and 3; `head-count` sets how many each
    crown carries, and `flowering-share` how many suckers flower.
- `plant-tank.bx`: tank rosettes (`TankRosetteGenerator`), channeled strap leaves whose wide bases
  overlap into a water-holding cup, for bromeliads and plants built like them. A `TankSpecies` holds
  `tank-radius`, `clump` (`TankClumpSpec`: offsets around the mother rosette), `leaves`
  (`TankLeafSpec`: count, `clasp` and `base-width` of the bases, `channel` of the blade, lean and
  arch from the inner to the outer leaves), `blade` (`LeafForm`), `appearance`, `heart` and
  `flowers`. Three generic species ship as statics: `blushing-tank`, `star-tank` (a bract star) and
  `torch-tank` (a bract torch). `tank-rosette-module(rank, name, species)` plans a taxon with one.
  - **Heart blush:** `TankHeartSpec` tints leaves by birth order. `color` is strongest at the base
    of the innermost leaves and blends into the leaf color outward: `leaf-share` is the share of the
    leaves it reaches, `blade-share` how far along a blade it runs, and `strength` `0` turns it off.
    It is drawn with the profile's `flush-color`, mixed over the ink and pattern.
  - **Flower heads:** the main rosette carries its head upright from the middle of the cup when
    `flowers` names a kind that `plant-heads.bx` draws. Offsets flower at half `flowering-share`.
  - **Detail levels:** a leaf has about 150, 22 and 5 triangles. LOD1 keeps every leaf, and LOD2
    about 85% of them.
- `plant-herb.bx`: soft herbs (`SoftHerbGenerator`), plants with green or tinted fleshy stems
  instead of wood and bark. A `HerbSpecies` holds `habit`, `height`, `spread`, `stem`
  (`HerbStemSpec`), `leaves` (`HerbLeafSpec`), `blade` (`HerbBladeSpec`), `clover`
  (`HerbCloverSpec`), `appearance`, `flowers` and `blooms` (`HerbBloomSpec`: the usual `form`,
  the `tones`, the `spurred` flower and the `spacing`). `height` is the foliage height, and flowers
  stand above it: the profile's `size.height` covers both.
  `herb-tissue(chlorophyll, roughness, back-anthocyanins)` gives the `LeafTraits` of a thin soft
  leaf. `soft-herb-module(rank, name, species)` plans a taxon with one.
  - **Habits:** `habit` (`HerbHabit`) picks how the plant fills its space:

    | `HerbHabit` | Growth | Generic species |
    | --- | --- | --- |
    | `leafy-bush` | Many branching stems fill a rounded mound | `leafy-herb-bush`, `painted-herb-bush`, `plume-herb-bush`, `wing-leaf-bush` |
    | `creeping-mat` | Rooted stems creep over bare ground until leaves cover it | `creeping-herb-mat`, `fleck-flower-mat` |
    | `trailing-runner` | Lax stems arch out from a crown and run along the ground | `trailing-herb-runner` |
    | `clover-cluster` | Thin petioles rise from a crown, each with a whorl of leaflets | `button-clover`, `four-leaf-clover` |
    | `upright-stems` | Straight leafy stems fan out from a crown and flower at their tips | `spike-flower-stand` |
    | `arching-canes` | Tall top-heavy canes rise, bow outward and nod toward the ground | `arching-cane-bush` |
    | `strap-tussock` | Long narrow blades fountain from a crown under bare flower stalks | `fountain-tussock` |
    | `trailing-mound` | Lax leafy stems spill from a crown into a low flowering dome | `trumpet-flower-mound` |
    | `floating-pads` | Round notched leaves lie on water, with flowers held just above | `floating-lily-pads` |
    | `stalked-crown` | Broad leaves on stalks of their own rise in a mound from creeping rhizomes | None; pass a species |

    Every habit holds itself up; none climbs a support.

  - **Stems:** `color`, `tip-color` and the optional `node-color` tint the stems from base to tip
    and at the joints, and leaf stalks take `tip-color`. `count`, `lean`, `arch`, `sway` and the
    `branch-` fields shape them. `crown-radius` is where they start, except on a mat, whose stems
    root wherever cover is thinnest. `laterals` is the number of flowering side shoots on each
    upright stem or cane. On a clover, `count` and branching do nothing, `color` tints
    the foot of the petioles, and `HerbCloverSpec.petiole-color` tints their tops.
  - **Arching canes:** `lean` tilts a cane at its foot, from the middle canes to the outer ones, and
    `arch` is how far gravity then turns the outer canes over: past about 90° the tips point down.
    Most of the bend falls in the upper half. The canes reach about as far as `spread`, but a cane
    never folds up to fit a `spread` too small for its height. Blooms sit at the tips of canes and
    laterals, and along the canes too when `position` is `axillary`. `carriage` aims them: `erect`
    ones turn back up to the light, `nodding` ones follow the arch and `pendant` ones hang.
  - **Leaves:** `phyllotaxis`, `internode` and `bare` place the leaves, `angle` opens them from the
    stem, and `light-seeking` turns their faces up. `inner-share` is the share of shaded leaves kept
    inside a bush, and `cover` the leaf layers that a mat or runner may stack over the same ground.
    `nodes` sets the leaf pairs on each upright stem, cane or trailing stem in place of `internode`.
    `young-share` is the share of a stalked crown's leaves that are still young, in the middle of the
    crown, and `turning` how much of the `flush-color` its grown leaves keep, some more than others.
    `limit` caps the leaves, and a plant too big for them branches less; a tussock or floating plant
    grows that many. Leave `limit` null on upright stems and arching canes with `nodes` set,
    and `HerbSpecies.leaf-limit` makes room for every leaf that the stems and laterals carry. On any
    other plant a null `limit` means 420. `HerbCloverSpec.leaves` and `leaflets` (3–6) count the
    leaves of a clover and the leaflets on each. On arching canes, a `distichous` `phyllotaxis`
    sets one leaf at each node, on alternate sides, and closes the nodes up toward the tip.
  - **Blades:** `shape` is `oval`, `lance`, `notched-heart` or `asymmetric-wing`, and `margin` is
    `smooth`, `wavy`, `scalloped` or `serrated`, with `margin-count` teeth a side (at most 11, or 7
    on blades under 8 cm) and `margin-depth` as a share of the blade's half width. `widest-at` moves
    the widest point, `lobes` hangs basal lobes below the stalk, `notch` cuts the tip of a heart,
    and `skew` sets how lopsided a wing is.
    `outline` replaces all of these with a leaf shape of your own: a `HerbBladeOutline` holds one
    list of `HerbOutlineLeaf`s for each detail level (two or more make a compound leaf), each a
    `spine` with a `right` and a `left` rim, for a blade one unit long with its stalk at the origin.
    A `HerbRimPoint` gives the point, how far the margin ruffles up there, and the spine point it
    joins. `reach`, `low` and `high` bound the shape and set its blade coordinates. Every second leaf
    is mirrored, and so is a `pattern` picture on any blade, so a lopsided outline or blotch falls
    both ways along a stem. Plants with an `outline` take
    their triangles from its points, so keep the middle and far lists short.
    Every blade carries the blade coordinates described in "Leaf Inks And Pattern Pictures" at all
    three detail levels, and each clover leaflet carries the whole picture. `herb-leaf-picture`
    paints simple pictures: a `centre` patch, a `heart` accent, a pair of stripes from `band-low` to
    `band-high`, a `chevron`, and an accent at the `foot`.
  - **Flower heads:** `flowers` and `blooms.form` pick the `BloomForm`. A terminal
    `position` puts them on the stem tips, `axillary` along the stems and `cauliflorous` on the bare
    stem below the leaves; on a clover they rise from the crown. `head-count` sets how many, or
    `flowering-share` the share of places that flower. `blooms.spacing` is the least distance between
    two flowers on any plant but a mat, in flower widths.
    Only `age-stage` 0 and 1 flower.
  - **Detail levels:** a leaf has 16–130 triangles at LOD0, depending on its size and margin, 4–18
    at LOD1 and 2–6 at LOD2. A smooth clover leaflet has 28 or 36, then 6 and 2. The leafiest plants
    keep about half their leaves at LOD1 and a third at LOD2, drawn larger to hold the same cover.
- `plant-bough.bx`: shrubs and small trees whose leaves are big enough to tell apart, so each leaf is
  drawn at its real size instead of as thousands of small ones. `BoughSpecies` holds the size and:
  - **Frame:** `BoughFrame` spreads `shoots` leafy shoots over the crown and joins them back through
    ever thicker wood to `stems` stems, or to one trunk that is bare for the `clear` share of the
    height and forks into `arms`. `fork-reach` sets how far below its shoots a fork sits, `upturn`
    how much the shoots turn up, and `crook` how much the wood wanders. `girth` is the radius of a
    stem at its foot and `tip-radius` that of a shoot. `BoughCrown` shapes the crown: its `floor`
    and `widest` heights, its `skirt` width at the floor, how blunt its `dome` is, and the `fill`
    share of its depth that carries leaves. In a crown wider than it is deep, shoots also spread
    over the top, so the middle fills. Leaves and flower heads never shrink with the plant: give a
    small or low plant its own height and spread instead of scaling a finished model.
  - **Leaves:** `BoughLeaves` puts `nodes` nodes on each shoot, `spacing` apart, by `phyllotaxis`.
    `blade` is a `HerbBladeSpec`; `even-outline` makes its `outline` from half a rim for each detail
    level. `umbrella` spreads `leaflets` of that blade around the end of a long stalk, and `sprig`
    puts `pairs` of them on a twig, for small leaves. The `young` nodes nearest the tip open in
    `flush-color`, on `young-share` of the shoots.
  - **Flowers and fruit:** `flowers` mount a head from `plant-heads.bx` on the shoot tips, on
    `flowering-share` of them, and `bunches` (`BoughBunches`) hang clusters of round fruit. A
    `truss` above one puts that many heads on each of those tips, on stalks that splay apart and
    face outward, `stalk-length` long.
  - **Detail levels:** 20–45k triangles at LOD0, or twice that for a shrub of small leaves on sprigs,
    then 5–15k at LOD1 and about 1k at LOD2. Fewer sprig leaves, fruits and bracts are drawn at
    LOD1 and LOD2, each larger.
  - **Wind:** each fork carries a wind group of its own, up to 96 on a plant.
- `plant-tree-fern.bx`: tree ferns. `TreeFernSpecies` sets a woolly trunk with old stalk bases, and
  `fronds` arching fronds of `pinna-pairs` hanging pinnae, each cut into `pinnules` and drawn as one
  leaf. `rise` and `fall` are the angles from upright at which a frond leaves the trunk and ends, and
  `stipe-share` is the bare share of its stalk. The trunk makes up whatever height the fronds do not
  reach, and is never shorter than `least-trunk`. `croziers` coiled young fronds stand in the middle.
  Each frond is a wind group. It takes 25k triangles at LOD0, 3k at LOD1 and 800 at LOD2.
- `plant-skeleton.bx`: skeleton, wood-mesh, and attachment assembler (`build-plant-skeleton-and-attachments`)
  preserving the `SkeletonNode`, `WindGroup`, 3-level `WoodMeshLevel`, and 32-byte `PlantAttachment`
  table formats. Woody trees and shrubs delegate branching, radii, sag, and phyllotactic leaf sites
  to `plant-growth.bx` and order attachments by exposure-stratified bit-reversed 3D Morton curves;
  acaulescent tufts/rosettes and caulescent monocots (`corner`, `tomlinson`) build directly in
  `plant-skeleton.bx`.
- `plant-model.bx`: `PlantModel` (`Closable`, arena-backed tables, `provenance:
  PlantProfileProvenance`, `PlantShell` <= 64 tris, `PlantMetrics` with elliptical crown footprint
  LAI, `PlantLodStats`, `lod0-stats`, `lod1-stats`, `lod2-stats`, `lod-stats(lod)`,
  `cull-bounding-radius`, `leaf-normal-center`, `leaf-normal-bend`, `leaf-color-norm`,
  `wood-memory-bytes`, `leaf-memory-bytes`, `memory-bytes`, `arena-reserved-bytes`,
  `lod-leaf-counts`, `shadow-lod-leaf-counts`, `lod-organ-level`, `shadow-lod-organ-level`,
  `default-lod-thresholds`, deterministic `checksum`) built via
  `PlantModel.grow(profile, seed, age-stage, arena)` (or `profile.grow`).

`PlantModel.grow` is deterministic across runs and thread counts and builds a 20k-leaf tree in under
10 ms on one core.

## Leaf Inks And Pattern Pictures

`base-color` and `tip-color` only vary the brightness and warmth of a leaf drawn with `LeafOptics`;
its hue comes from `LeafTraits`. To color the top face, or draw markings on it, set these fields of
`LeafAppearance`:

| Field | Type | Default | Meaning |
| --- | --- | ---: | --- |
| `ink-color` | `(? RGBA)` | `null` | Color of the whole top face, such as purple, silver or chartreuse |
| `pattern` | `(? LeafPatternPicture)` | `null` | Picture saying where marks, accents and shine go |
| `mark-color` | `RGBA` | cream | Color painted where the picture is red |
| `accent-color` | `RGBA` | burgundy | Color painted over the marks where the picture is green |
| `variegation` | `F64` | `1.0` | Strength of the whole picture; `0` hides it |
| `mark-depth` | `F64` | `0.0` | How much of the marks shows on the underside, from none to all |
| `pattern-relief` | `Meters` | `0` | How far apart the lowest and highest parts of the picture lie |
| `flush-under-marks` | `Bool` | `false` | Whether `flush-color` tints the ink below the picture rather than the marks too |

```text
(let looks (call LeafAppearance
  (:ink-color (call RGBA 0.30 0.08 0.32 1.0))
  (:pattern (call LeafPatternPicture 256 512 pixels))
  (:mark-color (call RGBA 0.72 0.76 0.74 1.0))
))
```

- **Ink:** `PlantProfile.leaf-optics` applies `ink-color` with `LeafOptics.with-front-color`, so
  the underside keeps the color its `LeafTraits` give it and light passing through is filtered by
  the ink. The brightness steps between `base-color` and `tip-color` stay. Set
  `leaf (. model leaf-optics)` on the node to get them; without `leaf`, the ink colors both faces.
- **Picture:** `LeafPatternPicture(columns, rows, pixels)` takes 4 bytes per texel, row by row, so
  the premultiplied pixels of a `RasterCanvas` painted in red, green and blue on opaque black fit
  as they are. Red is the cover of the mark color, green the cover of the accent color, and blue
  makes the face shinier for metallic marks. Partial cover blends. The fourth byte is the height
  that `pattern-relief` scales, with 128 level with the blade, 0 sunken and 255 raised; it shades
  veins and pebbles without adding triangles, and counts for nothing while `pattern-relief` is 0.
  Both sizes must be powers of two up to `leaf-pattern-size-limit` (2048), otherwise
  `PlantProfileError` is thrown. Mip levels are built once, on construction.
- **Blade space:** `u` runs across the blade and `v` along it. `u = 0.5` is the base-to-tip axis,
  and the blade's widest reach from that axis lands on `0.02` (left, seen from above with the tip
  up) or `0.98` (right). `v = 0`, the first row, is the base of the blade and `v = 1` its tip.
  For blades meshed from a `BladeOutline`, and for palmate and fan leaves, `v = 0` is the lowest
  point of the blade, so basal lobes lie in the picture too. On compound leaves and fronds each
  leaflet carries the whole picture. Both axes are linear in metres on the flat blade, and all
  three detail levels share them, so marks keep their place when the level changes. Coarse levels
  have simpler outlines: paint borders and washes past the margin instead of stopping at it.
- **Where to set them:** on `PlantProfile.appearance`, for every plant. A species module (cane
  shoot, petiolate crown, tank rosette or soft herb) supplies its own colors and leaf tissue, and
  then the `traits`, `ink-color` and `pattern` (with its mark and accent settings) of the profile
  passed to `PlantModel.grow` win over it. `traits` win part by part: a face left equal to the habit
  preset's keeps the species' face, so a purple underside can be set alone. `CaneSpecies`,
  `TankSpecies` and `HerbSpecies` also take inks and a pattern on their own `appearance`.
- **Lifetime:** the picture is a plain value that profiles can share. The renderer uploads it with
  the first draw of a `PlantModel` and frees the texture with the model's other buffers after
  `close`. `leaf-memory-bytes` counts it. Models without a picture upload and sample nothing.
- **Limit:** marks are drawn only on nodes that set `leaf`.

## GPU Expanded-Leaf Draws, Prefix Thinning And Per-Node Thresholds

`InstanceMesh` accepts `Mesh`, `MeshLevels`, or `PlantModel` directly, keeping 44-byte `Instance`
rows unchanged:

- **Plant vertex column:** woody levels upload `PlantWoodVertex.plant-data` (packed wind group,
  wind weight, and birth) to vertex `buffer(2)` alongside `position`, `normal`, and `color`.
- **Attachment tables and chunked organ expansion:** `PlantModel` uploads its small single-sheet
  organ meshes (`lod0`, `lod1`, `lod2`) and 32-byte `PlantAttachment` columns (`position`,
  `rotation`, `packed`) once per model. Each organ mesh builds a chunked index buffer packing up to
  `K = min(32, maxLeaves)` leaves per draw chunk (`vid = (localLeaf << shift) | organVid`), so the
  GPU expands single-sheet leaves directly in Metal vertex shaders (`g3d_hdr_plant_leaf_*` and
  `g3d_plant_leaf_shadow_vertex`) without baking double-sided leaf triangles onto the CPU.
- **Single-sheet two-sided leaves:** expanded leaves draw single-sided geometry with
  `cull-mode = none` and use `front_facing` in the fragment shader. When crown normal bending is
  active, the vertex shader passes the world crown direction and unbent geometric normal so the
  fragment shader flips the back face before bending toward the outward crown direction, matching
  double-sided shading on both faces.
- **Per-LOD triangle budgets and `PlantLodStats`:** Each `PlantQuality` per-LOD budget
  (`lod0-max-triangles`, `lod1-max-triangles`, `lod2-max-triangles`) limits the triangles drawn at
  that level (wood plus leaves) for both the main pass and shadows. When left `null`, `resolved`
  picks budgets and `prefix-scale-cap` appropriate to the habit and target leaf count; explicit
  caller values always win. Budgets are computed once at grow time from each level's chosen organ
  triangle count and enforced by capping the prefix of attachment rows kept, so dropped leaves match
  prefix thinning order and surviving leaves receive area compensation under
  `PlantQuality.prefix-scale-cap`. If wood alone exceeds a level's budget, leaf count drops to zero
  for that level and `PlantLodStats.over-budget` reports `true` without failing. `PlantModel.lod0-stats`,
  `lod1-stats`, `lod2-stats`, and `lod-stats(lod)` expose `budget-triangles`, `wood-triangles`,
  `leaf-triangles`, `leaves-kept`, `organ-level`, `shadow-leaf-triangles`, `shadow-leaves-kept`,
  `shadow-organ-level`, `over-budget`, `total-triangles`, and `shadow-total-triangles`.
- **Conservative expanded culling bounds:** `PlantModel.cull-bounding-radius` (returned by
  `origin-bounding-radius`) is computed at grow time across all rendered wood and organ levels,
  accounting for attachment `size-scale`, area compensation up to `prefix-scale-cap`, organ-area
  matching, and ground `liftZ` clamping so no expanded leaf vertex extends outside the culling
  sphere.
- **Continuous in-level prefix thinning:** spatially ordered `PlantAttachment` rows draw as a
  budget-capped prefix per LOD (`m0`, `m1`, `m2`, with shadow prefixes `sm0`, `sm1`, `sm2` on
  coarser organ cards). Inside LOD0 (`[t0, 1.45 * t0]`) and LOD1 (`[t1, t0]`), each leaf evaluates
  its smooth prefix fade and area-preserving scale boost (`sqrt(total / keptF)` clamped to
  `PlantQuality.prefix-scale-cap`, with organ-area matching across organ swaps), eliminating pops
  across LOD transitions. Leaves of a frond crown (parts with `fill-leaf-budgets`) and of trunkless
  whole-blade plants grow only wider (`PlantModel.widens-thinned-leaves`, up to
  `PlantModel.most-leaf-growth`), so a thinned frond keeps its outline. GPU LOD selection uses the same uninflated projected radius as prefix
  evaluation (keeping wind radius inflation strictly for visibility/frustum/Hi-Z/shadow bounds).
  TAA velocity shaders derive the previous frame's prefix and LOD from `prevProjScale` and
  `prevCamPos`, evaluate wind at the previous expanded position, and reject history when organs do
  not correspond across a LOD change.
- **Wind field:** `wind-sway` scales three motions, which the main, shadow and velocity passes share:
  a lean that grows with height over `wind-span`, a slower nod of whatever reaches out from the
  stem, and a leaf flutter. Trunks and stem bases hold still, so give meshes that join end to end,
  or that hold up other instances, little or no sway.
- **Per-node LOD thresholds:** GPU culling stores per-batch `lod0-threshold` and `lod1-threshold`
  in `GPUCullBatchDesc` (and hashes geometry identity plus effective thresholds into the Hi-Z
  occluder signature so threshold edits invalidate occlusion skip caches). When
  `Instances.lod0-threshold` / `Instances.lod1-threshold` are `null` (default), `PlantModel`
  derives thresholds automatically from `default-lod-thresholds(pixel-height)` based on leaf span
  and plant height; explicit per-node values override the automatic thresholds (and `MeshLevels`
  continues to use `ForwardRenderer.lod0-threshold` / `lod1-threshold` when unset).

## Tufts For Drifts

`(call (. PlantQuality tuft))` grows a plant light enough to repeat tens of thousands of times as
groundcover. Set it as the profile's `quality` before the plant grows; the genus tables, inks,
pattern pictures and seeds stay the same.

- **Budget:** 1400, 280 and 56 triangles at LOD0, LOD1 and LOD2, with a `prefix-scale-cap` of 2.6.
  Stems, petioles and flower heads count against it and take about half of a level or less on most
  plants, and leaves fill the rest. Explicit `lod0/1/2-max-triangles` and `prefix-scale-cap` win. When only LOD0
  is set, each coarser level gets a fifth of the one above; below about 1000 triangles, canes with
  heads start to lose their leaves at LOD2. A soft herb that flowers, or has one of the last five
  habits, gets at least 4200, 560 and 120 triangles. Its stems and flowers take up to 58% of each,
  and a level without room for every flower draws the rest simpler, or fewer of them a little larger.
- **Plants it fits:** soft herbs, clovers, canes, petiolate crowns, tank rosettes, ferns, straps,
  grass tufts and rosettes. Woody plants, palms and bananas keep their garden budgets.
- **What changes:** generators build lighter organs from the start rather than thin a garden plant,
  which would leave a few detailed leaves on bare stems.

  | Plant | At tuft scale |
  | --- | --- |
  | Soft herb | Leaves of 4–6, 2–3 and 2 triangles; three-sided stems, fewer of them, none at LOD2 |
  | Clover | Leaflets of 6, 2 and 1 triangles; petioles thin out at LOD1 and go at LOD2 |
  | Cane | 2–5 shoots with fewer, slightly larger leaves; no blade tearing |
  | Petiolate crown | Two blade variants, at most two suckers, heads on the main crown only |
  | Tank rosette | Simpler blades of the same outline; the cup plug goes at LOD2 |
  | Fern, strap, rosette | The most detailed organ level that fits each budget |

- **Leaf marks:** leaf inks, pattern pictures, flushes and underside colors are drawn from blade
  coordinates in the fragment shader, so they stay as sharp on a two-triangle leaf as on a garden
  leaf.
- **Instancing:** draw drifts as `Instances` of the `PlantModel`. Baking a tuft into `MeshLevels`
  saves some draws, but loses the pattern pictures, per-leaf wind and in-level thinning. A tuft model
  takes about 5–110 KB, and each has at most three attachment layers.
- **Pool drifts:** draws follow the number of `Instances` nodes, not the number of rows. Put every
  drift that shares a model into one node and let the spatial clusters cull it. One node per drift
  multiplies draw calls and CPU encoding time.

## Verification And Specimen Sheet

- `brix/stdlib/graphics3d/tests/plant-profile.bx` checks unit ranges, glossary mappings, preset
  defaults, trait-poor default filling, `PlantProfileError` validation messages, and stable hashing.
- `brix/stdlib/graphics3d/tests/plant-model.bx` checks all nine presets, phyllotaxis modes, wood
  `plant-data` attributes, organ & attachment tables, AO gradients, bare woody trees, age stages,
  determinism across 1/4/8-thread worker pools, and the 20k-leaf single-core `< 10 ms` grow target.
- `brix/stdlib/graphics3d/tests/plant-blade.bx` checks simple, raw-trace, deeply lobed sagittate,
  peltate, asymmetric, and holed/slit Monstera-like blades, `BladeOutlineError` validation on bad
  inputs, millimetre simplification and resampling error bounds, rib edges, stable `(u, v)`
  coordinates, triangle budgets, area preservation across LODs, and deterministic output.
- `brix/stdlib/graphics3d/tests/plants.bx` checks per-vertex color columns, `MeshLevels`,
  `PlantModel` geometry integrity, per-LOD triangle budget enforcement (including extreme parameters,
  a 20k-leaf budgeted tree, and wood-over-budget behavior), monotonic wood & leaf LOD reduction,
  finite attributes, unit normals, outward winding, non-degenerate triangles, and Z-up grounding.
- `brix/stdlib/graphics3d/tests/plant-expanded-leaves.bx` checks GPU expanded-leaf parity against a
  CPU-baked reference mesh, conservative expanded culling bounds, honest logical/arena/GPU memory
  accounting against both budgeted and equal-detail baked meshes, per-node LOD thresholds,
  wind-invariant LOD selection, Hi-Z disocclusion on threshold changes, `warm-pipelines` coverage,
  plant-local wind-on coverage and diffs across narrowly bracketed LOD transitions, expanded-leaf
  sun shadows, radial TAA + wind prefix transitions, and `< 1 ms` GPU cost for a 20k-leaf hero tree
  at 1600x900.
- `brix/examples/graphics3d/plant-specimen-sheet.bx` renders a headless 4-row contact sheet (twelve
  botanical `PlantProfile` specimens plus a side-by-side LOD0/LOD1/LOD2 row) using `ForwardRenderer`
  and writes a PNG to the path passed on the command line (default
  `.tmp/plant-specimen-sheet/specimen-sheet.png`).
- `brix/examples/graphics3d/plant-acceptance.bx` renders the 10-shot acceptance suite and metrics
  report for any generic preset, any `CaneSpecies`, `CrownSpecies`, `TankSpecies` or `HerbSpecies`
  preset, or any of the six reference species (`plinia-cauliflora`, `cocos-nucifera`,
  `bismarckia-nobilis`, `mangifera-indica`, `musa-acuminata`, `plumeria-rubra`).
- `graphics3d/plant-grow` benchmarks cold and cached woody growth across shrubs and canopy trees.

## Gardens, Sky And Frame Timings

`brix/examples/graphics3d/garden.bx` plants about 200,000 instances as a composed garden: a striped
lawn, tiered borders, a planted island, a hedge, a wildflower meadow, specimen trees and a woodland
ring. Species are rows of a `PlantSpecies` preset table (`garden-scene.bx`) holding a `PlantProfile`
(including each species' `LeafTraits`), a site, a spacing, a scale range and a tint variation, so
the plants stay data and the scene markup groups them into `SceneGroup`s whose `SurfaceStyle` rules
set wind sway per layer alongside `species.leaf-optics`.

- `Terrain.to-mesh(arena, palette, colors)` takes an optional `Array'Vec3` of linear vertex colors,
  one per heightfield sample, which overrides the palette. The garden paints lawn stripes, paths
  and mulch this way.
- `Scene.sun` defaults to `(call Sun)` and `Scene.sky` takes `(? Atmosphere)` (default `null`).
  With an `Atmosphere`, the HDR renderer draws the physical sky table and solar disk, dims direct
  sunlight by atmospheric transmittance, lights ambient from L2 spherical-harmonic irradiance, and
  applies analytic aerial perspective and optional `GroundFog`. When `Scene.sky` is `null`, the
  scene clears to `Scene.background` and shades directly from `Scene.sun` with zero sky ambient.
- The `draw-distance` style prop is a `DrawDistance`: `.haze` (the default), `.unlimited`, or a
  `Meters` value. It applies to `Instances` only; a `MeshNode` ignores it. `.haze` stops drawing
  instances where atmospheric aerial perspective hides them: they shrink away between 96% and 99%
  haze (`Atmosphere.haze-distance` gives the distance for a haze amount) and leave the pixels
  within a few levels of an uncut frame; with no sky, `.haze` applies no distance fade. A `Meters`
  value shrinks instances away over its last 15% and must be positive and finite; anything else
  panics at render, so use `.unlimited` to draw at any distance. `.unlimited` disables both
  distance fading and screen-size culling (`cull-threshold`), drawing every instance the frustum
  keeps. Set it on the `Scene` or a `SceneGroup` to cover every `Instances` below, or on one
  `Instances` node. Culling applies it to whole clusters and to single rows, and the vertex shaders
  apply the same fade to the main and shadow passes.
- `ForwardRenderer.cull-threshold` and `Graphics3DView.cull-threshold` (`F32`, default `2.0f32`)
  set the minimum projected bounding-sphere diameter in render-target pixels for main-view
  instanced culling (`Graphics3DView` forwards the value to its renderer). Measuring in
  render-target pixels keeps the cutoff stable across MSAA sample counts and TAA jitter while
  tracking view resizes and display scale. The test runs in the GPU compute cull passes at both
  cluster and per-instance granularity (for perspective and orthographic cameras), and main-view
  forward vertex shaders smoothly shrink surviving instances over `[cull-threshold, 1.5 * cull-threshold]`
  pixels so they reach zero scale at the cutoff without popping or disabling Early-Z/HSR. Set
  `cull-threshold` to `0.0f32` (or `<= 0`) to disable globally, or set `draw-distance` to
  `DrawDistance.unlimited` on a `Scene`, `SceneGroup`, or `Instances` node to opt out per batch;
  either path bypasses both the cull test and fade band for bit-identical output. Shadow cascades
  do not use `cull-threshold` and keep their existing cascade-space floor (`1.5 * texel-size`
  bounding radius, 3 shadow-map texels diameter). `brix/stdlib/graphics3d/tests/gpu-culling.bx`
  checks threshold-zero and `DrawDistance.unlimited` parity, CPU reference agreement, fade band
  behavior, and pixel semantics across resize, MSAA, TAA, and `Graphics3DView`.
- `Graphics3DView.most-pixel-scale` (`(? F64)`, default `null`) caps the view's render-target
  pixel scale while never dropping below `1.0` and never exceeding `max(device-scale, canvas.scale)`.
  With `null`, output and target size are unchanged; changing it marks the view dirty, resizes the
  `SharedSurface` swapchain ring and render target (including settle steps) to the capped scale,
  and draws the finished surface smoothly (`ImageSampling.smooth`) to fill `content-bounds`.
  Because `PlantModel` default LOD thresholds, terrain patch LOD (`target-quad-pixels`), and
  `cull-threshold` are measured in render-target pixels (pixel height), capping the pixel scale
  makes level of detail and screen-size culling coarser in proportion to the reduced pixel height.
- `ForwardRenderer.last-timings` and `Graphics3DView.last-timings` are `FrameTimings`: `settle-ns`,
  `cull-ns` (classify and gather), `shadow-cull-ns` (the same for every shadow cascade),
  `encode-ns`, `gpu-ns` (GPU time of the whole frame), `shadow-gpu-ns` (the shadow passes' share
  of it), `scene-gpu-ns` (the rest), `frame-ns`, and `cpu-ns` for settle, both culls and encode.
- The `graphics3d/garden-frame` benchmark renders 64 orbiting HDR 2x MSAA + TAA frames of a
  200K-plant scene with `Sun`, `Atmosphere`, `LeafOptics`, wind and shadows over terrain, and
  `brix/stdlib/graphics3d/tests/sky-and-timings.bx` checks vertex colors, the physical sky and
  timings.
- The `graphics3d/garden-scale` benchmark tiles the garden example ten times over one terrain,
  about 2M plants in one `Instances` node per species, and renders 32 hero and eye-level orbit
  frames at 1600x900 with HDR 2x MSAA + TAA, `Sun`, `Atmosphere`, `LeafOptics` and sun shadows,
  where per-instance culling and far LOD2 geometry dominate the frame. A fresh process pays a
  one-off first-frame warm-up cost (~40–60 ms first GPU frame plus a ~20 ms Metal startup gap on
  the first frame submitted after it completes) before settling to steady-state GPU pacing.

## Spatial Clusters

Culling works on clusters of instance rows so that its cost follows what is near the camera
rather than the number of rows. `Instances.clusters` is an `InstanceClusters`: the rows split into
runs of `rows-per-cluster` (default 512) consecutive rows, each with a box around its positions and
its smallest and largest scale. Its `refresh` rebuilds it when the rows' `revision`, storage or
length changes. The renderer refreshes it against `resolved-rows` only when it culls the node, so
code that reads it elsewhere calls `refresh` first.

- Row order decides how tight the boxes are. Rows stay where the app puts them, so a row index
  keeps naming the same instance. `scatter` and `scatter-into` write their grid in tiles of 32
  grid rows by 16 columns, in a serpentine over the terrain, so each run of rows covers a small
  patch. Apps that place rows another way should order them spatially once with
  `sort-instances-spatially`, which sorts rows along a Morton curve; `plant-rows` in the garden
  does this.
- `classify-instance-clusters` gives each cluster one byte: rejected, row-tested, or inside, with
  the lowest and highest LOD its rows can take. Rejected clusters cost nothing more; inside
  clusters skip the frustum and distance tests and compute only each row's LOD, and an inside
  cluster whose rows all share one LOD appends its rows without touching them.
  `cull-instance-clusters` then runs `classify-instances` or `classify-instance-levels` and
  `gather-instances` over the surviving runs. `instance-cluster-capacity` gives each LOD list's
  upper bound, so visible lists are sized to what the view can hold rather than the row count.
- Shadows do the same per cascade with `classify-cascade-clusters`,
  `cascade-cluster-capacity` and `cull-cascade-clusters`, projecting rows into light space as
  they are classified.
- Every cluster function takes a first and end cluster and a starting count, so a range of
  clusters is an independent unit of work whose lists can be written separately and
  concatenated. `brix/stdlib/graphics3d/tests/instances.bx` checks that cluster culling lists
  the same rows at the same LODs as the per-row kernels.

## Sun Shadows

`Scene.shadows` takes a `SunShadows`, on by default; set it to `null` to turn shadows off.
`Scene.sun` casts cascaded shadow maps: each cascade renders the scene's depth from the sun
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
- Shadow culling classifies every cascade in one pass over the rows of the clusters that reach a
  cascade: `classify-cascade-instances` projects each row into light space and packs a 2-bit LOD
  or culled code per cascade into one byte, and `gather-cascade-instances` fills every cascade's
  LOD lists in one sweep. A cascade's
  `CascadeCullBounds` drops instances whose bounding radius is under 1.5 of its texels and raises
  their LOD as texels coarsen. `ForwardRenderer` reports `last-shadow-cascades`,
  `last-shadow-draw-calls` and `last-shadow-instance-count`.
- Shaders build in two variants, with and without shadows, so the shadows-off output matches a
  build without shadow code bit for bit. The shadowed variant computes positions and wind in
  safe math, so the main and shadow passes place vertices identically.
- `brix/stdlib/graphics3d/tests/sun-shadows.bx` checks the split math, texel snapping, a shadowed
  pixel against a lit one, and the one-pass cascade classify against per-cascade frustum culling.

## Pipelined Frames And Instance Table Contract

`ForwardRenderer.render` accepts an optional `wait-for-gpu` parameter (default `true` for
deterministic synchronous rendering, tests, headless shots and pixel readback). Passing `false`
overlaps CPU preparation of frame N+1 (settle, cull, gather, encode) with GPU execution of frame N
so steady-state frame time approaches `max(CPU, GPU)` rather than `CPU + GPU`.

- **Bounded frames in flight**: `ForwardRenderer.max-frames-in-flight` defaults to `2` (capped at
  `max-frames-in-flight-limit = 3`). `Graphics3DView` renders pipelined at depth `2` when painting
  to a live display `SceneCanvas` (over its 3-target `SharedSurface` swapchain ring) and
  synchronously when painting to an offscreen `RasterCanvas`. `brixG3DBeginFrame` blocks only when
  the next ring slot is still busy or pending frames reach the limit.
- **Command queue and GPU ordering**: `BxGraphics3D` submits onto the shared Metal command queue
  when available so `IOSurface` writes complete before the GUI compositor samples them without CPU
  stalls. Pipelined frames are ordered on the GPU with a single `MTLEvent` so consecutive frames
  never contend for TBDR parameter memory or complete out of order, and share a single GPU-private
  shadow map texture array.
- **Per-frame rings, GC safety and Arena pinning**: Frame uniforms, draw uniforms, main and shadow
  visible index lists, and copy-backed instance columns ring per in-flight slot and only write into
  slots whose `last-used-frame <= completed-frame` (preserving cull-skip reuse). Metal command
  buffers retain bound `MTLBuffer` and `MTLTexture` wrappers until completion. Each in-flight slot
  pins its bound GC objects (`Table Instance`, `Array U32`, `Mesh`) until completion, and
  `BxGraphics3D` pins every `Arena` backing a no-copy buffer bound by an in-flight frame
  (`brixArenaPin` / `brixArenaUnpin`). While an arena is pinned, `Arena.release` marks the slot
  dead and defers freeing its blocks and recycling the slot until the last unpin, and
  `Arena.reset`, `Arena.rewind` (detaching rewound suffix blocks and sealing any rewound tail),
  and `Arena.reclaim-dedicated` detach affected blocks for deferred free on unpin without blocking
  leaf calls. Closing a `Scene`, closing a `Mesh`, or releasing/resetting/rewinding an `Arena`
  while frames are in flight is therefore safe by construction. At encode time, rendering a cached
  no-copy buffer fails loudly if its arena was released, reset (`generation` changed), or no longer
  owns that address; a cached buffer (such as a `Mesh`) whose unpinned arena was rewound and
  repopulated at the same address is not rejected, because `Arena.rewind` keeps `generation` and
  `brixArenaOwns` checks current residency rather than per-range rewind history. No-copy instance
  column reuse also checks `storageEpoch` so resets and rewinds force re-wrapping. `Graphics3DView`
  also waits idle when its scene is replaced or closed, and `wait-idle`, `release-target` and
  `close` drain pending work.
- **Timings**: `FrameTimings` keeps CPU stage timings for the submitted frame, adds `wait-ns` and
  `gpu-pacing-ns`, and snapshots `gpu-ns`, `shadow-gpu-ns` and `gpu-pacing-ns` atomically from the
  same completed frame under lock (delayed by in-flight frames when pipelined).
  `drain-completed-frames` returns exact per-frame `CompletedFrameInfo` records (`frame-id`,
  `gpu-ns`, `shadow-gpu-ns`, `gpu-start-ns`, `gpu-end-ns`, `completed-host-ns`).
- **Instance `Table` zero-copy mutation contract**:
  - Static page-aligned (`>= 16 KB`) tables stay zero-copy across pipelined frames with zero uploads.
  - Swapping tables (`batch.rows = next-table`) or growing an `Arena` table stays zero-copy and
    race-free: GC pins keep collector-backed tables alive until completion, and Arena pins keep
    prior arena storage intact even if the old arena is released, reset, rewound or reclaims a
    dedicated block while a frame is in flight.
  - Sub-page tables (`< 16 KB`) and small `Scene.mesh-instances` tables use ringed copy buffers,
    uploading only on revision change. Large (`>= 16 KB`) `Scene.mesh-instances` tables are wrapped
    zero-copy and guarded by `ForwardRenderer.prepare-settle`, which fences before `Scene.settle()`
    writes to them while frames are in flight.
  - In-place mutations to a large zero-copy table become visible on the next frame. Callers that
    require strict isolation before the first in-place mutation should call `wait-idle` or swap
    tables. A lone edit in pipelined mode keeps the table zero-copy and fences only on the in-flight
    frame that read that table (avoiding large copy allocations on occasional edits). Only when a
    table of at most 16 MiB total column bytes changes on consecutive frames does `ForwardRenderer`
    promote it to ringed copy buffers for tear-free updates without stalling, demoting back to
    zero-copy after `max-frames-in-flight + 1` unchanged frames. Tables above 16 MiB never promote
    to copies and should swap tables or fence with `wait-idle` if updated continuously.
  - Synchronous mode (`wait-for-gpu = true`) completes before `render` returns, keeping in-place
    mutations zero-copy and race-free.
- `brix/stdlib/graphics3d/tests/pipelined-frames.bx` checks pixel equality between synchronous and
  pipelined renders across orbits, cull skips, edits and shadow toggles, bounded in-flight counts
  and completion timestamps, lone-edit fencing vs consecutive-edit copy promotion/demotion, table
  swaps, closing scenes/meshes/arenas with frames in flight, and in-flight GC pinning.
