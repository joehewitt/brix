# Leaf Optics And Shared Thin-Slab BSDF (`graphics3d`)

Import `/graphics3d` (or `/graphics3d/leaf-optics`) to derive physically based leaf optical
properties from botanical traits via PROSPECT-D (with PROSPECT-PRO protein and carbon-based
constituent support) or from measured reflectance and transmittance spectra. All calculations run
on the CPU once per taxon and keep the 31-band visible spectra (400–700 nm at 10 nm) alongside
reduced linear Display P3 RGB values so both the real-time rasterizer and a spectral or RGB path
tracer share one material definition.

## Data Model

### `LeafTraits` and `LeafFaceTraits`

`LeafTraits` holds botanical inputs following PROSPECT-D and PROSPECT-PRO:

| Property | Type | Default | Meaning and units |
| --- | --- | ---: | --- |
| `structure` | `F64` | `1.5` | Mesophyll structure parameter $N \ge 1$ (effective compact layers) |
| `chlorophyll` | `F64` | `40.0` | Chlorophyll $a + b$ content ($\mu\text{g}\cdot\text{cm}^{-2}$) |
| `carotenoids` | `F64` | `8.0` | Carotenoid content ($\mu\text{g}\cdot\text{cm}^{-2}$) |
| `anthocyanins` | `F64` | `0.0` | Anthocyanin content ($\mu\text{g}\cdot\text{cm}^{-2}$) |
| `brown-pigments` | `F64` | `0.0` | Senescent brown pigments (arbitrary units) |
| `water` | `F64` | `0.01` | Equivalent water thickness ($\text{g}\cdot\text{cm}^{-2}$, i.e., cm) |
| `dry-matter` | `F64` | `0.008` | Leaf mass per area, LMA ($\text{g}\cdot\text{cm}^{-2}$); ignored when `proteins > 0` or `carbon-constituents > 0` |
| `thickness` | `Micrometers` | `200µm` | Physical blade thickness |
| `front` | `LeafFaceTraits` | `(0.30, 0, 0)` | Adaxial (upper) face `roughness`, `wax`, `hairs` |
| `back` | `LeafFaceTraits` | `(0.55, 0, 0)` | Abaxial (lower) face `roughness`, `wax`, `hairs` |
| `proteins` | `F64` | `0.0` | PROSPECT-PRO protein content ($\text{g}\cdot\text{cm}^{-2}$) |
| `carbon-constituents` | `F64` | `0.0` | PROSPECT-PRO non-protein carbon-based constituents ($\text{g}\cdot\text{cm}^{-2}$) |

Per-face `LeafFaceTraits` fields are dimensionless: `roughness` in $[0.04, 1]$, epicuticular `wax`
cover in $[0, 1]$, and trichome `hairs` density in $[0, 1]$.

### `LeafOptics`, `LeafFaceOptics`, and `LeafSpectrum`

`LeafOptics` is the renderer-facing value type produced by `LeafOptics.from-traits` or
`LeafOptics.from-spectra`:

- `front-reflectance`, `back-reflectance`, `transmittance`: total directional-hemispherical
  reflectance and transmittance reduced to linear Display P3 RGB under CIE D65 (`Vec3`).
- `front-reflectance-spectrum`, `back-reflectance-spectrum`, `transmittance-spectrum`: full
  31-band `LeafSpectrum` values at 400–700 nm in 10 nm steps (`leaf-spectrum-count = 31`).
- `front`, `back`: `LeafFaceOptics` with `cuticle-ior`, `roughness`, and `hair-sheen`, plus
  `specular-f0` and `specular-albedo`.
- `thickness`: `Micrometers`.
- `front-diffuse-reflectance`, `back-diffuse-reflectance`, `body-transmittance` (and their
  `-spectrum` counterparts): diffuse body terms with the cuticle specular albedo subtracted for
  the shared thin-slab BSDF below.

