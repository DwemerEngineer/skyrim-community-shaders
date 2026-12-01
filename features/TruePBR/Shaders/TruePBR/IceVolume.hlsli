#ifndef __TRUE_PBR_ICE_VOLUME_HLSL__
#define __TRUE_PBR_ICE_VOLUME_HLSL__

#include "Common/Game.hlsli"

namespace PBR
{
	namespace IceVolume
	{
		static const uint CloudNoisePeriod = 64;  // Lattice cells per axis before the clouds repeat, as baked by IceCloudNoiseCS.hlsl
		static const uint3 CloudNoiseAxisScale = uint3(0x8da6b343u, 0xd8163841u, 0xcb1ab31fu);

		// Value noise needs one decorrelated scalar per lattice corner, not a full 3D hash
		float4 LatticeValues(uint4 hash)
		{
			hash = (hash ^ (hash >> 16)) * 0x7feb352du;
			return (hash ^ (hash >> 15)) * (1.0f / 4294967296.0f);
		}

		// The corner hash xors one product per axis
		float LatticeValue(uint3 lattice)
		{
			uint3 axis = (lattice % CloudNoisePeriod) * CloudNoiseAxisScale;
			return LatticeValues(axis.x ^ axis.y ^ axis.z).x;
		}

		// Object-independent world-space cells avoid stretching clouds with glacier UVs.
		float4 CloudNoiseGradient(float3 position)
		{
			float3 cell = floor(position);
			float3 f = position - cell;
			float3 derivative = 6.0f * f * (1.0f - f);
			f = f * f * (3.0f - 2.0f * f);
			uint3 lattice = asuint(int3(cell)) % CloudNoisePeriod;
			uint3 axis = lattice * CloudNoiseAxisScale;
			uint3 axisNext = ((lattice + 1) % CloudNoisePeriod) * CloudNoiseAxisScale;
			uint4 corners = uint4(axis.x, axisNext.x, axis.x, axisNext.x) ^ uint4(axis.y, axis.y, axisNext.y, axisNext.y);
			float4 front = LatticeValues(corners ^ axis.z);
			float4 back = LatticeValues(corners ^ axisNext.z);
			float4 low = float4(front.xz, back.xz);
			float4 high = float4(front.yw, back.yw);
			float4 rows = lerp(low, high, f.x);
			float4 slopes = high - low;
			float2 planes = lerp(rows.xz, rows.yw, f.y);
			float3 gradient = float3(
								  lerp(lerp(slopes.x, slopes.y, f.y), lerp(slopes.z, slopes.w, f.y), f.z),
								  lerp(rows.y - rows.x, rows.w - rows.z, f.z), planes.y - planes.x) *
			                  derivative;
			return float4(lerp(planes.x, planes.y, f.z), gradient);
		}

		float3 LateralGradient(float3 gradient, float3 direction)
		{
			gradient -= direction * dot(gradient, direction);
			return gradient / max(1.0f, length(gradient));
		}

		float BulkScatteringWeight(float normalDepth)
		{
			// Small icebergs still measure 10-20 m through their centres. Reserve
			// full bulk cloud cover for deep glacier ice, retaining clear pockets
			// through these intermediate paths as well as through thin rims.
			float bulk = smoothstep(0.0f, 32.0f / GAME_UNIT_TO_M, normalDepth);
			return bulk * bulk;
		}

		float CloudScatteringWeight(float normalDepth)
		{
			// The cloud probes and fissure layers describe a finite near-field volume.
			// Repeating their local density through an entire deep mesh turns the
			// same material into large bright cloud patches on the thicker pieces.
			float layerFraction = min(1.0f, (8.0f / GAME_UNIT_TO_M) / max(normalDepth, 1.0f));
			return BulkScatteringWeight(normalDepth) * layerFraction;
		}

		float CloudDensity(float3 entryPosition, float3 refractedView, float pathLength, float normalDepth, float scattering,
			out float3 distortion, out float roughening)
		{
			// Two separated samples give near clouds and deeper pockets different parallax.
			// Bound the visual sampling depth; attenuation still uses the full measured path.
			float distance = min(max(pathLength, 0.0f), 24.0f / GAME_UNIT_TO_M);
			// Deep neighbouring meshes share the same cloud sampling distances.
			// Their separate thickness bakes must not shift the broad cloud field.
			float cloudDistance = min(distance, 4.0f / GAME_UNIT_TO_M);
			float3 nearPosition = entryPosition + refractedView * (0.15f * cloudDistance);
			float3 farPosition = entryPosition + refractedView * (0.8f * cloudDistance);
			float scatterDepth = max(scattering, 0.0f) * distance * lerp(0.015f, 1.0f, CloudScatteringWeight(normalDepth));
			float scatterWeight = 1.0f - exp(-scatterDepth);
			float4 nearNoise = CloudNoiseGradient(nearPosition * (GAME_UNIT_TO_M / 5.0f));
			// Heterogeneous ice breaks up a perfectly straight, glass-like interior.
			// Reuse the cloud gradient rather than adding noise evaluations or texture reads.
			float3 nearBend = LateralGradient(nearNoise.yzw, refractedView);
			float cloudScatterWeight = 1.0f - exp(-max(scattering, 0.0f) * cloudDistance);
			farPosition += nearBend * (0.08f * cloudDistance * cloudScatterWeight);
			float4 farNoise = CloudNoiseGradient(farPosition * (GAME_UNIT_TO_M / 2.0f) + float3(17.0f, 3.0f, 11.0f));
			// Resolve each cloud before combining depths. Averaging the noise first fills
			// clear gaps with mid-density haze and makes every part of the glacier milky.
			float nearCloud = smoothstep(0.4f, 0.7f, nearNoise.x);
			float farCloud = smoothstep(0.45f, 0.75f, farNoise.x);
			float clouds = max(nearCloud, 0.85f * farCloud);
			distortion = LateralGradient(0.6f * nearNoise.yzw + 0.4f * farNoise.yzw, refractedView) * (0.1f * scatterWeight);
			roughening = 1.0f - exp(-scatterDepth * (0.25f + 2.0f * clouds));
			return clouds;
		}

