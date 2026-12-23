# Water (`graphics3d`)

Import `/graphics3d` (or `/graphics3d/water`) for ponds, pools, and lakes. `SurfaceStyle.water`
turns a mesh into a see-through water surface with moving ripples, reflections of the sky, and a sun
glint. The mesh itself never moves, and no textures are needed.

```text
(<> MeshNode
  (= mesh pond-surface)
  (= water (call WaterSurface (:clarity 1.2meters) (:ripple-size 0.6meters)))
)
```

`water` is inherited like the other surface styles, and works on `MeshNode` and on `Instances` of a
`Mesh` or `MeshLevels`. Plants ignore it.

## Depth

Water shows its bed through the shallows and hides it where it is deep, so each vertex says how deep
the water under it is:

- `uv.x` of the mesh is the depth in meters, measured straight down to the bed. Values under `0`
  count as `0`. Extend the mesh a little past the shoreline and give those vertices `0`, or stop it
  at the shore; either way the water fades out where the depth reaches `0`.
- `WaterSurface.depth` sets one depth for the whole surface and ignores `uv.x`. Use it with
  `plane-mesh`, whose `uv.x` runs from `0` to `1`.
- A mesh whose `uv.x` is `0` everywhere is drawn as if it were `1meters` deep.

Depth is interpolated between vertices, so a finer mesh follows the bed more closely. A few vertices
per meter near the shore are enough.

## WaterSurface

| Property | Default | Meaning |
| --- | ---: | --- |
| `shallow-color` | pale green | Color the water scatters where it is thin |
| `deep-color` | dark teal | Color the water scatters where the bed is hidden |
| `clarity` | `1.6meters` | Depth that hides 95% of the bed when looking straight down |
| `depth` | `null` | One depth for the whole surface, in place of `uv.x` |
| `shore-fade` | `0.06meters` | Depth over which the surface fades in from the shore |
| `roughness` | `0.06` | Sharpness of reflections and the glint, before ripples |
| `ripple-size` | `0.9meters` | Length of the longest ripples; the finest are a tenth of it |
| `ripple-strength` | `1.0` | Steepness of the ripples; `0` is a mirror |
| `ripple-speed` | `1.0` | Speed relative to real ripples of that size |

Vertex colors and instance tints multiply the two water colors. `base-color`, `metalness`, `leaf`,
`detail`, and the style's own `roughness` have no effect on water.

## Animation

Ripples follow `Scene.time` and `Scene.wind`. Advance `time` to move them; a scene whose time stands
still keeps still water, so temporal antialiasing can settle. A stronger wind makes steeper ripples
and lines them up with its direction, and calm air leaves small ones that run every way.

Ripples are placed in world space, so neighboring water meshes join without a seam. Their pattern
repeats every 48 `ripple-size`s. Ripples finer than a pixel turn into roughness, so distant water
grows soft instead of sparkling.

## Rendering And Cost

- Water is drawn after everything else in the main pass, sky included. It tests depth and does not
  write it, so depth of field and ambient occlusion see the bed.
- Water receives sun shadows and never casts them, whatever `casts-shadows` says.
- Ambient occlusion darkens only the share of the bed that shows through the water.
- Reflections hold the sky and the sun, not nearby objects, and the bed is not bent by refraction.
  Without a `sky`, water keeps its color, depth, and glint, and reflects nothing else.
- Water surfaces are not sorted. Where two overlap on screen, the one later in the scene is drawn on
  top.
- On an Apple M5 Max at 1920x1200, a pond took 0.08 to 0.12 ms, and 0.18 to 0.21 ms when it filled
  most of the frame, with 1x to 4x MSAA.

`WaterSurface` is an immutable value, so change it by assigning a new one.
