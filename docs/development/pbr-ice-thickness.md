# Ice thickness

TruePBR ice separates surface relief from bulk optical thickness. Surface parallax
follows the ordinary view ray. At transmission weight 1 the material has no
diffuse backing layer: light comes from volume scattering and transmission. At
lower weights the base texture colors the opaque surface share.

By default, bulk thickness is the material's depth in metres, multiplied by
feature texture 0 alpha when that texture exists. The surface height map does
not change bulk thickness. Beer-Lambert attenuation controls how much light
passes through; there is no additional arbitrary thickness cutoff.

## Geometry bake

Static SE/AE meshes can opt into geometry-dependent thickness by attaching a
`NiFloatsExtraData` named `PBRIceThickness` to their `BSLightingShaderProperty`,
alongside `PBRIce`. Each group of four floats contains local vertex position
`x, y, z` and positive thickness in **game units**. Include all vertex positions
of the shapes using that property. No vertex colors or alpha channels change.

The loader validates finite values, positive bounded depths, a multiple of four
values, and at most 65,535 samples. Samples are welded by exact position and
placed in a table that guarantees lookup in at most eight probes. Material
hashing includes the data checksum, and material copies share the table.

The table uploads once on the rendering thread as an immutable structured
buffer, named `TruePBR::IceVertexThickness`. It uses **vertex-stage t21**; the ice
energy LUT uses **pixel-stage t21**, a separate D3D11 binding. A per-draw flag at
bit 11 of `ExtraFeatureDescriptor` enables lookup for ice. The vertex shader
scales the measured thickness by the instance's uniform world scale and
interpolates it at `TEXCOORD13`. It does not use `SV_VertexID`, so shared buffer
offsets and base-vertex indices do not affect the lookup. Baked thickness takes
precedence over material depth. With a valid bake, feature texture 0 alpha scales
the volume's absorption and scattering as relative optical density, retaining
authored clear/cloudy regions without altering the measured mesh thickness.
Missing data or an upload failure falls back to the ordinary material thickness
path, where alpha scales depth instead. The mask is applied only once.

Lighting vertex shaders are shared: `State::ModifyShaderLookup` removes
`TruePbr` from their descriptor. The shared vertex shader must always export
and initialize `TEXCOORD13`, including when `TRUE_PBR` is absent. The pixel
shader accepts interpolated thickness only when the per-draw baked-data flag
is set and the value is positive and finite. An empty lookup buffer also falls
back safely. Test the actual stage pairing with:

```text
python -m unittest discover -s tools/tests -p test_lighting_stage_interface.py -v
```

This check requires Windows SDK FXC (or an `FXC` environment override) and
compares optimized VS outputs against used PBR PS inputs for forward and
deferred geometry permutations, with and without ice.

Ice has its own pixel shader permutation, `TRUE_PBR_ICE`, so other PBR
materials do not pay for its registers. PBR render passes never use the
vanilla Specular flag, so `GetRenderPasses` reuses it to mark ice materials,
like AnisoLighting marks glints. The pixel shader lookup keeps it for PBR and
maps it to `TRUE_PBR_ICE` instead of `SPECULAR`; the geometry setup hides it
from vanilla code. Without the define, the ice flag masks are zero and every
ice branch compiles out. With it, the masks of the models ice never combines
with (coat, hair and subsurface) are zero instead, so the ice permutation drops
their branches. The light-independent slab terms (single scattering albedo and
the closed-form multiple scattering tail) are computed once per pixel.

This adds one interpolated scalar, one dimension query, and one to eight buffer
reads per **baked ice vertex**, with no additional render pass or per-pixel
geometry lookup. Baked ice also samples the existing alpha mask for optical
density in the pixel shader. Other materials do not enter the lookup branch. The maximum
lookup bound is a limit, not an expected average. Measure GPU cost in game.

The profiler reports ice draws as `TruePBR::Ice`: the per-frame sum of each ice
draw's GPU and CPU time, from the SetupGeometry to the RestoreGeometry of the
Lighting shader. At most 32 ice draws per frame are timed, leaving the shared
timer budget to other passes, so a scene with more ice draws under-reports.
The one-off energy LUT bake appears briefly as `TruePBR::IceEnergyLUT`.

The offline baker requires NumPy:

```text
python tools/bake-ice-thickness.py <source-meshes> <new-output-meshes>
```

It supports little-endian NIF 20.2.0.7, user version 12, Bethesda version 100,
with static BSTriShape ice. It traces an inward ray from each welded vertex
against its shape's triangles, with four nearby rays for missed edges. Open
edge misses are filled from connected measured neighbours. One smoothing step
reduces triangle-scale spikes. A 5 cm minimum avoids zero-length paths.

