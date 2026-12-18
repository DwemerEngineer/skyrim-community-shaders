#ifndef __PBR_DEPENDENCY_HLSL__
#define __PBR_DEPENDENCY_HLSL__
#include "Common/LightingCommon.hlsli"

#include "Common/BRDF.hlsli"
#include "Common/Color.hlsli"
#include "Common/LightDisk.hlsli"
#include "Common/Math.hlsli"
#include "Common/PBRMath.hlsli"
#include "Common/Shading.hlsli"
#include "Common/SharedData.hlsli"

namespace PBR
{
#if defined(TRUE_PBR)
	float3 GetSpecularAnisotropyTangent(float3 N, float3 meshTangent, float2 rotation)
	{
		float3 tangent = meshTangent - N * dot(meshTangent, N);
		if (dot(tangent, tangent) < EPSILON_DIVISION)
			tangent = cross(N, abs(N.z) < 0.999f ? float3(0, 0, 1) : float3(0, 1, 0));
		tangent = normalize(tangent);
		return tangent * rotation.x + cross(N, tangent) * rotation.y;
	}

	float GetAnisotropicAlphaT(float roughness, float anisotropy)
	{
		float aspect = 1.0f - anisotropy;
		return roughness * roughness * sqrt(2.0f / (1.0f + aspect * aspect));
	}

	float3 GetAnisotropicReflectionNormal(float3 N, float3 V, float3 meshTangent, MaterialProperties material)
	{
		// Babylon.js bent normal, with a blend weighted by OpenPBR's broad-axis slope.
		const float3 T = GetSpecularAnisotropyTangent(N, meshTangent, material.AnisotropyRotation);
		const float3 B = cross(N, T);
		const float3 projectedView = V - B * dot(V, B);
		const float projectionLengthSq = dot(projectedView, projectedView);
		// Keep some variation along the broad axis even at maximum anisotropy.
		float amount = min(4.0f * GetAnisotropicAlphaT(material.Roughness, material.SpecularAnisotropy) * material.SpecularAnisotropy, 0.75f);
		if (projectionLengthSq <= EPSILON_DIVISION || dot(N, V) <= 0.0f)
			amount = 0.0f;
		return normalize(lerp(N, projectedView * rsqrt(max(projectionLengthSq, EPSILON_DIVISION)), amount));
	}

	bool UseOpenPBRBase()
	{
		return SharedData::truePBRSettings.OpenPBRMetalnessMixing != 0 ||
		       SharedData::truePBRSettings.OpenPBRSpecular != 0 || SharedData::truePBRSettings.OpenPBRMetalBRDF != 0 || OpenPBR::UseInputOverrides();
	}

	uint DielectricSpecularModel()
	{
		return SharedData::truePBRSettings.OpenPBRSpecular != 0 ? OpenPBR::Dielectric : OpenPBR::Legacy;
	}

	uint MetalSpecularModel(MaterialProperties material)
	{
		return SharedData::truePBRSettings.OpenPBRMetalBRDF != 0 && material.Metallic > 0.0f ? OpenPBR::Metal : OpenPBR::Legacy;
	}

	OpenPBR::BaseLobes CreateBaseSpecularLobes(MaterialProperties material, float NdotV)
	{
		OpenPBR::BaseLobes lobes = (OpenPBR::BaseLobes)0;
		lobes.NdotV = NdotV;
		bool separate = SharedData::truePBRSettings.OpenPBRMetalnessMixing != 0;
		lobes.dielectricF0 = separate ? material.DielectricF0.xxx : material.F0;
		lobes.metalF0 = separate ? material.MetalF0 : material.F0;
		uint dielectricModel = DielectricSpecularModel();
		uint metalModel = MetalSpecularModel(material);
		[branch] if (dielectricModel == OpenPBR::Dielectric)
		{
			float signIOR = OpenPBR::UseInputOverrides() && SharedData::truePBRSettings.SpecularIOR >= 0.0f && SharedData::truePBRSettings.SpecularIOR < 1.0f ? -1.0f : 1.0f;
			lobes.dielectricInverseIOR = OpenPBR::InverseIORFromF0(lobes.dielectricF0, signIOR);
		}
		float3 lookup = 0.0f;
		[branch] if (dielectricModel != OpenPBR::Legacy || metalModel != OpenPBR::Legacy)
			lookup = OpenPBR::SampleSpecularBrdfLut(material.Roughness, NdotV);
		OpenPBR::LobeEnergy dielectric = OpenPBR::SpecularEnergy(lobes.dielectricF0, material.Roughness, NdotV, dielectricModel, lookup);
		OpenPBR::LobeEnergy metal = OpenPBR::SpecularEnergy(lobes.metalF0, material.Roughness, NdotV, metalModel, lookup);
		lobes.dielectricCompensation = dielectric.compensation;
		lobes.metalCompensation = metal.compensation;
		float3 dielectricAlbedo = dielectric.albedo * OpenPBR::DielectricPresence();
		float3 metalAlbedo = metal.albedo * OpenPBR::MetalWeight();
		lobes.diffuseThroughput = 1.0f - (separate ? dielectricAlbedo : lerp(dielectricAlbedo, metalAlbedo, material.Metallic));
		lobes.specularAlbedo = lerp(dielectricAlbedo * OpenPBR::SpecularColor(), metalAlbedo, material.Metallic);
		return lobes;
	}

