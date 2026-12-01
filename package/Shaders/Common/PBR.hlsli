#ifndef __PBR_DEPENDENCY_HLSL__
#define __PBR_DEPENDENCY_HLSL__
#include "Common/LightingCommon.hlsli"

#include "Common/BRDF.hlsli"
#include "Common/Color.hlsli"
#include "Common/Math.hlsli"
#include "Common/PBRMath.hlsli"
#include "Common/Shading.hlsli"
#include "Common/SharedData.hlsli"
#include "TruePBR/IceSnow.hlsli"

namespace PBR
{
#if defined(GLINT)
	float3 SpecularMicrofacetWithGlint(float noise, float roughness, float3 F0, float NdotL, float NdotV, float NdotH, float VdotH, float glintH,
		float logDensity, float microfacetRoughness, float densityRandomization, Glints::GlintCachedVars glintCache,
		out float3 F)
	{
		float D = BRDF::D_GGX(roughness, NdotH);
		[branch] if (logDensity > 1.1)
		{
			float D_max = BRDF::D_GGX(roughness, 1);
			D = Glints::SampleGlints2023NDF(noise, logDensity, microfacetRoughness, densityRandomization, glintCache, glintH, D, D_max).x;
		}
		float G = BRDF::Vis_SmithJointApprox(roughness, NdotV, NdotL);
		F = BRDF::F_Schlick(F0, VdotH);

		return D * G * F;
	}
#endif

	float3 GetHairDiffuseColorMarschner(float3 N, float3 V, float3 L, float NdotL, float NdotV, float VdotL, float backlit, float area, MaterialProperties material)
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
		float B[] = {
			area + material.Roughness,
			area + material.Roughness / 2,
			area + material.Roughness * 2
		};

		float hairIOR = HairIOR();
		float F0 = IORToF0(hairIOR);

		float3 Tp;
		float Mp, Np, Fp, a, h, f;
		float ThetaH = NdotL + NdotV;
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

	float3 GetHairDiffuseAttenuationKajiyaKay(float3 N, float3 V, float3 L, float NdotL, float NdotV, float shadow, MaterialProperties material)
	{
		float3 S = 0;

		float diffuseKajiya = 1 - abs(NdotL);

		float3 fakeN = normalize(V - N * NdotV);
		const float wrap = 1;
		float wrappedNdotL = saturate((dot(fakeN, L) + wrap) / ((1 + wrap) * (1 + wrap)));
		float diffuseScatter = (1 / Math::PI) * lerp(wrappedNdotL, diffuseKajiya, 0.33);
		float luma = Color::RGBToLuminance(material.BaseColor);
		float3 scatterTint = pow(material.BaseColor / max(luma, 1e-5), 1 - shadow);
		S += sqrt(material.BaseColor) * diffuseScatter * scatterTint;

		return S;
	}

	float3 GetHairColorMarschner(float3 N, float3 V, float3 L, float NdotL, float NdotV, float VdotL, float shadow, float backlit, float area, MaterialProperties material)
	{
		float3 color = 0;

		color += GetHairDiffuseColorMarschner(N, V, L, NdotL, NdotV, VdotL, backlit, area, material);
		color += GetHairDiffuseAttenuationKajiyaKay(N, V, L, NdotL, NdotV, shadow, material);

		return color;
	}

	struct ThinSurface
	{
		float3 reflectionAlbedo;
		float3 frontTransmissionAlbedo;
		float3 backTransmissionAlbedo;
		float3 specularAlbedo;
		float3 fuzzColor;
		float fuzzAlbedo;
		float fuzzRoughness;
	};

	ThinSurface CreateThinSurface(MaterialProperties material, float NdotV, bool doSpecular, bool reflectionIncludesBaseColor = true)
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
#if !defined(LANDSCAPE) && !defined(LODLANDSCAPE)
		else if ((PBRFlags & Flags::Ice) != 0)
		{
			// Through the sheet, light loses what the ice absorbs and what the exit face reflects. Mixed in linear, then encoded.
			float3 transmittance = material.IceTransmissionWeight * material.IceViewTransmittance *
			                       IceInterfaceTransmittance(material.Roughness, NdotV, material.IceEnergyCompensation.y);
			surface.backTransmissionAlbedo = Color::LinearToPBRMaterial(transmittance * Color::PBRMaterialToLinear(saturate(material.BaseColor)));
			surface.reflectionAlbedo *= 1.0f - material.IceTransmissionWeight;
		}
#endif