Disconnected components with no measurable exit fail by default. To explicitly
retain a fallback thickness for those components, use `--open-depth 2` for 2 m.
The report distinguishes those fallbacks from ray measurements. `--resume`
reuses outputs only when both the input and output checksums match the report.

The baker writes a separate mesh tree and `thickness-bake-report.json`; it never
changes source assets. It verifies exact NIF round trips and unchanged geometry
block bytes. Collision, vertex opacity, tint and texture paths remain intact.
Install the baked meshes together with the corresponding DLL and shaders.

## Limits

This is a scalar thickness approximation along the local inward surface normal,
interpolated across triangles. It is suitable for static, uniformly scaled
glacier geometry. It does not trace directional entry/exit paths in game, handle
skinning, merge overlapping placed meshes, or recover unknown geometry behind
open surfaces. Clear transmission still uses ambient/IBL/skylighting; it does
not refract the scene behind the ice. Those are separate rendering changes.

The per-draw permutation buffer must also be bound at **vertex-stage b4**.
A bound thickness SRV alone does not enable the lookup. `BindSharedConstantBuffers`
binds the same permutation buffer used by the pixel stage after renderer resets.

Directional backlighting skips opaque shadow-map visibility: those maps record
the glacier itself as an opaque blocker and suppress the entire wall. With
volumetric shadows, back-lit ice instead measures the sun's path through the
shadow casters, as in translucent shadow maps: the mean depth of the shadow map's
moments stands in for the first caster, and the distance from it to the pixel is
the path. The slab already attenuates the ice depth along the sun direction, so
only the excess applies. Up to the larger of that slab path and 2 m, the excess
attenuates like the ice, absorbing shadow-map filtering and thickness the
scalar bake misses. Beyond it the caster is treated as opaque, reaching full
shadow at twice that distance, so rocks and other meshes in front of the sun
still shadow the backlighting. The path is filtered like the shadow map and
fades out with the cascades. Without volumetric shadows only terrain and cloud
visibility in the directional light color remain. Ordinary surface reflection
retains its usual shadows.

PBR ice also skips opaque screen-space contact shadows. A single visible depth
cannot identify an ice entry/exit pair or distinguish ice from a solid blocker;
applying that mask to the volume darkens silhouettes and transmitted light.
Shadow-map, volumetric sun-path, terrain and cloud visibility remain active.
The exemption applies to the whole ice draw, including its blended snow surface;
other materials retain their screen-space shadows.

Material coefficients must match the geometry scale. The captured glacier has
roughly 42 m median thickness, while the original ice absorption distance and
scattering coefficient are 1 m and 1/m. Most direct transmission then vanishes.
An optional glacier material test uses 20 m absorption distance and 0.02/m
scattering, with unchanged color, transmission weight and measured thickness.
These are an artistic material preset, not global shader multipliers.

## Variation within the ice

The RMAOS green channel controls fissures. Six samples at the authored UV
scale march front to back along the refracted view, at jittered relative depths
that TAA resolves, with strengths falling from 1 at the surface to 0.65 at the
bottom. Each sample is sharpened with `smoothstep(0.25, 0.65, fissures)` at
resolved mips; the transition widens gradually at coarser mips to retain
averaged crack coverage. A step's opacity is
`1 - (1 - fissure)^(1/steps)`, so a solid crack hides the ice behind it while a
uniform fissure field keeps its own strength, as the strongest of the three
fixed planes the march replaced did. Opacities that stacked partial fissures
clouded thin edges and shortened the visible depth. Every camera distance takes
the same steps, so no sampling cutoff changes the material. Unlike the Extended
Materials parallax search for a heightfield's first hit, this accumulates a volume, and stops once little remains visible.
Their refracted offsets can reach eight material reference depths, instead of becoming
constant as soon as the glacier exceeds the reference thickness. Explicit
gradients retain the authored texture footprint as the base: derivatives of the
refracted offset must not smear cracks into streaks. Deeper, cloudier layers
explicitly widen that footprint to soften detail through rough ice, while near
cracks and clear pockets retain sharper detail.