	float3 BaseSpecularFactor(MaterialProperties material, float NdotL, float NdotV, float VdotH, float smithVisibility)
	{
		uint dielectricModel = DielectricSpecularModel();
		uint metalModel = MetalSpecularModel(material);
		[branch] if (smithVisibility < 0.0f && (dielectricModel != OpenPBR::Legacy || metalModel != OpenPBR::Legacy))
			smithVisibility = BRDF::Vis_SmithJoint(material.Roughness, NdotV, NdotL);
		float3 dielectric = OpenPBR::SpecularFactor(material.BaseSpecular.dielectricF0, material.Roughness, NdotL, NdotV, VdotH, dielectricModel, material.BaseSpecular.dielectricCompensation,
			material.BaseSpecular.dielectricInverseIOR, smithVisibility);
		float3 metal = OpenPBR::SpecularFactor(material.BaseSpecular.metalF0, material.Roughness, NdotL, NdotV, VdotH, metalModel, material.BaseSpecular.metalCompensation,
			-1.0f.xxx, smithVisibility);
		dielectric *= OpenPBR::SpecularColor() * OpenPBR::DielectricPresence();
		metal *= OpenPBR::MetalWeight();
		return lerp(dielectric, metal, material.Metallic);
	}
#endif

	float GetDiffuseRoughness(MaterialProperties material)
	{
#if defined(TRUE_PBR)
		return material.DiffuseRoughness;
#else
		return material.Roughness;
#endif
	}

	// Uniform per-frame switch: both models keep the same specular layering and input conventions.
	float3 DiffuseBRDFFactor(float NdotL, float NdotV, float VdotL, float roughness, float3 materialColor)
	{
		float3 factor = max(NdotL, EPSILON_DOT_CLAMP);
		[branch] if (SharedData::truePBRSettings.UseOrenIbarFast != 0)
		{
			[branch] if (SharedData::truePBRSettings.PreserveDiffuseColor != 0)
			{
				factor = BRDF::OrenIbarFast(NdotL, NdotV, VdotL, roughness);
			}
			else
			{
				float3 albedo = saturate(Color::PBRMaterialToLinear(materialColor));
				factor = BRDF::OrenIbarFast(NdotL, NdotV, VdotL, roughness, albedo);
			}
		}
		return factor;
	}

	float3 DiffuseLobeWeight(float NdotV, float roughness, float3 materialColor)
	{
		float3 weight = materialColor;
		[branch] if (SharedData::truePBRSettings.UseOrenIbarFast != 0 && SharedData::truePBRSettings.PreserveDiffuseColor == 0)
		{
			float3 albedo = saturate(Color::PBRMaterialToLinear(materialColor));
			weight = Color::LinearToPBRMaterial(BRDF::OrenIbarFastDirectionalAlbedo(NdotV, roughness, albedo));
		}
		return weight;
	}

#if defined(GLINT)
	float3 SpecularMicrofacetWithGlint(float noise, float roughness, float3 F0, float NdotL, float NdotV, float NdotH, float VdotH, float3 glintH,
		float logDensity, float microfacetRoughness, float densityRandomization, Glints::GlintCachedVars glintCache,
		out float3 F, out float D)
	{
		D = BRDF::D_GGX(roughness, NdotH);
		[branch] if (logDensity > 1.1)
		{
			float D_max = BRDF::D_GGX(roughness, 1);
			D = Glints::SampleGlints2023NDF(noise, logDensity, microfacetRoughness, densityRandomization, glintCache, glintH, D, D_max).x;
		}
		F = BRDF::F_Schlick(F0, VdotH);

		return SpecularMicrofacetWithFresnel(D, roughness, NdotL, NdotV, F);
	}
#endif

