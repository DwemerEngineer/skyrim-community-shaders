#ifndef OPENPBR_HLSLI
#define OPENPBR_HLSLI

#include "Common/BRDF.hlsli"
#include "Common/PBRMath.hlsli"

// OpenPBR additions to the shared PBR implementation.
// https://academysoftwarefoundation.github.io/OpenPBR/
// https://blog.selfshadow.com/publications/turquin/ms_comp_final.pdf
namespace OpenPBR
{
	static const uint Legacy = 0;
	static const uint Dielectric = 1;
	static const uint Metal = 2;

#if defined(PSHADER) && defined(TRUE_PBR)
	Texture2D<float4> BrdfLut : register(t104);
#endif

	float4 SampleBrdfLut(float2 texel)
	{
		float2 uv = (texel + 0.5f) / float2(128.0f, 160.0f);
#if defined(PSHADER) && defined(TRUE_PBR) && defined(LIGHTING)
		return BrdfLut.SampleLevel(SampColorSampler, uv, 0);
#elif defined(PSHADER) && defined(TRUE_PBR) && defined(GRASS)
		return BrdfLut.SampleLevel(SampBaseSampler, uv, 0);
#else
		return 0.0f;
#endif
	}

	float3 SampleSpecularBrdfLut(float roughness, float NdotV)
	{
		// GGX stores the Schlick bias, unit-Fresnel albedo and the F82 moment.
		// Space columns by sqrt(NdotV) to resolve steep changes near grazing.
		return SampleBrdfLut(float2(sqrt(saturate(NdotV)), saturate(roughness)) * 127.0f).rgb;
	}

	float3 SampleFuzzLtc(float roughness, float NdotV)
	{
		// The published 32x32 LTC table starts directly below the 128x128 GGX table.
		return SampleBrdfLut(saturate(float2(NdotV, roughness)) * 31.0f + float2(0.0f, 128.0f)).rgb;
	}

	struct LobeEnergy
	{
		float3 compensation;
		float3 albedo;
	};

	struct BaseLobes
	{
		float NdotV;
		float3 dielectricF0;
		float3 metalF0;
		float3 dielectricCompensation;
		float3 dielectricInverseIOR;
		float3 metalCompensation;
		float3 specularAlbedo;
		float3 diffuseThroughput;
	};

	// Adapted from MaterialX mx_ggx_dir_albedo_analytic (Apache-2.0).
	// Copyright Contributors to the MaterialX Project. See SKSE/Plugins/CommunityShaders/Licenses.
	// Modified for HLSL: returns the Schlick A/B basis and bounds the white-furnace fit overshoot.
	float2 DielectricDirectionalAlbedoBasis(float roughness, float NdotV)
	{
		float x = NdotV;
		float y = roughness * roughness;
		float x2 = x * x;
		float y2 = y * y;
		float4 r = float4(0.1003f, 0.9345f, 1.0f, 1.0f) +
		           float4(-0.6303f, -2.323f, -1.765f, 0.2281f) * x +
		           float4(9.748f, 2.229f, 8.263f, 15.94f) * y +
		           float4(-2.038f, -3.748f, 11.53f, -55.83f) * x * y +
		           float4(29.34f, 1.424f, 28.96f, 13.08f) * x2 +
		           float4(-8.245f, -0.7684f, -7.507f, 41.26f) * y2 +
		           float4(-26.44f, 1.436f, -36.11f, 54.9f) * x2 * y +
		           float4(19.99f, 0.2913f, 15.86f, 300.2f) * x * y2 +
		           float4(-5.448f, 0.6286f, 33.37f, -285.1f) * x2 * y2;
		float2 AB = saturate(r.xy / max(r.zw, EPSILON_DIVISION));
		return AB / max(1.0f, AB.x + AB.y);
	}

	bool UseInputOverrides()
	{
#if defined(PSHADER) && defined(TRUE_PBR)
		return SharedData::truePBRSettings.OverrideSpecularInputs != 0 &&
		       !PBR::IsThinSurfaceMaterial(PBRFlags) && (PBRFlags & PBR::Flags::HairMarschner) == 0;
#else
		return false;
#endif
	}

	float3 SpecularColor()
	{
		float3 color = 1.0f;
		[branch] if (UseInputOverrides() && any(SharedData::truePBRSettings.SpecularColor != 1.0f))
			color = saturate(Color::LinearSRGBToWorking(saturate(SharedData::truePBRSettings.SpecularColor)));
		return color;
	}

	float MetalWeight()
	{
		return UseInputOverrides() ? saturate(SharedData::truePBRSettings.SpecularWeight) : 1.0f;
	}

	float DielectricPresence()
	{
		return UseInputOverrides() && (SharedData::truePBRSettings.SpecularWeight <= 0.0f || SharedData::truePBRSettings.SpecularIOR == 1.0f) ? 0.0f : 1.0f;
	}

	float3 InverseIORFromF0(float3 F0, float signIOR = 1.0f)
	{
		float3 root = signIOR * sqrt(saturate(F0));
		return (1.0f - root) / max(1.0f + root, EPSILON_DIVISION);
	}