`TruePBR/IceVolume.hlsli` adds continuous world-space clouds, independent of
stretched glacier UVs. Two value-noise samples along the refracted view lie at
15% and 80% of a sampling path capped at 4 m, at 5 m and 2 m spatial scales.
The shared cap keeps differing deep mesh thicknesses from moving the cloud
pattern at their joins. Fissure parallax and extinction still use measured
thickness; the visual roughening path is capped at 24 m. Each
cloud is resolved separately before taking the strongest layer, with the deeper
cloud at 85% strength. This preserves clear gaps instead of averaging noise into
mid-density haze. The scattering multiplier is
`0.015 + cloudDepth * (4 * clouds + 3 * fissures)`, where the small-piece fade
is `smoothstep(0, 32 m, normalThickness)^2`. The earlier 8 m ramp was already
fully dense through the installed small icebergs, whose median baked thicknesses
are approximately 13 m and 18 m. The wider, squared ramp retains clearer pockets
through those intermediate depths, reaching full bulk weight at 32 m.
The effective `cloudDepth` also multiplies that weight by
`min(1, 8 m / normalThickness)`: the short-range probes describe a finite cloudy
layer rather than a constant density repeated through a whole deep mesh.
The integrated cloud/fissure contribution therefore saturates at an equivalent
8 m layer once the small-piece fade reaches full weight. Previously a distant
wall sample repeated its local cloud cover through 68 m of ice, producing much
larger bright patches than the nearby 10–30 m paths despite identical textures
and material settings. The baseline clear-ice scatter, absorption and base
darkening still use the full measured path. This is an effective finite-layer
approximation, not a shortening of geometric thickness.
The same effective thickness weight controls internal distortion/blur and
cloud shadow modulation.
Fissure texture contrast, surface normals and geometric thickness are retained.
Previously fissures supplied full-volume scattering even where procedural
clouds had faded, making thin floes milky. This artistic bulk fade does not
shorten the baked optical path, change Fresnel or add emitted light. This is a
two-sample effective density for the existing homogeneous slab solution, not a
heterogeneous volume ray marcher. It supplies cloudy regions and clearer pockets
with different apparent depths without an opaque backing layer.

Deferred ice also reconstructs a shared geometric normal around depth-continuous
creases from the existing scene-depth prepass. Adjacent samples must lie within
a footprint-aware radius capped at 0.5 m. The sampling baseline widens with the
depth quantization error; cases needing more than 0.5 m are rejected instead
of introducing depth bands. Sky, depth discontinuities and invalid
samples retain the original normal. The correction rotates the existing normal
detail rather than blurring its texture, softening lighting at touching mesh
joins without moving silhouettes or filling gaps. It applies to all PBR ice,
without a mesh-name list. Reflections and forward rendering retain their
original normals. This costs up to five depth loads and five unprojections per
eligible pixel, with no new render pass or GPU resource. With Terrain Blending
active, the DLL binds its existing R32 prepass at PS t24 and sets
`Permutation::IceHeightBounds.z`. The shared t17 binding remains untouched.
Otherwise the filter conservatively uses R16 depth. It does not merge mesh
topology or guarantee continuity between different authored material presets.

For the sun, three jittered probes of the same cloud cover toward the light, as
the physical sky's local solar occlusion does, shade the scattered sunlight at
the middle of the visual path. The bulk extinction already assumes the local
cover along the sun path, so only the difference applies: cloud toward the sun
darkens the scattering, clear ice toward it lights a cloudy point by up to 1.5
times. The probes span at most 8 m.

The clouds repeat every 64 lattice cells, 320 m at the 5 m scale and 128 m at
the 2 m scale. TruePBR bakes that lattice once into a 65 x 65 x 65 `R16_UNORM`
texture, `IceCloudNoiseCS.hlsl`, at pixel shader slot t23. Its extra texel per
axis repeats the first, so filtering never needs wrap addressing. The probes
need no gradient, and one filtered sample at the smoothstep of the cell offset
weights the eight corners as the noise does. That replaces six evaluations of
eight hashes each, the largest ALU cost of ice. The view's two cloud samples
keep the arithmetic noise for their analytic gradients.

## Sun in-scattering

With volumetric shadows, the sun's single scattering is a four-step march along
the refracted view instead of the closed-form slab. At each step, the sun's
path through the shadow casters, measured from the shadow map's depth moments,
attenuates the light, treated like the backlight's path above. Steps follow the
least extinguished channel's view attenuation, jittered for TAA, and each
channel's attenuation corrects their weights. The march carries its own
occlusion, so it uses the unshadowed light color. Steps outside the cascades,
and the cascades' far fade, fall back to the slab. Multiple scattering, the
transmission lobe and other lights keep the closed form.

Only the single scattering lobe is an exact Henyey-Greenstein; Schlick's
approximation, without a square root, stays within 5% of the wider octaves but
is 17% off the single scattering lobe. A weak backward lobe, as the physical
sky's dual-lobe cloud phase has, roughly doubled the scattering seen with the sun
behind the viewer and made front-lit ice milky, so ice has none. When the sun's light
color is zero, as under terrain shadow, the march and cloud probes are skipped;
beyond the cascades the march loop is skipped.

The ice normal map has 1.5 times its authored tangent slope. This strengthens
surface relief at high transmission, where the opaque diffuse response has
given way to volume lighting. The mesh normal determines slope-based snow coverage,
so changing normal-map mips with camera distance cannot change that coverage;
the snow's calibrated normal profile is blended afterward. Unresolved ice-normal
variance broadens surface roughness without increasing Fresnel energy.