		[branch] if (doSpecular)
		{
			surface.specularAlbedo = saturate(material.ThinSurfaceSpecularWeight) * saturate(SpecularDirectionalAlbedo(material.F0, material.Roughness, NdotV));
			[branch] if ((PBRFlags & Flags::Fuzz) != 0)
			{
				surface.fuzzRoughness = clamp(material.Roughness, 0.01f, 1.0f);
				surface.fuzzAlbedo = saturate(saturate(material.FuzzWeight) * FuzzDirectionalAlbedo(NdotV, surface.fuzzRoughness));
				surface.fuzzColor = saturate(material.FuzzColor);
			}
		}
		return surface;
	}

	void GetDirectLightInputThinSurface(out DirectLightingOutput lightingOutput, DirectContext context, MaterialProperties material,
		ThinSurface surface, bool doSpecular, float wrap, float glintH = 0.0f)
	{
		lightingOutput = (DirectLightingOutput)0;
		float3 N = context.worldNormal;
		float3 V = context.viewDir;
		float3 L = context.lightDir;
		float NdotL = dot(N, L);
		float3 specularNormal = GetThinSurfaceNormal(N, V);
		float NdotV = clamp(dot(specularNormal, V), EPSILON_DOT_CLAMP, 1.0f);
		float specularNdotL = saturate(dot(specularNormal, L));
		float fuzzThroughput = 1.0f - surface.fuzzAlbedo;
		float3 scatteringThroughput = (1.0f - surface.specularAlbedo) * fuzzThroughput;
		float3 irradiance = context.lightColor * BRDF::Diffuse_Lambert() * scatteringThroughput;
		float3 shineThroughAlbedo = (PBRFlags & Flags::Subsurface) != 0 ? material.BaseColor : 0.0f;
		GetThinSurfaceDirectScattering(surface.reflectionAlbedo, surface.frontTransmissionAlbedo, surface.backTransmissionAlbedo, shineThroughAlbedo,
			material.Thickness, irradiance, NdotL, wrap, context.detailedShadow, float2(context.softShadow, context.softShadow * context.backTransmissionVisibility),
			lightingOutput.diffuse, lightingOutput.transmission);

		[branch] if (doSpecular)
		{
			float3 H = context.halfVector;
			float NdotH = saturate(dot(specularNormal, H));
			float VdotH = saturate(dot(V, H));
			float D = BRDF::D_GGX(material.Roughness, NdotH);
#if defined(GLINT)
			[branch] if (material.GlintLogMicrofacetDensity > 1.1f)
			{
				float Dmax = BRDF::D_GGX(material.Roughness, 1.0f);
				D = Glints::SampleGlints2023NDF(material.Noise, material.GlintLogMicrofacetDensity, material.GlintMicrofacetRoughness,
					material.GlintDensityRandomization, material.GlintCache, glintH, D, Dmax)
				        .x;
			}
#endif
			float visibility = BRDF::Vis_SmithJoint(material.Roughness, NdotV, max(specularNdotL, EPSILON_DOT_CLAMP));
			float3 F = BRDF::F_Schlick(material.F0, VdotH);
			float3 detailedLightColor = context.lightColor * context.detailedShadow;
			lightingOutput.specular = saturate(material.ThinSurfaceSpecularWeight) * D * visibility * F * detailedLightColor * specularNdotL * fuzzThroughput;
			[branch] if (surface.fuzzAlbedo > 0.0f)
			{
				float3 fuzzReflection = FuzzLobe(L, V, specularNormal, NdotV, surface.fuzzRoughness) * detailedLightColor;
				float3 fuzzTransmission = surface.backTransmissionAlbedo * FuzzLobeTransmitted(L, V, specularNormal, NdotV, surface.fuzzRoughness) *
				                          context.lightColor * context.softShadow * context.backTransmissionVisibility;
				lightingOutput.specular += surface.fuzzAlbedo * surface.fuzzColor * (fuzzReflection + fuzzTransmission);
			}
		}
	}

	void GetIndirectLobeWeightsThinSurface(out IndirectLobeWeights lobeWeights, IndirectContext context, MaterialProperties material, ThinSurface surface)
	{
		lobeWeights = (IndirectLobeWeights)0;
		float3 diffuseAO = MultiBounceAO(material.BaseColor, material.AO);
		if (IsThinSurfaceMaterial(PBRFlags))
			diffuseAO = saturate(diffuseAO);
		float3 scatteringThroughput = diffuseAO * (1.0f - surface.specularAlbedo) * (1.0f - surface.fuzzAlbedo);
		lobeWeights.diffuse = surface.reflectionAlbedo * scatteringThroughput + surface.fuzzAlbedo * surface.fuzzColor * material.AO;
		lobeWeights.frontTransmission = surface.frontTransmissionAlbedo * scatteringThroughput;
		lobeWeights.backTransmission = surface.backTransmissionAlbedo * scatteringThroughput;
		float NdotV = clamp(abs(dot(context.worldNormal, context.viewDir)), EPSILON_DOT_CLAMP, 1.0f);
		lobeWeights.specular = surface.specularAlbedo * (1.0f - surface.fuzzAlbedo) *
		                       SpecularOcclusion(NdotV, material.Roughness * material.Roughness, material.AO);
	}

	void GetDirectLightInput(out DirectLightingOutput lightingOutput, DirectContext context, MaterialProperties material, float3x3 tbnTr, float2 uv)
	{
		lightingOutput = (DirectLightingOutput)0;
		if (IsThinSurfaceMaterial(PBRFlags)) {
			// Direct diffuse receives BaseColor at the call site.
			ThinSurface surface = CreateThinSurface(material, saturate(abs(dot(context.worldNormal, context.viewDir))), true, false);
			GetDirectLightInputThinSurface(lightingOutput, context, material, surface, true, 0.0f, mul(tbnTr, context.halfVector).x);
			[branch] if (SharedData::truePBRSettings.EnableMicroShadows != 0)
			{
				float microShadow = lerp(1.0f, ApproximateDirectOcculusion(material.AO, dot(context.worldNormal, context.lightDir)), SharedData::truePBRSettings.MicroShadowStrength);
				lightingOutput.diffuse *= microShadow;
				lightingOutput.specular *= microShadow;
			}
			return;
		}
		const float3 detailedLightColor = context.lightColor * context.detailedShadow;
		const float3 softLightColor = context.lightColor * context.softShadow;

		const float3 N = context.worldNormal;
		const float3 V = context.viewDir;
		const float3 L = context.lightDir;
		const float3 H = context.halfVector;

		const float3 coatN = context.coatWorldNormal;
		const float3 coatV = context.coatViewDir;
		const float3 coatL = context.coatLightDir;
		const float3 coatH = context.coatHalfVector;

		float NdotL = dot(N, L);
		float NdotV = dot(N, V);
		float VdotL = dot(V, L);
		float NdotH = dot(N, H);
		float VdotH = dot(V, H);

		float satNdotL = clamp(NdotL, EPSILON_DOT_CLAMP, 1);
		float satNdotV = saturate(abs(NdotV) + EPSILON_DOT_CLAMP);
		float satVdotL = saturate(VdotL);
		float satNdotH = saturate(NdotH);
		float satVdotH = saturate(VdotH);

#if defined(TREE_ANIM)
		float specularNdotL = saturate(NdotL);
		float specularNdotV = clamp(NdotV, EPSILON_DOT_CLAMP, 1.0f);
#else
		float specularNdotL = satNdotL;
		float specularNdotV = satNdotV;
#endif

#if !defined(LANDSCAPE) && !defined(LODLANDSCAPE)
		[branch] if ((PBRFlags & Flags::HairMarschner) != 0)
		{
			lightingOutput.transmission += softLightColor * GetHairColorMarschner(N, V, L, NdotL, NdotV, VdotL, 0, 1, 0, material);
		}
		else
#endif
		{
			float3 F;  // Fresnel reflectance at current (V,H) angle
#if defined(GLINT)
			float3 Fr = SpecularMicrofacetWithGlint(material.Noise, material.Roughness, material.F0, max(specularNdotL, EPSILON_DOT_CLAMP), specularNdotV, satNdotH, satVdotH, mul(tbnTr, H).x,
				material.GlintLogMicrofacetDensity, material.GlintMicrofacetRoughness, material.GlintDensityRandomization, material.GlintCache, F);
#else
			float3 Fr = SpecularMicrofacet(material.Roughness, material.F0, max(specularNdotL, EPSILON_DOT_CLAMP), specularNdotV, satNdotH, satVdotH, F);
#endif
#if defined(TREE_ANIM)
			float3 kD = 1.0f - saturate(SpecularDirectionalAlbedo(material.F0, material.Roughness, saturate(abs(NdotV))));
#else
			float3 kD = 1 - F;
#endif
#if !defined(LANDSCAPE) && !defined(LODLANDSCAPE)
			[branch] if ((PBRFlags & Flags::Ice) != 0)
			{
				// Exact Fresnel and energy-compensated lobes. Glints shape the reflection only.
				float D = BRDF::D_GGX(material.Roughness, satNdotH);
#	if defined(GLINT)
				[branch] if (material.GlintLogMicrofacetDensity > 1.1f)
				{
					float Dmax = BRDF::D_GGX(material.Roughness, 1.0f);
					D = Glints::SampleGlints2023NDF(material.Noise, material.GlintLogMicrofacetDensity, material.GlintMicrofacetRoughness,
						material.GlintDensityRandomization, material.GlintCache, mul(tbnTr, H).x, D, Dmax)
					        .x;
				}
#	endif
				float visibility = BRDF::Vis_SmithJoint(material.Roughness, specularNdotV, max(specularNdotL, EPSILON_DOT_CLAMP));
				F = BRDF::F_DielectricCos(Constants::IceIOR, satVdotH);
				Fr = D * visibility * F * material.IceEnergyCompensation.x;

				// The opaque surface and the ice volume share the incident energy. Clear ice has no diffuse backing layer.
				float iceNdotL = saturate(abs(NdotL));
				float lightInterface = IceInterfaceTransmittance(material.Roughness, iceNdotL, material.IceEnergyCompensation.x);
				kD = (1.0f - material.IceTransmissionWeight) * lightInterface;
				float3 refractedLight = refract(-L, NdotL >= 0.0f ? N : -N, 1.0f / Constants::IceIOR);
				float phase[Constants::IceScatteringOctaves];
				IceOctavePhases(dot(refractedLight, -material.IceRefractedView), phase);
				float lightCosine = IceRefractedCosine(iceNdotL);
				float scatteringInterfaces = lightInterface * material.IceViewInterface * iceNdotL * context.iceSunScatteringScale;
				float3 slabScattering = IceSlabScattering(material.IceExtinction, material.IceScatteringAlbedo, material.IceMultipleScatteringTail, material.IceDepth, lightCosine, material.IceViewCosine,
											material.IceViewAttenuation, phase, NdotL < 0.0f, 1.0f - context.iceSunPathWeight) *
				                        scatteringInterfaces;
				// Single scattering marched through the shadow map already carries the light's occlusion
				float3 marchedScattering = context.iceSunPathWeight * material.IceScattering * phase[0] * context.iceSunPath / lightCosine * scatteringInterfaces;

				[branch] if (NdotL >= 0.0f)
				{
					lightingOutput.transmission += material.IceHeightAttenuation * material.IceTransmissionWeight * (slabScattering * detailedLightColor + marchedScattering * context.lightColor);
				}
				else
				{
					// A light behind the ice enters through the clear share of the far side. Its unscattered part leaves through the exit face, which carries the leaving-side compensation.
					float3 backLightColor = softLightColor * context.backTransmissionVisibility * material.IceTransmissionWeight;
					float transmission = IceTransmissionLobe(material.Roughness, N, V, L) * material.IceEnergyCompensation.y;
					lightingOutput.transmission += material.IceHeightAttenuation * ((slabScattering + transmission * material.IceViewAttenuation) * backLightColor +
																					   marchedScattering * context.lightColor * context.backTransmissionVisibility * material.IceTransmissionWeight);
				}
				if ((PBRFlags & Flags::IceSnow) != 0)
					IceSnow::AddDirect(lightingOutput, material, slabScattering + marchedScattering, detailedLightColor,
						softLightColor * context.backTransmissionVisibility, lightInterface, iceNdotL, NdotL >= 0.0f);
			}
#endif

			lightingOutput.diffuse += detailedLightColor * satNdotL * BRDF::Diffuse_Lambert() * kD;
			lightingOutput.specular += Fr * detailedLightColor * specularNdotL;

#if !defined(LANDSCAPE) && !defined(LODLANDSCAPE)
			[branch] if ((PBRFlags & Flags::Fuzz) != 0)
			{
				float3 fuzzSpecular = SpecularMicroflakes(material.Roughness, material.FuzzColor, max(specularNdotL, EPSILON_DOT_CLAMP), specularNdotV, satNdotH, satVdotH) * detailedLightColor * specularNdotL;
				lightingOutput.specular = lerp(lightingOutput.specular, fuzzSpecular, material.FuzzWeight);
			}

#	if !defined(TREE_ANIM)
			[branch] if ((PBRFlags & Flags::Subsurface) != 0)
			{
				const float subsurfacePower = 12.234;
				float forwardScatter = exp2(saturate(-VdotL) * subsurfacePower - subsurfacePower);
				float backScatter = saturate(satNdotL * material.Thickness + (1.0 - material.Thickness)) * 0.5;
				float subsurface = lerp(backScatter, 1, forwardScatter) * (1.0 - material.Thickness);
				lightingOutput.transmission += material.SubsurfaceColor * subsurface * softLightColor * BRDF::Diffuse_Lambert() * kD;
			}
			else
#	endif
				if ((PBRFlags & Flags::TwoLayer) != 0)
			{
				float coatNdotL = satNdotL;
				float coatNdotV = satNdotV;
				float coatNdotH = satNdotH;
				float coatVdotH = satVdotH;
				[branch] if ((PBRFlags & Flags::CoatNormal) != 0)
				{
					coatNdotL = clamp(dot(coatN, coatL), EPSILON_DOT_CLAMP, 1);
					coatNdotV = saturate(abs(dot(coatN, coatV)) + EPSILON_DOT_CLAMP);
					coatNdotH = saturate(dot(coatN, coatH));
					coatVdotH = saturate(dot(coatV, coatH));
				}

				float3 coatF;
				float3 coatFr = SpecularMicrofacet(material.CoatRoughness, material.CoatF0, coatNdotL, coatNdotV, coatNdotH, coatVdotH, coatF);

				float3 layerAttenuation = 1 - coatF * material.CoatStrength;
				lightingOutput.diffuse *= layerAttenuation;
				lightingOutput.specular *= layerAttenuation;

				lightingOutput.coatDiffuse += context.coatLightColor * coatNdotL * BRDF::Diffuse_Lambert();
				lightingOutput.specular += coatFr * context.coatLightColor * coatNdotL * material.CoatStrength;
			}
#endif
		}

		[branch] if (SharedData::truePBRSettings.EnableMicroShadows != 0)
		{
			float microShadow = lerp(1.0, ApproximateDirectOcculusion(material.AO, NdotL), SharedData::truePBRSettings.MicroShadowStrength);
			lightingOutput.diffuse *= microShadow;
			lightingOutput.specular *= microShadow;
			lightingOutput.coatDiffuse *= microShadow;
		}
	}

	void GetIndirectLobeWeights(out IndirectLobeWeights lobeWeights, IndirectContext context, MaterialProperties material)
	{
		lobeWeights = (IndirectLobeWeights)0;
		if (IsThinSurfaceMaterial(PBRFlags)) {
			ThinSurface surface = CreateThinSurface(material, saturate(abs(dot(context.worldNormal, context.viewDir))), true);
			GetIndirectLobeWeightsThinSurface(lobeWeights, context, material, surface);
			return;
		}

		const float3 N = context.worldNormal;
		const float3 V = context.viewDir;

#if defined(TREE_ANIM)
		float NdotV = saturate(dot(GetThinSurfaceNormal(N, V), V));
#else
		float NdotV = saturate(dot(N, V));
#endif

#if !defined(LANDSCAPE) && !defined(LODLANDSCAPE)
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
			lobeWeights.diffuse = material.BaseColor;

#if !defined(LANDSCAPE) && !defined(LODLANDSCAPE)
#	if !defined(TREE_ANIM)
			[branch] if ((PBRFlags & Flags::Subsurface) != 0)
			{
				lobeWeights.diffuse += material.SubsurfaceColor * (1 - material.Thickness) / Math::PI;
			}
#	endif
			[branch] if ((PBRFlags & Flags::Fuzz) != 0)
			{
				lobeWeights.diffuse += material.FuzzColor * material.FuzzWeight;
			}
#endif
#if defined(TREE_ANIM)
			lobeWeights.specular = saturate(SpecularDirectionalAlbedo(material.F0, material.Roughness, NdotV));
#else
			lobeWeights.specular = SpecularDirectionalAlbedo(material.F0, material.Roughness, NdotV);
#endif

			// Energy conservation: diffuse receives only what specular does not reflect
			lobeWeights.diffuse *= 1 - lobeWeights.specular;

#if !defined(LANDSCAPE) && !defined(LODLANDSCAPE)
			[branch] if ((PBRFlags & Flags::Ice) != 0)
			{
				// The base texture colors the opaque share at the surface; the transmitting share is the scattering volume.
				lobeWeights.specular *= material.IceEnergyCompensation.x;
				float isotropicPhase[Constants::IceScatteringOctaves];
				[unroll] for (uint octave = 0; octave < Constants::IceScatteringOctaves; octave++)
					isotropicPhase[octave] = 1.0f / (4.0f * Math::PI);
				float slabWeight = Math::PI * Constants::IceDiffuseInterfaceTransmittance * material.IceViewInterface;
				float3 frontScattering = IceSlabScattering(material.IceExtinction, material.IceScatteringAlbedo, material.IceMultipleScatteringTail, material.IceDepth, Constants::IceDiffuseRefractedCosine, material.IceViewCosine, material.IceViewAttenuation, isotropicPhase, false, 1.0f);
				lobeWeights.diffuse = material.IceHeightAttenuation * material.IceTransmissionWeight * slabWeight * frontScattering +
				                      (1.0f - material.IceTransmissionWeight) * material.BaseColor * material.IceViewInterface;
				float3 backScattering = IceSlabScattering(material.IceExtinction, material.IceScatteringAlbedo, material.IceMultipleScatteringTail, material.IceDepth, Constants::IceDiffuseRefractedCosine, material.IceViewCosine, material.IceViewAttenuation, isotropicPhase, true, 1.0f);
				lobeWeights.backTransmission = material.IceHeightAttenuation * material.IceTransmissionWeight * slabWeight *
				                               backScattering;
				// The clear share sees through the ice instead
				lobeWeights.iceTransmission = material.IceHeightAttenuation * material.IceTransmissionWeight * material.IceViewTransmittance;
				// A parallel back face reflects part of that light out along the mirror direction
				lobeWeights.specular += lobeWeights.iceTransmission * lobeWeights.specular * material.IceViewTransmittance;
				if ((PBRFlags & Flags::IceSnow) != 0)
					IceSnow::AddIndirect(lobeWeights, material, slabWeight, frontScattering, backScattering);
			}
#endif

#if !defined(LANDSCAPE) && !defined(LODLANDSCAPE)
			[branch] if ((PBRFlags & Flags::TwoLayer) != 0)
			{
				float2 coatSpecularBRDF = BRDF::EnvBRDF(material.CoatRoughness, NdotV);
				float3 coatSpecularLobeSpecular = material.CoatF0 * coatSpecularBRDF.x + coatSpecularBRDF.y;

				float3 layerAttenuation = 1 - coatSpecularLobeSpecular * material.CoatStrength;
				lobeWeights.diffuse *= layerAttenuation;
				lobeWeights.specular *= layerAttenuation;

				[branch] if ((PBRFlags & Flags::ColoredCoat) != 0)
				{
					float3 coatDiffuseLobeWeight = material.CoatColor * (1 - coatSpecularLobeSpecular);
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
	}
}

#endif  // __PBR_DEPENDENCY_HLSL__