```text
(let oak (call (. LeafOptics from-traits)
  (call LeafTraits
    (:structure 1.7)
    (:chlorophyll 45.0)
    (:carotenoids 9.0)
    (:thickness 220µm)
    (:front (call LeafFaceTraits 0.28 0.05 0.0))
    (:back (call LeafFaceTraits 0.62 0.15 0.25))
  )
))
```

## PROSPECT-D / PROSPECT-PRO Simulation And Per-Face Layering

1. **Bare-leaf simulation (`prospect-simulate`):** Evaluates the Allen (1969, 1970) generalized
   plate model with Stern (1964) / Allen (1973) dielectric interface transmissivity
   (`prospect-calctav`), the order-1 exponential integral $E_1(k)$ (`prospect-expint-e1`), and
   Stokes (1862) $N$-layer composition at 400, 410, …, 700 nm using the `dataSpec_PRO.txt`
   refractive index and specific absorption coefficients. Following PROSPECT-PRO, setting either
   `proteins > 0` or `carbon-constituents > 0` supersedes `dry-matter` (`LMA = 0`).
2. **Per-face wax and hairs:** PROSPECT produces one reflectance $R_0(\lambda)$ for both faces.
   When `wax = 0` on both faces, `front-reflectance-spectrum` and `back-reflectance-spectrum`
   equal $R_0(\lambda)$ and `transmittance-spectrum` equals $T_0(\lambda)$ identically, even when
   `hairs > 0`. Non-zero `wax` raises `cuticle-ior` above `leaf-cuticle-base-ior` (the D65
   luminance-weighted mean of $n(\lambda)$, $\approx 1.4709$) by $0.07 \cdot \text{wax}$ and adds
   a blue-biased glaucous Mie surface scatter $r_w(\lambda) = \tau_w / (1 + \tau_w)$, where
   $\tau_w = w\,(0.25 + 0.75\,w)\bigl(0.015 + 0.48 / (1 + (\max(\lambda, 455)/515)^6)\bigr)$.
   The lossless wax reflectance $r_w(\lambda)$ is composed above the front and back faces via
   exact 3-layer Stokes adding, preserving optical reciprocity
   ($T_{\text{front}\to\text{back}} = T_{\text{back}\to\text{front}}$) and strict energy
   conservation ($R_{\text{front}} + T \le 1$ and $R_{\text{back}} + T \le 1$) at every wavelength.
   Non-zero `hairs` sets `hair-sheen` on `LeafFaceOptics` so trichome scattering is evaluated
   once by the Charlie sheen lobe in the thin-slab BSDF without being baked into the diffuse
   spectrum.
3. **Measured spectra (`LeafOptics.from-spectra`):** Accepts 31-band `LeafSpectrum` values (or
   arbitrary wavelength grids resampled with `LeafSpectrum.from-wavelengths`). If
   `back-reflectance` is omitted (`null`), the front spectrum is mirrored. Any band where
   $\max(R_{\text{front}}, R_{\text{back}}) + T > 1$ is scaled proportionally so energy conservation
   always holds.
4. **Colored top faces (`LeafOptics.with-front-color`):** Returns the same leaf with its front
   diffuse reflectance replaced by a linear Display P3 color, spread over the spectrum by
   `LeafSpectrum.from-display-p3`. The back reflectance and both faces' cuticle, roughness and
   hairs stay. Transmittance is multiplied by $\sqrt{\rho_{\text{new}} / \rho_{\text{old}}}$ per
   band and capped so that $R + T \le 0.97 + 0.03\,R$ on both faces.

## Spectral Reduction To Linear Display P3

`LeafSpectrum.to-xyz` integrates the 31-band spectrum against the CIE 1931 2° Standard Observer
($\bar{x}, \bar{y}, \bar{z}$) under CIE Standard Illuminant D65, scaled per channel so a flat unit
spectrum $R(\lambda) \equiv 1$ maps to the exact D65 whitepoint $(X_{\text{D65}}, 1, Z_{\text{D65}})$
for $(x, y) = (0.3127, 0.3290)$. `LeafSpectrum.to-display-p3` multiplies by the Display P3 matrix
for primaries $(0.680, 0.320)$, $(0.265, 0.690)$, $(0.150, 0.060)$ and clamps negative out-of-gamut
channels to `0`. A flat spectrum $R(\lambda) \equiv c \ge 0$ reduces exactly to linear Display P3
$(c, c, c)$.