Refraction and the interface Fresnel/energy lookup use the full detailed ice
entry normal, captured before snow blending. Only the bulk path cosine uses
the vertex normal with 35% of that detail, to keep thickness attenuation stable.
This separates visible interface relief from the scalar thickness approximation.
IOR remains 1.31, and transmission weight is unchanged.

The two cloud noise evaluations also return analytic gradients. These supply
bounded lateral distortion of deeper clouds and fissures without extra noise
evaluations or texture reads. Warping grows with authored scattering optical
depth and vanishes at zero scattering. The far cloud offset is capped at 1.5 m;
the fissure slope perturbation is bounded by 0.1 times the scattering weight.
Layer footprints grow by `1 + 6 * roughening * relativeDepth^2`, where roughening
depends on cloud density and scattering optical depth. Near detail remains
sharp while deep cloudy detail becomes softer and less glass-like. This is an
artistic approximation to heterogeneous ice, not a solved refractive-index field.

The glacier preset uses absorption colour `(0.60, 0.88, 0.94)` at 30 m
and scattering 0.02/m. The earlier `(0.35, 0.85, 0.95)` at 20 m produced
saturated blue bands; `(0.65, 0.90, 0.94)` at 35 m then flattened the
body-versus-edge contrast too much. The intermediate preset restores some
thickness contrast while retaining much less red extinction than the original.
It changes
only `PBRIce` material parameters in the 61 supplied baked meshes; geometry,
collision, vertex colours and thickness data remain identical. The shader
continues to honour authored absorption coefficients without global tint clamps.

Ice's clear and back-scattered ambient lobes also bypass opaque skylighting
probe visibility. Those probes classify the glacier as opaque, which counts
its attenuation again after Beer-Lambert extinction. Ordinary surface
skylighting remains. As with sun backlighting, external object occlusion for
transmission requires a volume-aware representation; this approximation can
overlight transmitted ambient in enclosed or externally occluded scenes.

## Darker glacier bases

The additional volume-light attenuation follows measured normal thickness:
`lerp(0.4, 1, exp(-normalDepthMetres / 64))`. Thick bulk ice, usually at glacier
bases, darkens more than thin tips and rims. At 0.5 m this factor is about 0.995;
at 64 m it is 0.621, and it approaches 0.4 in very thick ice. Direct scattering,
direct transmission, ambient volume scattering and clear ambient transmission
share this factor. Surface reflection and the opaque material share are retained.

The previous normalized asset-local height ramp restarted on each mesh and
created colour steps when differently sized pieces met. Equal thickness now
receives equal attenuation regardless of mesh origin or local height bounds.
This is an artistic bulk-depth grade alongside physical extinction, with no
change to measured thickness or emitted light. It cannot guarantee equal colour
when neighbouring meshes have different measured thickness or optical presets.

The loader still uploads legacy local-space min/max Z in `IceHeightBounds.xy`;
its z component now selects the full-precision join-depth resource. The existing
48-byte permutation-buffer layout is retained. DLL and shaders must be updated
together for the R32 join filter; existing meshes need no new bake.

## Consistent distance transitions

The front-to-back fissure integration uses six samples at every camera distance.
Switching from six to three at 8192 game units changed the sampled coverage and
extinction, producing a material change at the threshold. Depth and roughness
still determine how much detail is visible, without changing the integration
rule solely because the camera crossed a distance.

Fissure sharpening also accounts for the sampled mip, including each layer's
footprint. Its transition widens from zero at mip 3 to 0.1 at mip 10. This
bounded approximation preserves clear and solid endpoints while avoiding a
fixed threshold erasing averaged cracks. On the captured glacier RMAOS chain,
mean sharpened coverage previously fell from 0.157 at mip 0 to 0.046 at mip 11;
the widened transition gives 0.160 at mip 11, without changing mips 0 through 3.

Transmission direction uses the uncovered ice's authored surface roughness,
saved before the snow blend and screen-space reflection anti-aliasing. Reflection
anti-aliasing still broadens the reflected lobe, but its distance-dependent
normal derivatives no longer steer the transmitted ambient-light peak. In the
capture, one distant sample's reflection roughness grew from 0.22 to 0.55;
feeding that filtered value into transmission changed its appearance as well.

Default ice snow accumulation uses the mesh normal instead of the normal map.
Normal-map filtering changes with distance, and thresholding that filtered
normal changed the snow-to-ice mix. Explicit NIF snow blends and linear alpha
masks provide authored fine control independently of the slope test.

The sun-path batch queries use the same per-position shadow-cascade blending
as `GetVSMOccluderDistance`. Selecting one cascade from the segment midpoint
had made its filtered caster depths switch abruptly. Uncovered samples retain
the analytic slab fallback and the existing far-coverage fade. This change is
confined to the ice sun-path helper, rather than retuning general shadow lighting.
