# Snow dusting on PBR ice

Snow material objects on static PBR ice supply snow textures to the ice draw.
An explicit per-mesh NIF blend mixes those textures with the glacier textures
using mesh UVs. Without that control, the legacy projected coverage remains.
The material keeps its Ice flag, baked thickness, optical density,
internal variation and basal attenuation. Snow replaces the covered fraction of
the transmitting material, rather than recolouring an unchanged ice volume.
Coverage zero retains the original ice response; full coverage is a rough snow
surface with its colour and glints. It receives diffuse light from the glacier
underneath while continuing to hide the clear refracted view.

## Material setup

`SetupIceSnow` resolves the reference's snow MATO after Clone3D. It retains the
MATO's colour and normal textures and, for PBR snow, its RMAOS texture. It copies
the ice material before attaching this data, and includes the MATO FormID in its
material hash so snow-covered and bare references cannot share incompatible
material state. Shared MATO forms and original mesh files are not edited.

The geometry uses the ProjectedUV shader permutation instead of MultiIndexSnow.
Only the legacy coverage path uses projected noise
and projection coordinates for its mask, retaining the engine's computed
falloff and bias. Legacy multipass glacier MATOs contain a default material and
no directional Snow flag; their geometry's existing multipass snow flag identifies
the overlay. MATO
texture scales are distances: material tiling uses their reciprocal, matching
the capture's 1/192 scale. After the engine's geometry setup, the snow
textures bind at PS t3/t8/t10, with their samplers. No new GPU resource or constant
buffer is required. PBR ice's unused EnvmapData/c2 carries snow tiling and normal
strength in PerMaterial. PerGeometry is not remapped: the engine's mapping uses
WRITE_DISCARD, so a partial rewrite would lose the other lighting constants.
The existing PBR glint permutation covers the snow.

After geometry setup, converted `BSMultiIndexTriShape` instances release their
`additionalShaderProperty`. That property owns the separate legacy snow pass;
clearing the base material's MultiIndexSnow flag alone does not remove it.
Projection parameters, alternate index buffers and other geometries' properties
are preserved.

When a snow MATO contains multiple usable lighting properties, authored PBR snow
takes priority over vanilla fallback properties regardless of their order.
Properties without a diffuse texture and landscape materials are skipped.
The selected PBR source supplies its diffuse, normal and RMAOS textures; it
retains its authored roughness/specular scale and glint parameters, with no
legacy colour boost. Snow's sampled specular map and scale also survive the ice
material setup: the surface F0 interpolates from the glacier's 0.018 to the snow's
authored F0 with the snow blend. The ice volume keeps its own physical interface.
An explicit `Data/PBRMaterialObjects/<EditorID>.json` profile takes precedence,
using the existing baseColorScale, roughness, specularLevel and glintParameters
fields. Configured profiles still participate in the existing material editor.

For unconfigured legacy snow, the default roughness is 0.65, specular level
0.018, glint log density 32, and colour scale 2. The loaded capture's legacy
snow texture is around 0.35 in its UNORM texture; this colour scale calibrates
that texture to roughly 0.7 reflectance. It is an artistic conversion for legacy
assets, not a measured snow optical model. Snow reflectance is capped at 0.95.
An authored PBR snow texture defaults to colour scale 1 instead.

Missing colour textures leave the existing rendering path in place. Invalid
MATO projection parameters disable only legacy coverage; explicit texture blending
does not require directional snow flags or projection settings.
Landscape, skinned, tree and model-space-normal geometry, coat and hair materials are not
converted. A snow MATO remains necessary; this does not add snow to every ice
surface. Terrain snow and meltwater are separate work.
A missing snow normal uses the engine's neutral normal texture.

## Shader corrections

Ice snow colour now passes through the same material encoding as base PBR
colour. Without it, the gamma material pipeline decodes a linear projected map
a second time during material preparation. The blended projected normal now
feeds lighting as well as the stored normal. Snow's optional RMAOS supplies
roughness/AO/specular, while the underlying ice retains its own bubble channel.

The mask reduces IceTransmissionWeight. Its complementary share receives the
blended opaque material response through the existing ice energy partition.
For legacy projected coverage, opaque colour is weighted in linear reflectance and normalised by that
opaque share. This avoids applying the mask twice: at half coverage over clear
ice, snow receives half the area, rather than a quarter, and the ice volume
receives the other half. There is no alpha discard at the snow transition.
This is a single material approximation: roughness and normal interpolate at
the boundary rather than evaluating two independent BRDFs per light. Snow dusting
also receives the glacier illumination described below; this does not resolve a
snow thickness map or a full layered-volume solution.

