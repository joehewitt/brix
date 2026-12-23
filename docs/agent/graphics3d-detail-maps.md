# Detail Maps (`graphics3d`)

Import `/graphics3d` (or `/graphics3d/detail-map`) for tileable close-up surface detail: color
variation, relief, and roughness that the renderer projects in world space. Meshes, instances, and
terrain share one asset type, and none of them needs UVs.

## Building A Map

A `DetailMap` holds from 1 to 64 `DetailSurface`s of one power-of-two size (4 to 2048). It is
immutable, so build it once and share it between every surface that uses it.

```text
(let map
  (call DetailMap
    (list
      (call (. (call (. DetailSurface sampled) 512 0.02f32 (=> (u v) (call grass u v))) even-out) 8)
      (call (. DetailSurface from-pixels) 512 stone-albedo-height stone-normal-roughness)
    )
  )
)
```

- `DetailSurface.sampled(size, relief, sampler)` calls `sampler(u, v)` at each texel center and
  takes a `DetailTexel`: linear `albedo`, `height` in `0..1`, and `roughness`. `relief` is the
  height of `1.0` as a fraction of the tile's width; surface slopes come from it.
- `DetailSurface.from-pixels(size, albedo-height, normal-roughness)` takes two RGBA8 pictures: sRGB
  albedo with height in alpha, and a tangent normal in red and green with roughness in blue. Row 0
  is `v = 0` and green points along increasing `v`, so flip the green of a map drawn the other way.
- `surface.even-out(cells, amount)` removes color and height patches broader than `1 / cells` of the
  tile. Use it on ground seen from above, where such patches show up as a grid. Skip it for
  patterns such as masonry whose broad variation matters.
- `tile-noise`, `tile-fractal-noise`, and `tile-cells` are noise functions that wrap at the tile's
  edges. Every other pattern given to `sampled` must wrap by itself.

Construction averages the whole mip chain on the CPU. Slopes too fine for a mip become roughness, so
bumpy surfaces turn matte with distance rather than sparkle. A map takes
`size * size * 4/3 * 8` bytes per surface (`memory-bytes`); a 512 surface is about 2.8 MB.

## Layers

`DetailLayer` says how one surface of a map is applied:

| Property | Default | Meaning |
| --- | ---: | --- |
| `surface` | `0` | Index of the surface in the map |
| `tile-size` | `1meters` | World width of one tile |
| `albedo` | `1.0` | Strength of the color variation |
| `normal` | `1.0` | Strength of the relief |
| `roughness` | `1.0` | Mix from the material's roughness to the surface's |
| `tint` | `0.0` | Mix from the material's color to the surface's own mean color |

Color varies around the material's color: a surface's texels are divided by their mean, so at
`tint = 0` the average color stays what `base-color`, vertex colors, instance tints, or the
terrain's `color-sampler` give.

## Meshes And Instances

`SurfaceStyle.detail` takes a `SurfaceDetail`, and is inherited like the other surface styles:

```text
(<> Instances
  (= mesh rock)
  (= rows rocks)
  (= detail (call SurfaceDetail map (call DetailLayer 1 1.3meters)))
)
```

The projection is triplanar in world space, so detail lines up across neighboring meshes and does
not follow a mesh that moves. Give it to things that stand still. On plants it applies to wood and
never to leaves.

## Terrain

`TerrainPatches.materials` takes a `TerrainMaterials`: a map, from 1 to 4 layers, and `blend-depth`.
`TerrainField`'s `material-sampler` gives the weight of each layer at a cell, in layer order. It has
the same arguments as `color-sampler`, and its result need not add up to one.

```text
(let field (call (. TerrainField create) sources null null config color-at weights-at))
(<> TerrainPatches
  (= field field)
  (= materials (call TerrainMaterials map (list (call DetailLayer 0 1.1meters) (call DetailLayer 1 0.9meters))))
)
```

- Where weights cross, the higher texel wins, so gravel gives way to grass between its stones.
  `blend-depth` is how much height difference the two layers share: small values cut a hard edge,
  and `1.0` is close to a plain mix.
- A field without a `material-sampler` shows the first layer everywhere.
- `field.set-material-sampler(sampler)` replaces the sampler and refreshes every level.
- Give layers some `tint` when the `color-sampler` is blurry at borders, so each side keeps its
  color.
- Terrain ignores `detail`, and steep ground is projected triplanar like a mesh.

## Rendering And Cost

- Each map becomes two mipped RGBA8 texture arrays, sampled with 8x anisotropic filtering. The
  renderer uploads a map the first time it is drawn and releases it after 600 frames without use.
- Detail fades out between 12 and 3 pixels per tile. Past that nothing is sampled, and the layer's
  mean color, mean roughness, and far roughness remain.
- Detail is a separate shader variant. Draws and terrain without it use the same shaders, bindings,
  and uploads as before.
- On a 4x MSAA target, four terrain layers with triplanar banks took 0.05 to 0.21 ms at 1600x900 and
  0.09 to 0.38 ms at 2560x1440. Detail on 46 rocks, a wall, and a building took under 0.04 ms.