	float3 GetHairDiffuseColorMarschner(float3 N, float3 V, float3 L, float NdotL, float NdotV, float VdotL, float backlit, float area, MaterialProperties material, float2 disk)
	{
		float3 S = 0;

		float cosThetaL = sqrt(max(0, 1 - NdotL * NdotL));
		float cosThetaV = sqrt(max(0, 1 - NdotV * NdotV));
		float cosThetaD = sqrt((1 + cosThetaL * cosThetaV + NdotV * NdotL) / 2.0);

		const float3 Lp = L - NdotL * N;
		const float3 Vp = V - NdotV * N;
		const float cosPhi = dot(Lp, Vp) * rsqrt(dot(Lp, Lp) * dot(Vp, Vp) + EPSILON_DIVISION);
		const float cosHalfPhi = sqrt(saturate(0.5 + 0.5 * cosPhi));

		float n_prime = 1.19 / cosThetaD + 0.36 * cosThetaD;

		const float Shift = 0.0499f;
		const float Alpha[] = {
			-Shift * 2,
			Shift,
			Shift * 4
		};
		float3 B = area + material.Roughness * float3(1.0, 0.5, 2.0);
		// The longitudinal Gaussians are parameterized by the sum of the two tangent cosines.
		B = sqrt(B * B + LightDisk::CosineVariance(NdotL, disk));

		float hairIOR = HairIOR();
		float F0 = IORToF0(hairIOR);

		float3 Tp;
		float Mp, Np, Fp, a, h, f;
		float ThetaH = LightDisk::MeanCosine(NdotL, disk) + NdotV;
		// R
		Mp = HairGaussian(B[0], ThetaH - Alpha[0]);
		Np = 0.25 * cosHalfPhi;
		Fp = BRDF::F_Schlick(F0, sqrt(saturate(0.5 + 0.5 * VdotL))).x;
		S += (Mp * Np) * (Fp * lerp(1, backlit, saturate(-VdotL)));

		// TT
		Mp = HairGaussian(B[1], ThetaH - Alpha[1]);
		a = (1.55f / hairIOR) * rcp(n_prime);
		h = cosHalfPhi * (1 + a * (0.6 - 0.8 * cosPhi));
		f = BRDF::F_Schlick(F0, cosThetaD * sqrt(saturate(1 - h * h))).x;
		Fp = (1 - f) * (1 - f);
		Tp = pow(abs(material.BaseColor), 0.5 * sqrt(1 - (h * a) * (h * a)) / cosThetaD);
		Np = exp(-3.65 * cosPhi - 3.98);
		S += (Mp * Np) * (Fp * Tp) * backlit;

		// TRT
		Mp = HairGaussian(B[2], ThetaH - Alpha[2]);
		f = BRDF::F_Schlick(F0, cosThetaD * 0.5f).x;
		Fp = (1 - f) * (1 - f) * f;
		Tp = pow(abs(material.BaseColor), 0.8 / cosThetaD);
		Np = exp(17 * cosPhi - 16.78);
		S += (Mp * Np) * (Fp * Tp);

		return S;
	}

	float3 GetHairDiffuseAttenuationKajiyaKay(float3 N, float3 V, float3 L, float NdotL, float NdotV, float shadow, MaterialProperties material, float2 disk)
	{
		float3 S = 0;

		float diffuseKajiya = 1.0 - LightDisk::MeanAbsCosine(NdotL, disk);

		float3 fakeN = normalize(V - N * NdotV);
		const float wrap = 1;
		float wrappedNdotL = LightDisk::WrappedCosine(dot(fakeN, L), wrap, 0.25, disk);
		float diffuseScatter = (1 / Math::PI) * lerp(wrappedNdotL, diffuseKajiya, 0.33);
		float luma = Color::RGBToLuminance(material.BaseColor);
		float3 scatterTint = pow(material.BaseColor / max(luma, 1e-5), 1 - shadow);
		S += sqrt(material.BaseColor) * diffuseScatter * scatterTint;

		return S;
	}

	float3 GetHairColorMarschner(float3 N, float3 V, float3 L, float NdotL, float NdotV, float VdotL, float shadow, float backlit, float area, MaterialProperties material, float2 disk = float2(0.0, 1.0))
	{
		float3 color = 0;

		color += GetHairDiffuseColorMarschner(N, V, L, NdotL, NdotV, VdotL, backlit, area, material, disk);
		color += GetHairDiffuseAttenuationKajiyaKay(N, V, L, NdotL, NdotV, shadow, material, disk);

		return color;
	}

#if defined(TRUE_PBR)
	/// @brief Resolve the fuzz layer for a view angle
	/// @param material Material with FuzzColor, FuzzWeight and FuzzRoughness (negative uses Roughness)
	/// @param NdotV Dot product of normal and view direction
	/// @param enabled False returns an empty layer that leaves the substrate unchanged
	/// @return Layer with no cached LTC; call CacheFuzzLTC before evaluating direct lights
	FuzzLayer CreateFuzzLayer(MaterialProperties material, float NdotV, bool enabled = true)
	{
		FuzzLayer fuzz = (FuzzLayer)0;
		fuzz.specularThroughput = 1.0f;

		float weight = saturate(material.FuzzWeight);
		[branch] if (enabled && (PBRFlags & Flags::Fuzz) != 0 && weight > 0.0f)
		{
			fuzz.roughness = clamp(material.FuzzRoughness >= 0.0f ? material.FuzzRoughness : material.Roughness, 0.01f, 1.0f);
			fuzz.weight = weight;
			float3 ltc = 0.0f;
			[branch] if (material.FuzzRoughness >= 0.0f)
				ltc = OpenPBR::SampleFuzzLtc(fuzz.roughness, NdotV);
			[branch] if (ltc.x <= 0.0f)
				ltc.z = FuzzDirectionalAlbedo(NdotV, fuzz.roughness);
			fuzz.weightedAlbedo = saturate(fuzz.weight * ltc.z);
			fuzz.ltc.aInv = ltc.x;
			fuzz.ltc.bInv = ltc.y;
			fuzz.color = saturate(material.FuzzColor);
			// Without a fuzz roughness (legacy materials) the fuzz mask replaces substrate specular, as the old sheen did.
			fuzz.specularThroughput = material.FuzzRoughness < 0.0f ? 1.0f - fuzz.weight : 1.0f - fuzz.weightedAlbedo;
		}

		return fuzz;
	}

	/// @brief Cache the view-dependent fuzz LTC for direct lighting; skipped for an invisible layer
	/// @param N Surface normal, flipped to face the viewer
	/// @param V View direction
	/// @param NdotV Dot product of normal and view direction
	void CacheFuzzLTC(inout FuzzLayer fuzz, float3 N, float3 V, float NdotV)
	{
		[branch] if (fuzz.weightedAlbedo > 0.0f)
			fuzz.ltc = CreateFuzzLTC(V, GetThinSurfaceNormal(N, V), max(NdotV, EPSILON_DOT_CLAMP), fuzz.roughness, float2(fuzz.ltc.aInv, fuzz.ltc.bInv));
	}