`LeafSpectrum.from-display-p3` goes the other way: it mixes three smooth bands, split at 480–510 nm
and 575–605 nm, so that the spectrum reduces back to the given color. Bands are clamped to
$[0, 1]$, so very bright, saturated colors come back slightly muted.

## Shared Thin-Slab BSDF Definition

The real-time raster shader and the path tracer share one thin-walled, two-sided BSDF evaluated
from the top down. Let $\mathbf{n}$ be the geometric/shading normal of the front (adaxial) face,
$\omega_o$ the outgoing (view) direction pointing away from the surface, and $\omega_i$ the
incident (light) direction pointing away from the surface.

### Facing-Side Selection

- If $\omega_o \cdot \mathbf{n} \ge 0$, the facing side is `front` with $\mathbf{n}_f = \mathbf{n}$,
  and the opposite side is `back`.
- Otherwise, the facing side is `back` with $\mathbf{n}_f = -\mathbf{n}$, and the opposite side is
  `front`.
- Define $\mu_o = \omega_o \cdot \mathbf{n}_f > 0$ and $\mu_i = \omega_i \cdot \mathbf{n}_f$.
  $\mu_i > 0$ is the reflection hemisphere; $\mu_i < 0$ is the transmission hemisphere with
  $|\mu_i| = -\mu_i > 0$.

### Subtracting The Cuticle Specular Albedo

PROSPECT's directional-hemispherical reflectance $R_{\text{total}}$ (and integrating-sphere
measurements at near-normal incidence) already include specular reflection from the cuticle. To
avoid double-counting surface reflection when layering a specular cuticle above the diffuse
mesophyll, define each face's reference specular albedo from its cuticle IOR $n_c$:

$$F_0 = \left(\frac{n_c - 1}{n_c + 1}\right)^2, \qquad r_{\text{spec}} = F_0$$

The diffuse body reflection albedos and shared body transmission albedo are then:

$$\rho_{\text{front}} = \operatorname{clamp}\!\left(\frac{R_{\text{front}} - r_{\text{spec},f}}{1 - r_{\text{spec},f}},\, 0,\, 1\right), \qquad \rho_{\text{back}} = \operatorname{clamp}\!\left(\frac{R_{\text{back}} - r_{\text{spec},b}}{1 - r_{\text{spec},b}},\, 0,\, 1\right)$$

$$\tau_{\text{body}} = \operatorname{clamp}\!\left(\frac{T}{\sqrt{(1 - r_{\text{spec},f})(1 - r_{\text{spec},b})}},\, 0,\, \min(1 - \rho_{\text{front}},\, 1 - \rho_{\text{back}})\right)$$

This guarantees $\rho_{\text{front}} + \tau_{\text{body}} \le 1$ and
$\rho_{\text{back}} + \tau_{\text{body}} \le 1$ at every wavelength and in RGB. `LeafOptics`
exposes these directly as `front-diffuse-reflectance`, `back-diffuse-reflectance`, and
`body-transmittance` (plus their `-spectrum` getters).

### Three Stacked Layers

For facing face parameters $(n_c, r_c, s_h)$ and opposite face parameters $(n_{c,\text{opp}},
r_{c,\text{opp}}, s_{h,\text{opp}})$:

1. **Hair sheen lobe (optional, active when $s_h > 0$, reflection hemisphere only):**
   Achromatic Charlie microcylinder sheen (Estevez & Kulla, 2017) with trichome roughness
   $\alpha_s = 0.55$, half-vector $\mathbf{h} = \operatorname{normalize}(\omega_o + \omega_i)$,
   and $\sin\theta_h = \sqrt{\max(0,\, 1 - (\mathbf{n}_f \cdot \mathbf{h})^2)}$:

   $$D_{\text{sheen}}(\mathbf{h}) = \frac{(2 + 1/\alpha_s)\,(\sin\theta_h)^{1/\alpha_s}}{2\pi}, \qquad f_{\text{hair}}(\omega_o, \omega_i) = s_h\,\frac{D_{\text{sheen}}(\mathbf{h})\,V_{\text{sheen}}(\mu_o, \mu_i)}{4}$$

   with Charlie visibility $V_{\text{sheen}}$ and directional albedo $E_h(\mu) \in [0, 1]$. Let
   $t_{\text{hair}}(\mu, s) = 1 - s\,E_h(\mu)$.

2. **Rough dielectric cuticle (reflection hemisphere only):**
   Isotropic GGX microfacet BRDF with $\alpha_c = r_c^2$, height-correlated Smith masking-shadowing
   $G_2(\mu_o, \mu_i; \alpha_c)$, and Schlick Fresnel $F(\omega_o \cdot \mathbf{h}) = F_0 + (1 - F_0)(1 - \omega_o \cdot \mathbf{h})^5$:

   $$f_{\text{cuticle}}(\omega_o, \omega_i) = \frac{D_{\text{GGX}}(\mathbf{n}_f \cdot \mathbf{h}; \alpha_c)\,G_2(\mu_o, \mu_i; \alpha_c)\,F(\omega_o \cdot \mathbf{h})}{4\,\mu_o\,\mu_i}$$

   Let $E_c(\mu; F_0, \alpha_c) \in [0, 1]$ be the directional-hemispherical albedo of the cuticle
   lobe, $\bar{E}_c = 2 \int_0^1 E_c(\mu; F_0, \alpha_c)\,\mu\,d\mu$ its hemispherical average,
   and $t_{\text{cut}}(\mu) = 1 - E_c(\mu; F_0, \alpha_c)$.

3. **Diffuse body (reflection and transmission hemispheres):**
   - **Reflection ($\mu_i > 0$):**

     $$f_R(\omega_o, \omega_i) = f_{\text{hair}}(\omega_o, \omega_i) + \min\!\bigl(t_{\text{hair}}(\mu_o, s_h),\, t_{\text{hair}}(\mu_i, s_h)\bigr)\,\left[f_{\text{cuticle}}(\omega_o, \omega_i) + \frac{\rho_{\text{face}}}{\pi}\,\frac{t_{\text{cut}}(\mu_o)\,t_{\text{cut}}(\mu_i)}{1 - \bar{E}_c}\right]$$

   - **Transmission ($\mu_i < 0$):**

     $$f_T(\omega_o, \omega_i) = t_{\text{hair}}(\mu_o, s_h)\,t_{\text{hair}}(|\mu_i|, s_{h,\text{opp}})\,\frac{\tau_{\text{body}}}{\pi}\,\frac{t_{\text{cut},\text{face}}(\mu_o)\,t_{\text{cut},\text{opp}}(|\mu_i|)}{\max(1 - \bar{E}_{c,\text{face}},\, 1 - \bar{E}_{c,\text{opp}})}$$

### Reciprocity, Energy Conservation, And Renderer Mapping

- **Helmholtz reciprocity:** Every factor in $f_R$ is symmetric in $(\omega_o, \omega_i)$, and
  every factor in $f_T$ is symmetric under swapping $(\omega_o, \text{face}) \leftrightarrow
  (\omega_i, \text{opp})$.
- **Energy conservation:** Integrating $f_R(\omega_o, \omega_i)\,\mu_i$ over $\Omega^+$ and
  $f_T(\omega_o, \omega_i)\,|\mu_i|$ over $\Omega^-$ yields total directional-hemispherical
  scattering bounded above by
  $s_h E_h(\mu_o) + (1 - s_h E_h(\mu_o))\,[E_c(\mu_o) + (1 - E_c(\mu_o))(\rho_{\text{face}} + \tau_{\text{body}})] \le 1$
  for every view angle $\mu_o \in (0, 1]$ and every wavelength or RGB channel.