Ice snow's disabled glints use the explicit minimum-density fallback. Compiling a projected
snow glint permutation therefore does not accidentally enable glints on bare ice.
These adjustments are guarded by IceSnow. Other projected materials retain their
previous colour encoding, normal handling and glint fallbacks. Representative
vanilla projected and vanilla sparkle permutations still compile to byte-identical
DXBC. The ordinary PBR shader has different instruction placement after the
additional material fields; a replay comparison remains within replay noise,
and the sampled bare ice pixel remains identical.

## Light from the glacier

`TruePBR/IceSnow.hlsli` routes glacier light into diffuse snow illumination only
for the IceSnow material. The covered fraction previously removed every ice
volume lobe. It now retains a separate receiving weight for the snow layer.

The sampled snow reflectance R leaves T = 1 - R as a conservative nonabsorbing
finite-layer approximation. Back-side light arriving through the glacier crosses
the snow once (T); front-side light entering the glacier and returning crosses
it twice (T squared). The front-side layer budget satisfies R + T squared <= 1.
High-reflectance snow therefore admits less internal illumination. These are
optical-layer assumptions, not measured snow depth or absorption parameters.

Direct scattered glacier light and its clear backlit beam illuminate the snow.
The latter exits diffusely with Lambert's angular distribution. Indirect ice
scattering and clear transmitted ambient feed the snow's diffuse transmitted
ambient lobe. They do not restore a clear view or an ice transmission highlight
through snow. No emissive term, albedo boost or constant light is added.

The light retains the glacier's geometric depth, extinction, internal density,
scattering, basal attenuation and incident illumination. A black light source
cannot create this contribution. Snow colour and glints retain the existing
surface response. Bare ice has zero snow-receiving weight.

The helper reuses existing ice slab evaluations and the sampled snow colour;
there are no additional texture reads, GPU resources or constant-buffer fields.
The captured glint shader uses 122 temporary registers versus 120 before the
coupling, and its DXBC grows from 236252 to 237860 bytes. This is not a GPU timing
benchmark. Independent snow meshes do not receive spatial light propagation
from nearby glaciers through this material approximation.

## Capture validation

The inspected capture is `Skyrim_SE_1.5.97_20261023_172636_frame38119.rdc`.
Its vanilla snow overlay uses PS 93157, including draw 50990 at pixel (1400,560).
Recompiling that original pass produces a final-frame mean absolute difference
of about 0.001 of one 8-bit channel level.

`build/ice-snow/compile-preview.py` generates a capture-only adapter for the
fully covered snow endpoint. It uses the captured snow texture, hard coverage
mask, geometry and lighting, with fixed PBR snow parameters in place of missing
PBR constants. It is not shipped. The capture cannot validate the new Clone3D
routing, the new bindings, actual snow normal texture, or partial coverage.
Those require a fresh capture with the new DLL after restarting the game.

Diagnostics, compiler logs and the installable update are in `build/ice-snow/`.

### Follow-up capture

`Skyrim_SE_1.5.97_20261023_190001_frame5539.rdc` confirms the PBR blend is active:
PS 119441 has IceSnow, the expected snow textures, colour scale 2, roughness 0.65
and glint parameters. However, PS 93997 subsequently draws a vanilla overlay on
the same geometry. Pixel (1100,380) has matching primitive 7101 in base draw
32502 and late overlay draw 54139. Bypassing that late shader reveals the blend:
RGB (48,84,131) becomes (79,116,155), without further brightness changes.

The replay probe bypasses all draws using that legacy shader, including some
non-PBR snow. The production fix instead removes only the additional property
of successfully converted PBR ice. A fresh capture must confirm that precise
per-geometry routing after restart. Diagnostics are in `build/ice-snow-overlay/`.

The transmission follow-up replaces the actual PBR shader in this capture while
bypassing the old overlay in both comparisons. The recompiled baseline differs
by a mean 0.000322 of one 8-bit channel. With coupling, (1100,380) changes from
RGB (79,116,155) to (136,154,165), while bare ice at (1950,700) remains
(52,104,154). Ordinary unprojected PBR has a mean final-frame difference of
0.000283, within replay variation, and its sampled iceberg pixel is unchanged.
Both original shaders were restored. These comparisons verify material lighting;
the previous per-geometry overlay detachment still needs a fresh capture to
verify CPU routing. Diagnostics are in `build/ice-snow-transmission/`.

# Per-mesh NIF surface blend

`PBRIce` on the mesh's `BSLightingShaderProperty` accepts an optional eighth
float. Its order is absorption RGB, absorption distance in metres, transmission
weight, fallback thickness in metres, scattering per metre, **snow surface blend**.
For example:

```text
[0.60, 0.88, 0.94, 30, 1, 2, 0.02, 0.35]
```

The eighth value directly blends the glacier surface with its snow texture:
`0` exposes ice, `1` selects snow, and intermediate values blend colour, normals,
roughness, glints and the transmitting ice share together. Snow diffuse, normal
and optional RMAOS sample the glacier's mesh UVs, using its sampler addressing and
filtering. Snow colour and glacier colour mix directly in linear reflectance;
the glacier texture remains in the mix even at full underlying ice transmission.
This is a continuous surface material mix, independent of slope, vertex alpha,
projected noise, triplanar coordinates and projected normal damping. Glacier
illumination through the mixed surface uses its blended reflectance.
It uses the reference's MATO as the snow source when that MATO is snow, by an
editor ID containing "snow". Ice statics also carry non-snow MATOs, such as the
vanilla `IceShader01` sheen, and many carry none; for those, an explicit blend
uses Skyrim.esm's `SnowMaterialGlacierSlab` (0x5E3F4), the snow of most vanilla
glaciers. Without the eighth float, the fallback is not used, so meshes without
a snow MATO keep no projected snow.
Six- and seven-value arrays retain
the original slope-based projected-snow coverage. Explicit `1` is therefore
different from omitting the control. Values are finite and clamped to `[0,1]`.
The value is copied and included in material hashing, allowing meshes sharing
textures to retain different blends.

For finer control, supply **FeaturesTexture1**, texture-set index **6** (the
seventh texture entry), with the snow mask in its **alpha channel**. Alpha 0
reveals ice and alpha 1 retains the selected snow blend. Supply the eighth float
to enable masking; use `1` for a blend controlled entirely by the texture.
The mask uses the mesh's original UVs and multiplies the scalar blend. Leaving
the eighth float absent preserves legacy materials even if they have an existing
feature texture. Use an alpha-capable DDS with ordinary filtered
mips; alpha is independent of RGB colour-space conversion. The optional map
uses the existing feature-texture binding and costs one sample only on masked
ice/snow materials.

The authoring helper writes a separate NIF and verifies that other blocks,
including geometry, collision and baked thickness, remain byte-identical:

```text
python tools/set-ice-snow-blend.py input.nif output.nif 0.35
```

It requires Python with NumPy, like the existing thickness baker. A legacy
six-value array needs `--missing-scattering <value>` because adding an eighth
value also requires making its previously implicit scattering explicit.

## Patching installed ice meshes

`tools/patch-ice-meshes.py <Data> <new output>` applies the ice material to the
installed ice meshes and writes patched copies with their relative paths:

-   Shapes that already use PBR textures gain `PBRIce`, or keep their optical
    values. A PBR coat or other layered model on an ice texture becomes the
    Default model, since those exclude ice.
-   Vanilla-shaded shapes whose diffuse has a complete PBR set (diffuse, `_n`
    and RMAOS) under `textures\pbr\` become PBR: Default shader type, the PBR
    flag, their vanilla environment, parallax and lighting-model flags cleared,
    and the PBR texture slots. Shapes without a complete set are reported.
-   Only shapes whose diffuse is an ice texture are changed; rock, snow and dirt
    shapes in the same meshes keep their materials. LOD, effect and grass meshes
    are skipped.
-   Texture sets take `<base>_ice_rmaos.dds` and `<base>_ice_thickness.dds` when
    they exist. Slot 7 never keeps another feature map, because ice reads its
    alpha as thickness or optical density.
-   The snow blend and the fallback depth follow the mesh kind: icicles 0 and
    0.3 m, floes and frozen marsh, lake or pool ice 0.12 and 0.5 m, small icebergs
    0.1 and the glacier depth, and other ice 0.25 and the glacier depth.
    Floes and small icebergs use at least 45 m absorption distance, transmission
    weight 1 and at most 0.012/m scattering, retaining absorption hue and measured
    thickness. Existing clearer optical presets are preserved.

Geometry, collision and all blocks other than the shader, texture set and ice
data are verified unchanged. Bake the newly converted meshes afterwards with
`tools/bake-ice-thickness.py --open-depth 0.5`; it reports alpha-blended meshes
it cannot measure, which keep the fallback depth.

A PGPatcher run regenerates these meshes from their PBR texture names. It keeps
the `PBRIce` extra data but resets slot 5 to `_rmaos` and slot 7 to the `_s`
subsurface map. Ice then reads the subsurface alpha, about 0.1 on the glacier
slab, as optical density, which removes most absorption and saturation. Rerun
the patcher after PGPatcher.