	struct ThinSurface
	{
		float3 reflectionAlbedo;
		float3 frontTransmissionAlbedo;
		float3 backTransmissionAlbedo;
		float3 specularAlbedo;
		float3 specularCompensation;
	};

	ThinSurface CreateThinSurface(MaterialProperties material, float NdotV, bool doSpecular, bool reflectionIncludesBaseColor = true, bool useDirectEnergy = false)
	{
		ThinSurface surface = (ThinSurface)0;
		surface.reflectionAlbedo = reflectionIncludesBaseColor ? saturate(material.BaseColor) : 1.0f;

		[branch] if ((PBRFlags & Flags::Subsurface) != 0)
		{
			float reflectionWeight;
			GetThinSurfaceSubsurfaceAlbedos(saturate(material.BaseColor), saturate(material.SubsurfaceColor), material.Thickness, material.SubsurfaceBalance,
				reflectionWeight, surface.frontTransmissionAlbedo, surface.backTransmissionAlbedo);
			surface.reflectionAlbedo *= reflectionWeight;
		}

		[branch] if (doSpecular)
		{
			surface.specularAlbedo = saturate(material.ThinSurfaceSpecularWeight) * saturate(SpecularDirectionalAlbedo(material.F0, material.Roughness, NdotV));
			[branch] if (SharedData::truePBRSettings.OpenPBRSpecular != 0)
			{
				OpenPBR::LobeEnergy energy = material.LayerSpecular;
				[branch] if (!useDirectEnergy)
					energy = OpenPBR::DielectricEnergy(material.F0, material.Roughness, NdotV);
				surface.specularAlbedo = saturate(material.ThinSurfaceSpecularWeight) * energy.albedo;
				surface.specularCompensation = energy.compensation;
			}
		}

		return surface;
	}

	void GetDirectLightInputThinSurface(out DirectLightingOutput lightingOutput, DirectContext context, MaterialProperties material,
		ThinSurface surface, bool doSpecular, float wrap, float3 glintH = 0.0f)
	{
		lightingOutput = (DirectLightingOutput)0;

		float3 N = context.worldNormal;
		float3 V = context.viewDir;
		float3 L = context.lightDir;

		float NdotL = dot(N, L);
		float3 specularNormal = GetThinSurfaceNormal(N, V);
		float NdotV = clamp(dot(specularNormal, V), EPSILON_DOT_CLAMP, 1.0f);
		float specularNdotL = saturate(dot(specularNormal, L));

		float fuzzThroughput = 1.0f - material.Fuzz.weightedAlbedo;
		float3 scatteringThroughput = (1.0f - surface.specularAlbedo) * Color::LinearToPBRMaterial(fuzzThroughput.xxx);

		float3 irradiance = context.lightColor * BRDF::Diffuse_Lambert() * scatteringThroughput;
		float3 shineThroughAlbedo = (PBRFlags & Flags::Subsurface) != 0 ? material.BaseColor : 0.0f;

		GetThinSurfaceDirectScattering(surface.reflectionAlbedo, surface.frontTransmissionAlbedo, surface.backTransmissionAlbedo, shineThroughAlbedo,
			material.Thickness, irradiance, NdotL, wrap, context.detailedShadow, float2(context.softShadow, context.softShadow * context.backTransmissionVisibility),
			lightingOutput.diffuse, lightingOutput.transmission, context.lightDisk);

		[branch] if (doSpecular)
		{
			float3 specularLight = LightDisk::SpecularDirection(specularNormal, V, L, context.lightDisk);
			float3 H = normalize(V + specularLight);
			specularNdotL = saturate(dot(specularNormal, specularLight));
			float NdotH = saturate(dot(specularNormal, H));
			float VdotH = saturate(dot(V, H));
			float D = BRDF::D_GGX(material.Roughness, NdotH);

#	if defined(GLINT)
			[branch] if (material.GlintLogMicrofacetDensity > 1.1f)
			{
				float Dmax = BRDF::D_GGX(material.Roughness, 1.0f);
				D = Glints::SampleGlints2023NDF(material.Noise, material.GlintLogMicrofacetDensity, material.GlintMicrofacetRoughness,
					material.GlintDensityRandomization, material.GlintCache, glintH, D, Dmax)
				        .x;
			}
#	endif
			D *= LightDisk::GGXNormalization(material.Roughness, context.lightDisk);
			float visibility = BRDF::Vis_SmithJoint(material.Roughness, NdotV, max(specularNdotL, EPSILON_DOT_CLAMP));
			float3 F = BRDF::F_Schlick(material.F0, VdotH);
			float3 specularFactor = visibility * F;
			[branch] if (SharedData::truePBRSettings.OpenPBRSpecular != 0)
			{
				specularFactor = OpenPBR::SpecularFactor(material.F0, material.Roughness, max(specularNdotL, EPSILON_DOT_CLAMP), NdotV, VdotH, OpenPBR::Dielectric, surface.specularCompensation);
			}
			float3 detailedLightColor = context.lightColor * context.detailedShadow;
			lightingOutput.specular = saturate(material.ThinSurfaceSpecularWeight) * D * specularFactor * detailedLightColor * specularNdotL * material.Fuzz.specularThroughput;
			[branch] if (material.Fuzz.weightedAlbedo > 0.0f)
			{
				float3 fuzzReflection = FuzzLobe(L, material.Fuzz.ltc, context.lightDisk) * detailedLightColor;
				float3 fuzzTransmission = Color::PBRMaterialToLinear(surface.backTransmissionAlbedo) * FuzzLobeTransmitted(L, material.Fuzz.ltc, context.lightDisk) *
				                          context.lightColor * context.softShadow * context.backTransmissionVisibility;
				lightingOutput.specular += material.Fuzz.weightedAlbedo * material.Fuzz.color * (fuzzReflection + fuzzTransmission);
			}
		}
	}