		// Sun transmittance over the path the shadow map measures beyond the slab's own path to its far face.
		// A short excess is ice the scalar thickness misses; well beyond it the caster is opaque, such as rock.
		float SunPathTransmittance(float measuredPath, float slabPath, float3 extinction)
		{
			float excess = max(measuredPath - slabPath, 0.0f);
			float tolerance = max(slabPath, 2.0f / GAME_UNIT_TO_M);
			return exp(-dot(extinction, 1.0f / 3.0f) * excess) * saturate(2.0f - excess / tolerance);
		}

		// Sun path to a point inside the ice from the path the shadow map measures to it, treated as in SunPathTransmittance.
		// Fade is the share an opaque caster does not block.
		float SunPathLength(float measuredPath, float slabPath, out float fade)
		{
			float tolerance = max(slabPath, 2.0f / GAME_UNIT_TO_M);
			fade = saturate(2.0f - max(measuredPath - slabPath, 0.0f) / tolerance);
			return min(measuredPath, slabPath + tolerance);
		}

#if defined(PSHADER)
		Texture3D<float> TexIceCloudNoise : register(t23);

		// CloudNoiseGradient's value from the baked lattice, whose extra texel per axis repeats the first.
		// Filtering at the smoothstep of the cell offset weights the corners as the noise does.
		float CloudNoise(SamplerState linearSampler, float3 position)
		{
			float3 cell = floor(position);
			float3 f = position - cell;
			f = f * f * (3.0f - 2.0f * f);
			float3 wrapped = cell - CloudNoisePeriod * floor(cell * (1.0f / CloudNoisePeriod));
			return TexIceCloudNoise.SampleLevel(linearSampler, (wrapped + f + 0.5f) * (1.0f / (CloudNoisePeriod + 1)), 0);
		}

		// Cloud cover at a point, without the view-dependent bending of CloudDensity
		float CloudCover(SamplerState linearSampler, float3 position)
		{
			float nearCloud = smoothstep(0.4f, 0.7f, CloudNoise(linearSampler, position * (GAME_UNIT_TO_M / 5.0f)));
			float farCloud = smoothstep(0.45f, 0.75f, CloudNoise(linearSampler, position * (GAME_UNIT_TO_M / 2.0f) + float3(17.0f, 3.0f, 11.0f)));
			return max(nearCloud, 0.85f * farCloud);
		}

		// Relative transmittance of the clouds on the way to the sun, from jittered probes toward the light as the physical sky's
		// local solar occlusion does. The bulk extinction already assumes the local cover along the path, so only the
		// difference applies: clouds toward the sun shade the point, clear ice toward it lights a cloudy point up to 1.5x.
		float SunCloudTransmittance(SamplerState linearSampler, float3 position, float3 lightDirection, float distance, float localCover, float cloudExtinction, float jitter)
		{
			float cover = 0.0f;
			[unroll] for (uint probe = 0; probe < 3; probe++)
			{
				cover += CloudCover(linearSampler, position + lightDirection * (distance * (probe + jitter) / 3.0f));
			}
			return min(exp(-cloudExtinction * distance * (cover / 3.0f - localCover)), 1.5f);
		}
#endif

		float FilterInterfaceRoughness(float roughness, float3 normalDx, float3 normalDy)
		{
			// Normal variance broadens unresolved surface highlights, independent of transmission weight.
			float variance = 0.25f * (dot(normalDx, normalDx) + dot(normalDy, normalDy));
			float roughnessSq = roughness * roughness;
			return sqrt(sqrt(saturate(roughnessSq * roughnessSq + min(2.0f * variance, 0.18f))));
		}

		float FissureCoverage(float intensity, float mipLevel)
		{
			// Sharpen resolved cracks, but widen the transition as mip averaging
			// removes their peaks. A fixed threshold erases distant fissures.
			float width = 0.1f * saturate((mipLevel - 3.0f) / 7.0f);
			return smoothstep(0.25f - width, 0.65f + width, intensity);
		}

		// Scattering density of full cloud cover
		float CloudScattering(float normalDepth)
		{
			// Thin tips and rims cannot contain the same bulk cloud cover as deep ice.
			// Fade only clouds; authored fissures and the measured optical path remain.
			return 4.0f * CloudScatteringWeight(normalDepth);
		}

		float ScatteringDensity(float clouds, float fissures, float normalDepth)
		{
			// A fissure texture describes a local crack, not a solid milky volume
			// through every thin floe. Keep its surface relief and parallax intact.
			return 0.015f + CloudScatteringWeight(normalDepth) * (4.0f * clouds + 3.0f * fissures);
		}
	}
}

#endif
