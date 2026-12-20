# Physically Based Atmosphere Model (`graphics3d`)

Import `/graphics3d` (or `/graphics3d/atmosphere`) for the renderer-agnostic CPU atmosphere model
used by both the real-time forward renderer and the path tracer.

## Units And Working Color Space

- **Working color space:** linear Display P3 (D65 white point), with luminance weights
  `Y = 0.2289745641 * R + 0.6917385218 * G + 0.0792869141 * B`.
- **Photometric units:** direct sun and diffuse sky irradiance are in `Lux` (`lm/m²`, per linear
  Display P3 channel so `dot(rgb, Y)` gives scalar lux); sky and sun-disk radiance are in `Nits`
  (`cd/m²`).
- **Coordinate frame:** right-handed, Z-up (`+X` east, `+Y` north, `+Z` up). `Sun.azimuth` is
  clockwise from north (`0°` north, `90°` east, `180°` south, `270°` west) and `Sun.elevation` is
  measured above the horizon (`0°` horizon, `90°` zenith).

## Inputs

```text
(call Sun (:azimuth 250°) (:elevation 18°) (:illuminance 128000lux) (:angular-diameter 0.533°))
(call Atmosphere (:visibility 25km) (:ground-albedo (call RGBA 0.584 0.584 0.584 1.0)))
```

- `Sun`: extraterrestrial solar illuminance above the atmosphere (default `128,000 lux`), sun
  direction (`azimuth`, `elevation`), and apparent `angular-diameter` (`0.533°`, solid angle
  `6.79e-5 sr`). `Scene.sun` defaults to `(call Sun)`.
- `Atmosphere`: sea-level meteorological optical range `visibility` (WMO 5% contrast Koschmieder
  relation, `beta_ext(0, 550 nm) = ln(20) / visibility`), sRGB `ground-albedo` (converted to
  linear Display P3; default `0.584` sRGB ≈ `0.30` linear), and optional `GroundFog`. `Scene.sky`
  takes `(? Atmosphere)` (default `null`).

## Optical Model

Spherical-shell Earth atmosphere (`R_e = 6,360 km`, top at `100 km`) with three constituents:

- **Rayleigh scattering:** exponential density, scale height `8 km`, spectrally calibrated linear
  Display P3 sea-level scattering `(6.824, 11.703, 26.321) × 10⁻⁶ m⁻¹`.
- **Mie aerosols:** exponential density, scale height `1.2 km`, extinction derived from
  `visibility` minus photopic Rayleigh (`1.162 × 10⁻⁵ m⁻¹`), single-scattering albedo `0.90`,
  Cornette-Shanks phase function with asymmetry `g = 0.76`.
- **Ozone absorption (Chappuis band, 300 DU):** tent profile centered at `25 km` altitude with
  `15 km` half-width, linear Display P3 peak absorption `(2.489, 1.724, 0.099) × 10⁻⁶ m⁻¹`.

Single scattering is integrated with quadratic step spacing and exact per-segment exponential
integration; infinite-order approximate multiple scattering follows Hillaire (2020) via a
`32 × 32` LUT (`Psi_ms(h, mu_s) = L_2nd / (1 - f_ms)` including ground bounce) backed by a
`64 × 32` Bruneton horizon-mapped transmittance LUT.

## Sky Luminance Table Parameterization (`SkyTable`)

`SkyTable` stores a compact `96 × 64` flat row-major `(of Array Vec4)` (`6,144` texels,
`98,304` bytes in RGBA32F, linear Display P3 nits in `.xyz`, `1.0` in `.w`) ready for GPU upload:

- **Horizontal axis (`u`, width `96`):** sun-relative half-azimuth `delta_phi ∈ [0, pi]`, exploiting
  mirror symmetry across the sun's vertical plane:
  - `sun_horiz = (sin(sun_azimuth), cos(sun_azimuth))`
  - `cos_rel = clamp(dot(dir.xy, sun_horiz) / length(dir.xy), -1, 1)` (or `1` when `length(dir.xy) <= 1e-6`)
  - `u = acos(cos_rel) / pi`
- **Vertical axis (`v`, height `64`):** signed square-root elevation packing around the horizon
  (`v = 0.5`) for sub-tenth-degree horizon resolution:
  - `el = asin(clamp(dir.z, -1, 1)) ∈ [-pi/2, +pi/2]`
  - `v = 0.5 + 0.5 * sign(el) * sqrt(abs(el) / (pi / 2))`
  - Inverse: `t = 2 * v - 1`, `el = sign(t) * t² * (pi / 2)`.
- **Texel centers & hemisphere clamping:** texel `(ix, iy)` sits at `((ix + 0.5) / 96, (iy + 0.5) / 64)`.
  Rows `0..31` hold below-horizon ground bounce with sea-level atmospheric haze; rows `32..63` hold
  above-horizon sky luminance (excluding the direct sun disk). When sampling with linear filtering,
  clamp `v` to `[32.5/64, 63.5/64]` for `dir.z >= 0` and `[0.5/64, 31.5/64]` for `dir.z < 0` to avoid
  bleeding across the horizon.

The exact same mapping is exposed by `sky-direction-to-uv`, `sky-uv-to-direction`,
`SkyTable.sample`, and `SkyTable.sample-sky-only`.

## Spherical Harmonics Ambient (`SkyIrradianceSH`)

`AtmosphereModel.irradiance` stores 9 real orthonormal L2 spherical-harmonic irradiance coefficients
(`c0..c8`, convolved with clamped-cosine weights `A0 = pi`, `A1 = 2*pi/3`, `A2 = pi/4`) in linear
Display P3 lux per channel, projected over the full sphere (`SkyTable`) in the sun-aligned frame and
rotated analytically about Z by `sun.azimuth`.

- `evaluate(normal)` returns linear Display P3 irradiance in lux per channel.
- `evaluate-lux(normal)` returns scalar photometric illuminance in `Lux`.
- `evaluate-diffuse-nits(normal)` divides by `pi`, ready to multiply by linear P3 albedo for
  Lambertian ambient luminance in nits.

## Analytic Aerial Perspective (`AerialPerspective`)

`AtmosphereModel.aerial-perspective(direction, distance, origin-altitude)` returns an
`AerialPerspective` pair `(transmittance, sky-color)`:

- `transmittance` integrates the exponential Rayleigh and Mie slabs (plus ozone above `10 km`)
  analytically along the ray segment from `origin-altitude`.
- `sky-color` samples `SkyTable.sample-sky-only(direction)` (clamped above the horizon so downward
  views haze toward horizon sky rather than dark ground).
- `apply(surface-luminance)` computes `surface-luminance * transmittance + (1 - transmittance) * sky-color`.

## Incremental Caching And Budget

`AtmosphereModel.update(sun, atmosphere)` avoids redundant work:

- Unchanged inputs: no-op (`false`).
- Azimuth-only change: rotates SH and updates `SkyTable.sun-azimuth` only (no table rebuild).
- Sun elevation or illuminance change: rebuilds only the sky table and SH (`for-all` widened,
  under `0.5 ms` on Apple Silicon against the `2 ms` budget).
- Atmosphere visibility or ground-albedo change: rebuilds the needed atmosphere LUTs plus sky and SH.