	void GetIndirectLobeWeightsThinSurface(out IndirectLobeWeights lobeWeights, IndirectContext context, MaterialProperties material, ThinSurface surface)
	{
		lobeWeights = (IndirectLobeWeights)0;
		float3 diffuseAO = MultiBounceAO(material.BaseColor, material.AO);

		if (IsThinSurfaceMaterial(PBRFlags))
			diffuseAO = saturate(diffuseAO);

		float fuzzThroughput = 1.0f - material.Fuzz.weightedAlbedo;
		float3 substrateThroughput = diffuseAO * (1.0f - surface.specularAlbedo);
		float3 scatteringThroughput = substrateThroughput * Color::LinearToPBRMaterial(fuzzThroughput.xxx);
		lobeWeights.diffuse = Color::LinearToPBRMaterial(Color::PBRMaterialToLinear(surface.reflectionAlbedo * substrateThroughput) * fuzzThroughput +
														 material.Fuzz.weightedAlbedo * material.Fuzz.color * material.AO);
		lobeWeights.frontTransmission = surface.frontTransmissionAlbedo * scatteringThroughput;
		lobeWeights.backTransmission = surface.backTransmissionAlbedo * scatteringThroughput;

		float NdotV = clamp(abs(dot(context.worldNormal, context.viewDir)), EPSILON_DOT_CLAMP, 1.0f);
		lobeWeights.specular = surface.specularAlbedo * material.Fuzz.specularThroughput *
		                       SpecularOcclusion(NdotV, material.Roughness * material.Roughness, material.AO);
	}
#endif

	float GetDirectSpecularNdotV(float NdotV)
	{
#if defined(TREE_ANIM)
		return clamp(NdotV, EPSILON_DOT_CLAMP, 1.0f);
#else
		return saturate(abs(NdotV) + EPSILON_DOT_CLAMP);
#endif
	}