- **Raster shader:** Evaluates $f_R$ and $f_T$ directly in linear Display P3 RGB using
  `front-diffuse-reflectance`, `back-diffuse-reflectance`, `body-transmittance`, and the facing
  face's `cuticle-ior`, `roughness`, and `hair-sheen`. Per-instance tint scales the diffuse body
  terms ($\rho_{\text{face}}, \tau_{\text{body}}$) without tinting the achromatic dielectric cuticle
  or trichome sheen. Directional albedo $E_c(\mu; F_0, \alpha_c)$ and $E_h(\mu)$ use a small
  precomputed LUT or analytic fit; ambient sky SH irradiance integrates against the hemispherical
  albedos.
- **Path tracer:** Uses the identical $f_R$ and $f_T$ equations, sampling either the 31-band
  spectra (`front-diffuse-spectrum`, `back-diffuse-spectrum`, `body-transmittance-spectrum`) or
  linear Display P3 RGB with a 3-lobe importance-sampling mixture (hair sheen, GGX VNDF cuticle,
  and cosine-weighted hemisphere split between reflection $\rho_{\text{face}}$ and transmission
  $\tau_{\text{body}}$).
- **Blade thickness:** The slab evaluates as geometrically thin (single-surface normal flip or
  matched double-sided leaf faces from `plants.bx`); `thickness` (`Micrometers`) is preserved on
  `LeafOptics` for shadow offsets and future subsurface/path-tracer extensions.

## Verification

`brix/stdlib/graphics3d/tests/leaf-optics.bx` checks:

- `prospect-expint-e1` and `prospect-calctav` against 50-digit reference values;
- `LeafOptics.from-traits` against official PROSPECT-D and PROSPECT-PRO reference vectors generated
  from `prospect` v1.7.0 `dataSpec_PRO.txt` (default green, anthocyanin+brown, PROSPECT-PRO
  protein/CBC override, and single-plate $N = 1$);
- $R + T \le 1$ (and diffuse body $\rho + \tau \le 1$) at every wavelength across specimens, plus
  exact $R + T = 1$ at zero absorption;
- strict chlorophyll monotonicity (higher chlorophyll lowers 550 nm and Display P3 green
  reflectance) and anthocyanin red-to-green shift;
- flat spectra reducing to exact neutral Display P3 RGB and CIE D65 XYZ whitepoint;
- per-face wax/hair asymmetry, `LeafOptics.from-spectra` preservation and energy-conserving
  clamping, `LeafSpectrum.from-wavelengths` resampling, and value equality.

## License And Citations

The PROSPECT optical constants in `brix/stdlib/graphics3d/prospect-data.bx` are derived from
`dataSpec_PRO.txt` in `prospect` v1.7.0 (`https://gitlab.com/jbferet/prospect`), Copyright (c)
2020-present Jean-Baptiste Féret, distributed under the MIT License (full text in
`brix/stdlib/graphics3d/PROSPECT-LICENSE.txt`).

- Féret, J.-B., Gitelson, A. A., Noble, S. D., & Jacquemoud, S. (2017). *PROSPECT-D: Towards
  modeling leaf optical properties through a complete lifecycle*. Remote Sensing of Environment,
  193, 204–215. `https://doi.org/10.1016/j.rse.2017.03.004`
- Féret, J.-B., Berger, K., de Boissieu, F., & Malenovský, Z. (2021). *PROSPECT-PRO for estimating
  content of nitrogen-containing leaf proteins and other carbon-based constituents*. Remote Sensing
  of Environment, 252, 112173. `https://doi.org/10.1016/j.rse.2020.112173`
- Féret, J.-B., & de Boissieu, F. (2024). *prospect: an R package to link leaf optical properties
  with their chemical and structural properties with the leaf model PROSPECT*. Journal of Open
  Source Software, 9(94), 6027. `https://doi.org/10.21105/joss.06027`
