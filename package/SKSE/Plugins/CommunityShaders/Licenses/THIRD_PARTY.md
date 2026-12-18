# Licenses and credits

Community Shaders is GPL-3.0 (see COPYING.txt) WITH the Modding Exception and GPL-3.0 Linking Exception (see EXCEPTIONS.md), except for the third-party code below. A LICENSE file or header applies only to the code it names, not to the whole directory or to later modifications.

## Third-party code

| Code                                                                                                                                  | Author          | License    | Notice                                                                             |
| ------------------------------------------------------------------------------------------------------------------------------------- | --------------- | ---------- | ---------------------------------------------------------------------------------- |
| `Shaders/BloodSplatter.hlsl` (formatting changes only)                                                                                | Ilya Perapechka | MIT        | [LICENSE-Perapechka-MIT.txt](LICENSE-Perapechka-MIT.txt)                           |
| Original code in `Shaders/{DistantTree,Effect,Lighting,Particle,RunGrass,Sky,Water}.hlsl` (modifications are GPL-3.0 with exceptions) | Ilya Perapechka | MIT        | [LICENSE-Perapechka-MIT.txt](LICENSE-Perapechka-MIT.txt), SPDX header in each file |
| `Shaders/Common/Spherical Harmonics/SphericalHarmonics.hlsli`                                                                         | SebH            | MIT        | [LICENSE-SebH-MIT.txt](LICENSE-SebH-MIT.txt)                                       |
| `Shaders/Common/FastMath.hlsli`                                                                                                       | Michal Drobot   | MIT        | Header in file                                                                     |
| `Shaders/Common/Color.hlsli` (color conversion section)                                                                               | Google LLC      | Apache-2.0 | Header in file                                                                     |
| `Shaders/Common/Color.hlsli` (Luma Framework adaptation)                                                                              | Filippo Tarpini | MIT        | Comment in file                                                                    |
| `Shaders/Common/OpenPBR.hlsli` (`DielectricDirectionalAlbedoBasis`, adapted to HLSL) | Contributors to the MaterialX Project | Apache-2.0 | [LICENSE-MaterialX-Apache-2.0.txt](LICENSE-MaterialX-Apache-2.0.txt), header in file |
| `Shaders/Common/OpenPBR.hlsli` (F82 lookup equation, adapted to HLSL) | Babylon.js, Copyright 2023 The Babylon.js team | Apache-2.0 | [LICENSE-BabylonJS-Apache-2.0.txt](LICENSE-BabylonJS-Apache-2.0.txt), [upstream shader](https://github.com/BabylonJS/Babylon.js/blob/3e677e7e5a9f7e34ac5e12cbfe39ce4c1594cd8c/packages/dev/core/src/Shaders/ShadersInclude/openpbrIblFunctions.fx) |
| `textures/CommunityShaders/TruePBR/OpenPBRBRDF.dds` (32×32 fuzz LTC table packed as FP16) | Tizian Zeltner, Brent Burley and Matt Jen-Yuan Chiang. Data reproduced by Adobe, Copyright 2026 Adobe. | Apache-2.0 | [LICENSE-OpenPBR-LTC-Apache-2.0.txt](LICENSE-OpenPBR-LTC-Apache-2.0.txt), [upstream data](https://github.com/adobe/openpbr-bsdf/blob/c91aad1d1ce1693e803f039d7c92c2965c4eb013/impl/data/openpbr_ltc_data.h) |

## Inspired by

| Community Shaders code                           | Mod                                                                                         | Author |
| ------------------------------------------------ | ------------------------------------------------------------------------------------------- | ------ |
| `src/EngineFixes/SunOcclusionPollFix.cpp`        | [Hitch Hunter and Fixes - SKSE](https://www.nexusmods.com/skyrimspecialedition/mods/194231) | Zzyxzz |
| `src/EngineFixes/ShadowmapCascadeCullingFix.cpp` | [Shadow Fixes - SKSE](https://www.nexusmods.com/skyrimspecialedition/mods/195345)           | Zzyxzz |