	void GetDirectLightInput(out DirectLightingOutput lightingOutput, DirectContext context, MaterialProperties material, float3x3 tbnTr, float2 uv)
	{
		lightingOutput = (DirectLightingOutput)0;

#if defined(TRUE_PBR)
		if (IsThinSurfaceMaterial(PBRFlags)) {
			float NdotV = saturate(abs(dot(context.worldNormal, context.viewDir)));

			ThinSurface surface = CreateThinSurface(material, NdotV, true, false, true);

			GetDirectLightInputThinSurface(lightingOutput, context, material, surface, true, 0.0f, mul(tbnTr, context.halfVector));

			[branch] if (SharedData::truePBRSettings.EnableMicroShadows != 0)
			{
				float microShadow = lerp(1.0f, ApproximateDirectOcculusion(material.AO, dot(context.worldNormal, context.lightDir)), SharedData::truePBRSettings.MicroShadowStrength);
				lightingOutput.diffuse *= microShadow;
				lightingOutput.specular *= microShadow;
			}

			return;
		}
#endif

		const float3 detailedLightColor = context.lightColor * context.detailedShadow;
		const float3 softLightColor = context.lightColor * context.softShadow;

		const float3 N = context.worldNormal;
		const float3 V = context.viewDir;
		const float3 L = context.lightDir;

#if defined(TRUE_PBR)
		// Coat members exist only on the TRUE_PBR DirectContext.
		const float3 coatN = context.coatWorldNormal;
		const float3 coatV = context.coatViewDir;
		const float3 coatL = context.coatLightDir;
#endif

		float NdotL = dot(N, L);
		float NdotV = dot(N, V);
		float VdotL = dot(V, L);

		float satNdotL = clamp(NdotL, EPSILON_DOT_CLAMP, 1);
		float satVdotL = saturate(VdotL);

#if defined(TREE_ANIM)
		float specularNdotL = saturate(NdotL);
#else
		float specularNdotL = satNdotL;
#endif
		float specularNdotV = GetDirectSpecularNdotV(NdotV);

#if defined(TRUE_PBR) && !defined(LANDSCAPE) && !defined(LODLANDSCAPE)
		[branch] if ((PBRFlags & Flags::HairMarschner) != 0)
		{
			lightingOutput.transmission += softLightColor * GetHairColorMarschner(N, V, L, NdotL, NdotV, VdotL, 0, 1, 0, material, context.lightDisk);
		}
		else
#endif
		{
			const float3 specularLight = LightDisk::SpecularDirection(N, V, L, context.lightDisk);
			const float3 specularH = normalize(V + specularLight);
			const float diskNdotH = saturate(dot(N, specularH));
			const float diskVdotH = saturate(dot(V, specularH));
#if defined(TREE_ANIM)
			specularNdotL = saturate(dot(N, specularLight));
#else
			specularNdotL = clamp(dot(N, specularLight), EPSILON_DOT_CLAMP, 1.0f);
#endif
			float3 F;  // Fresnel reflectance at current (V,H) angle
			float D;
			float smithVisibility = -1.0f;
#if defined(GLINT)
			float3 Fr = SpecularMicrofacetWithGlint(material.Noise, material.Roughness, material.F0, max(specularNdotL, EPSILON_DOT_CLAMP), specularNdotV, diskNdotH, diskVdotH, mul(tbnTr, specularH),
				material.GlintLogMicrofacetDensity, material.GlintMicrofacetRoughness, material.GlintDensityRandomization, material.GlintCache, F, D);
#else
			D = BRDF::D_GGX(material.Roughness, diskNdotH);
			F = BRDF::F_Schlick(material.F0, diskVdotH);
			float3 Fr = SpecularMicrofacetWithFresnel(D, material.Roughness, max(specularNdotL, EPSILON_DOT_CLAMP), specularNdotV, F);
#endif
#if defined(TRUE_PBR)
			// Use the same anisotropy axes for GGX and full Smith visibility.
			[branch] if (material.SpecularAnisotropy > 0.0f)
			{
				float anisotropy = material.SpecularAnisotropy;
				float alphaX = GetAnisotropicAlphaT(material.Roughness, anisotropy);
				float alphaY = max((1.0f - anisotropy) * alphaX, 1e-4f);
				float3 tangent = GetSpecularAnisotropyTangent(N, tbnTr[0], material.AnisotropyRotation);
				float3 bitangent = cross(N, tangent);
				[branch] if (DielectricSpecularModel() != OpenPBR::Legacy || MetalSpecularModel(material) != OpenPBR::Legacy)
					smithVisibility = BRDF::Vis_SmithJointAniso(alphaX, alphaY, max(specularNdotL, EPSILON_DOT_CLAMP), specularNdotV,
						dot(tangent, specularLight), dot(bitangent, specularLight), dot(tangent, V), dot(bitangent, V));
				float anisoD = BRDF::D_AnisoGGX(alphaX, alphaY, diskNdotH, dot(tangent, specularH), dot(bitangent, specularH));
				float isotropicD = BRDF::D_GGX(material.Roughness, diskNdotH);
				D *= anisoD / max(isotropicD, EPSILON_DIVISION);
				Fr = SpecularMicrofacetWithFresnel(D, material.Roughness, max(specularNdotL, EPSILON_DOT_CLAMP), specularNdotV, F);
			}
#endif
			Fr *= material.DirectSpecularEnergyCompensation;
			// OpenPBR albedo scaling: reserve the energy of the compensated GGX lobe.
			float3 kD = 1.0f - saturate(SpecularDirectionalAlbedo(material.F0, material.Roughness, specularNdotV) * material.DirectSpecularEnergyCompensation);
			float3 diffuseMaterialColor = material.BaseColor;
#if defined(TRUE_PBR)
			[branch] if (UseOpenPBRBase())
			{
				Fr = D * BaseSpecularFactor(material, max(specularNdotL, EPSILON_DOT_CLAMP), specularNdotV, diskVdotH, smithVisibility);
				kD = material.BaseSpecular.diffuseThroughput;
			}
			[branch] if (SharedData::truePBRSettings.OpenPBRMetalnessMixing != 0)
				diffuseMaterialColor = material.UnweightedBaseColor;
#endif
			Fr *= LightDisk::GGXNormalization(material.Roughness, context.lightDisk);

			// Approximate the finite emitter with its integrated diffuse cosine.
			float diffuseNdotL = LightDisk::DiffuseCosine(NdotL, context.lightDisk);
			// Final assembly applies the material color once in either scattering mode.
			lightingOutput.diffuse += detailedLightColor * DiffuseBRDFFactor(diffuseNdotL, saturate(abs(NdotV)), VdotL, GetDiffuseRoughness(material), diffuseMaterialColor) * BRDF::Diffuse_Lambert() * kD;
			lightingOutput.specular += Fr * detailedLightColor * specularNdotL;

#if defined(TRUE_PBR) && !defined(LANDSCAPE) && !defined(LODLANDSCAPE)
#	if !defined(TREE_ANIM)
			[branch] if ((PBRFlags & Flags::Subsurface) != 0)
			{
				const float subsurfacePower = 12.234;
				float forwardScatter = exp2(saturate(-VdotL) * subsurfacePower - subsurfacePower);
				if (context.lightDisk.x > 0.0) {
					const float3 cosine = saturate(LightDisk::CosineSamples(-VdotL, context.lightDisk));
					forwardScatter = dot(exp2((cosine - 1.0) * subsurfacePower), float3(0.25, 0.5, 0.25));
				}
				const float incidentCosine = max(LightDisk::DiffuseCosine(NdotL, context.lightDisk), EPSILON_DOT_CLAMP);
				float backScatter = saturate(incidentCosine * material.Thickness + (1.0 - material.Thickness)) * 0.5;
				float subsurface = lerp(backScatter, 1, forwardScatter) * (1.0 - material.Thickness);
				float3 transmissionKD = 1.0f - saturate(SpecularDirectionalAlbedo(material.F0, material.Roughness, saturate(abs(NdotV))));
				[branch] if (UseOpenPBRBase())
					transmissionKD = kD;
				[branch] if (SharedData::truePBRSettings.OpenPBRMetalnessMixing != 0)
					transmissionKD *= 1.0f - material.Metallic;
				lightingOutput.transmission += material.SubsurfaceColor * subsurface * softLightColor * BRDF::Diffuse_Lambert() * transmissionKD;
			}
			else
#	endif
				if ((PBRFlags & Flags::TwoLayer) != 0)
			{
				float coatNdotL = max(specularNdotL, EPSILON_DOT_CLAMP);
				float coatNdotV = saturate(abs(NdotV) + EPSILON_DOT_CLAMP);
				float coatDiffuseCosine = LightDisk::DiffuseCosine(NdotL, context.lightDisk);
				float coatNdotH = diskNdotH;
				float coatVdotH = diskVdotH;
				[branch] if ((PBRFlags & Flags::CoatNormal) != 0)
				{
					coatDiffuseCosine = LightDisk::DiffuseCosine(dot(coatN, coatL), context.lightDisk);
					const float3 coatSpecularLight = LightDisk::SpecularDirection(coatN, coatV, coatL, context.lightDisk);
					const float3 coatSpecularH = normalize(coatV + coatSpecularLight);
					coatNdotL = clamp(dot(coatN, coatSpecularLight), EPSILON_DOT_CLAMP, 1);
					coatNdotV = saturate(abs(dot(coatN, coatV)) + EPSILON_DOT_CLAMP);
					coatNdotH = saturate(dot(coatN, coatSpecularH));
					coatVdotH = saturate(dot(coatV, coatSpecularH));
				}

				float3 coatF;
				float3 coatFr = SpecularMicrofacet(material.CoatRoughness, material.CoatF0, coatNdotL, coatNdotV, coatNdotH, coatVdotH, coatF);

				coatFr *= LightDisk::GGXNormalization(material.CoatRoughness, context.lightDisk);

				float3 coatAlbedo = saturate(SpecularDirectionalAlbedo(material.CoatF0, material.CoatRoughness, coatNdotV));
				[branch] if (SharedData::truePBRSettings.OpenPBRSpecular != 0)
				{
					coatAlbedo = material.LayerSpecular.albedo;
					coatFr = BRDF::D_GGX(material.CoatRoughness, coatNdotH) * OpenPBR::SpecularFactor(material.CoatF0, material.CoatRoughness, coatNdotL, coatNdotV, coatVdotH, OpenPBR::Dielectric, material.LayerSpecular.compensation) * LightDisk::GGXNormalization(material.CoatRoughness, context.lightDisk);
				}
				float3 layerAttenuation = 1 - coatAlbedo * material.CoatStrength;
				lightingOutput.diffuse *= layerAttenuation;
				lightingOutput.specular *= layerAttenuation;

				lightingOutput.coatDiffuse += context.coatLightColor * DiffuseBRDFFactor(coatDiffuseCosine, coatNdotV, dot(coatV, coatL), material.CoatRoughness, material.CoatColor) * BRDF::Diffuse_Lambert() * (1.0f - coatAlbedo);
				lightingOutput.specular += coatFr * context.coatLightColor * coatNdotL * material.CoatStrength;
			}

			[branch] if ((PBRFlags & Flags::Fuzz) != 0)
			{
				float throughput = 1.0f - material.Fuzz.weightedAlbedo;
				float3 diffuseThroughput = Color::LinearToPBRMaterial(throughput.xxx);

				lightingOutput.diffuse *= diffuseThroughput;
				lightingOutput.specular *= material.Fuzz.specularThroughput;
				lightingOutput.transmission *= diffuseThroughput;
				lightingOutput.coatDiffuse *= diffuseThroughput;

				// An invisible layer has no cached LTC, and evaluating the zeroed one is 0 / 0.
				[branch] if (material.Fuzz.weightedAlbedo > 0.0f)
					lightingOutput.specular += material.Fuzz.weightedAlbedo * material.Fuzz.color * FuzzLobe(L, material.Fuzz.ltc, context.lightDisk) * detailedLightColor;
			}
#endif
		}

		[branch] if (SharedData::truePBRSettings.EnableMicroShadows != 0)
		{
			float microShadow = lerp(1.0, ApproximateDirectOcculusion(material.AO, NdotL), SharedData::truePBRSettings.MicroShadowStrength);
			lightingOutput.diffuse *= microShadow;
			lightingOutput.specular *= microShadow;
#if defined(TRUE_PBR)
			lightingOutput.coatDiffuse *= microShadow;
#endif
		}
	}