	float3 DielectricFresnel(float3 F0, float VdotH, float3 inverseIOR)
	{
		float mu = saturate(VdotH);
		float3 sinThetaT2 = inverseIOR * inverseIOR * (1.0f - mu * mu);
		float3 cosThetaT = sqrt(max(1.0f - sinThetaT2, 0.0f));
		float3 Rs = (inverseIOR * mu - cosThetaT) / max(inverseIOR * mu + cosThetaT, EPSILON_DIVISION);
		float3 Rp = (mu - inverseIOR * cosThetaT) / max(mu + inverseIOR * cosThetaT, EPSILON_DIVISION);
		float3 F = 0.5f * (Rs * Rs + Rp * Rp);
		// Handle total internal reflection, perfect reflection and exact index matching explicitly.
		F = float3(sinThetaT2.x >= 1.0f || F0.x >= 1.0f ? 1.0f : F.x,
			sinThetaT2.y >= 1.0f || F0.y >= 1.0f ? 1.0f : F.y,
			sinThetaT2.z >= 1.0f || F0.z >= 1.0f ? 1.0f : F.z);
		return float3(F0.x > 0.0f ? F.x : 0.0f, F0.y > 0.0f ? F.y : 0.0f, F0.z > 0.0f ? F.z : 0.0f);
	}

	// Analytic fallback for the full-Smith F82 basis when the LUT is unavailable.
	float MetalF82DirectionalAlbedoBasis(float roughness, float NdotV)
	{
		float alpha = roughness * roughness;
		float t = NdotV * rcp(max(NdotV + alpha, EPSILON_DIVISION));
		float grazing = 1.0f - NdotV;
		float grazing2 = grazing * grazing;
		float grazing4 = grazing2 * grazing2;
		float mirrorWeight = -0.15136258f + t * (1.15346018f - 0.47694726f * roughness - 1.73839631f * alpha);
		float roughWeight = 0.27666645f - 0.60053555f * roughness + 0.33537719f * alpha +
		                    t * (-0.13210544f + 0.36245067f * roughness + 0.02292071f * t);
		return max(0.0f, grazing4 * (grazing2 * NdotV * mirrorWeight + roughness * roughWeight));
	}

	LobeEnergy SpecularEnergy(float3 F0, float roughness, float NdotV, uint model, float3 lookup)
	{
		LobeEnergy energy;
		[branch] if (model == Legacy)
		{
			energy.compensation = BRDF::GGXEnergyCompensation(roughness, NdotV, F0);
			energy.albedo = saturate(PBR::SpecularDirectionalAlbedo(F0, roughness, NdotV) * energy.compensation);
		}
		else
		{
			float3 f82Coefficient = 0.0f;
			[branch] if (model == Metal)
				f82Coefficient = BRDF::AdobeF82Coefficient(F0, SpecularColor());

			// A null SRV returns zero. Every texel of the LUT has positive Ess.
			[branch] if (lookup.y <= 0.0f)
			{
				float2 AB = DielectricDirectionalAlbedoBasis(roughness, NdotV);
				lookup = float3(AB.y, max(AB.x + AB.y, EPSILON_DIVISION), 0.0f);
				[branch] if (model == Metal)
					lookup.z = MetalF82DirectionalAlbedoBasis(roughness, NdotV);
			}

			// The cosine-weighted average of the F82 basis is 1 / 126.
			float3 fresnelWeight = max(0.0f, F0 + (1.0f - F0) / 21.0f - f82Coefficient / 126.0f);
			energy.compensation = 1.0f + fresnelWeight * (rcp(lookup.y) - 1.0f);
			float3 singleScatter = (1.0f - F0) * lookup.x + F0 * lookup.y - f82Coefficient * lookup.z;
			[branch] if (model == Dielectric)
				singleScatter *= float3(F0.x > 0.0f ? 1.0f : 0.0f, F0.y > 0.0f ? 1.0f : 0.0f, F0.z > 0.0f ? 1.0f : 0.0f);
			energy.albedo = saturate(singleScatter * energy.compensation);
		}
		return energy;
	}

	LobeEnergy DielectricEnergy(float3 F0, float roughness, float NdotV)
	{
		return SpecularEnergy(F0, roughness, NdotV, Dielectric, SampleSpecularBrdfLut(roughness, NdotV));
	}

	float3 SpecularFactor(float3 F0, float roughness, float NdotL, float NdotV, float VdotH, uint model, float3 compensation,
		float3 inverseIOR = -1.0f.xxx, float smithVisibility = -1.0f)
	{
		float3 F = BRDF::F_Schlick(F0, VdotH);
		[branch] if (model == Dielectric)
		{
			if (inverseIOR.x < 0.0f)
				inverseIOR = InverseIORFromF0(F0);
			F = DielectricFresnel(F0, VdotH, inverseIOR);
		}
		[branch] if (model == Metal)
			F = BRDF::F_AdobeF82(F0, SpecularColor(), VdotH);
		float visibility = smithVisibility;
		[branch] if (model == Legacy)
			visibility = BRDF::Vis_SmithJointApprox(roughness, NdotV, NdotL);
		else if (visibility < 0.0f)
			visibility = BRDF::Vis_SmithJoint(roughness, NdotV, NdotL);
		return visibility * F * compensation;
	}
}

#endif