	void GetIndirectLobeWeights(out IndirectLobeWeights lobeWeights, IndirectContext context, MaterialProperties material)
	{
		lobeWeights = (IndirectLobeWeights)0;

#if defined(TRUE_PBR)
		if (IsThinSurfaceMaterial(PBRFlags)) {
			float NdotV = saturate(abs(dot(context.worldNormal, context.viewDir)));
			ThinSurface surface = CreateThinSurface(material, NdotV, true);

			GetIndirectLobeWeightsThinSurface(lobeWeights, context, material, surface);

			return;
		}
#endif

		const float3 N = context.worldNormal;
		const float3 V = context.viewDir;

#if defined(TREE_ANIM)
		float NdotV = saturate(dot(GetThinSurfaceNormal(N, V), V));
#else
		float NdotV = saturate(dot(N, V));
#endif

#if defined(TRUE_PBR) && !defined(LANDSCAPE) && !defined(LODLANDSCAPE)
		[branch] if ((PBRFlags & Flags::HairMarschner) != 0)
		{
			float3 L = normalize(V - N * dot(V, N));
			float NdotL = dot(N, L);
			float VdotL = dot(V, L);
			lobeWeights.diffuse = GetHairColorMarschner(N, V, L, NdotL, NdotV, VdotL, 1, 0, 0.2, material);
		}
		else
#endif
		{
			float3 diffuseMaterialColor = material.BaseColor;
#if defined(TRUE_PBR)
			[branch] if (SharedData::truePBRSettings.OpenPBRMetalnessMixing != 0)
				diffuseMaterialColor = material.UnweightedBaseColor;
#endif
			lobeWeights.diffuse = DiffuseLobeWeight(NdotV, GetDiffuseRoughness(material), diffuseMaterialColor);

#if defined(TRUE_PBR) && !defined(LANDSCAPE) && !defined(LODLANDSCAPE)
#	if !defined(TREE_ANIM)
			[branch] if ((PBRFlags & Flags::Subsurface) != 0)
			{
				lobeWeights.diffuse += material.SubsurfaceColor * (1 - material.Thickness) / Math::PI;
			}
#	endif
#endif
			float specularNdotV = GetDirectSpecularNdotV(dot(N, V));
			float3 specularEnergyCompensation = BRDF::GGXEnergyCompensation(material.Roughness, specularNdotV, material.F0);
			lobeWeights.specular = saturate(SpecularDirectionalAlbedo(material.F0, material.Roughness, specularNdotV) * specularEnergyCompensation);

			// Energy conservation: diffuse receives only what specular does not reflect
			float3 diffuseThroughput = 1.0f - lobeWeights.specular;
#if defined(TRUE_PBR)
			[branch] if (UseOpenPBRBase())
			{
				OpenPBR::BaseLobes lobes = material.BaseSpecular;
				// Reuse the direct LUT result when the ambient normal and view give the same cosine.
				[branch] if (lobes.NdotV != specularNdotV)
					lobes = CreateBaseSpecularLobes(material, specularNdotV);
				lobeWeights.specular = lobes.specularAlbedo;
				diffuseThroughput = lobes.diffuseThroughput;
			}
			[branch] if (SharedData::truePBRSettings.OpenPBRMetalnessMixing != 0)
				lobeWeights.diffuse *= 1.0f - material.Metallic;
#endif
			lobeWeights.diffuse *= diffuseThroughput;

#if defined(TRUE_PBR) && !defined(LANDSCAPE) && !defined(LODLANDSCAPE)
			[branch] if ((PBRFlags & Flags::TwoLayer) != 0)
			{
				float2 coatSpecularBRDF = BRDF::EnvBRDF(material.CoatRoughness, NdotV);
				float3 coatSpecularLobeSpecular = saturate(material.CoatF0 * coatSpecularBRDF.x + coatSpecularBRDF.y);
				[branch] if (SharedData::truePBRSettings.OpenPBRSpecular != 0)
				{
					coatSpecularLobeSpecular = OpenPBR::DielectricEnergy(material.CoatF0, material.CoatRoughness, NdotV).albedo;
				}

				float3 layerAttenuation = 1 - coatSpecularLobeSpecular * material.CoatStrength;
				lobeWeights.diffuse *= layerAttenuation;
				lobeWeights.specular *= layerAttenuation;

				[branch] if ((PBRFlags & Flags::ColoredCoat) != 0)
				{
					float3 coatDiffuseLobeWeight = DiffuseLobeWeight(NdotV, material.CoatRoughness, material.CoatColor) * (1 - coatSpecularLobeSpecular);
					lobeWeights.diffuse += coatDiffuseLobeWeight * material.CoatStrength;
				}
				lobeWeights.specular += coatSpecularLobeSpecular * material.CoatStrength;
			}
#endif
		}

		// Apply ambient occlusion with multi-bounce approximation
		lobeWeights.diffuse *= MultiBounceAO(material.BaseColor, material.AO);
		float alpha = material.Roughness * material.Roughness;
		lobeWeights.specular *= SpecularOcclusion(NdotV, alpha, material.AO);

#if defined(TRUE_PBR) && !defined(LANDSCAPE) && !defined(LODLANDSCAPE)
		[branch] if ((PBRFlags & Flags::Fuzz) != 0 && (PBRFlags & Flags::HairMarschner) == 0)
		{
			lobeWeights.diffuse = Color::LinearToPBRMaterial(Color::PBRMaterialToLinear(lobeWeights.diffuse) * (1.0f - material.Fuzz.weightedAlbedo) + material.Fuzz.weightedAlbedo * material.Fuzz.color * material.AO);
			lobeWeights.specular *= material.Fuzz.specularThroughput;
		}
#endif
	}
}

#endif  // __PBR_DEPENDENCY_HLSL__
