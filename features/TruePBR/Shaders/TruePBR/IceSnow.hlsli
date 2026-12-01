#ifndef TRUE_PBR_ICE_SNOW_HLSLI
#define TRUE_PBR_ICE_SNOW_HLSLI

// A finite, nonabsorbing snow-dusting layer. Its diffuse reflectance R leaves
// at most T = 1 - R for light crossing it. This is an optical-layer approximation,
// not a snow thickness measurement. Ice supplies the illumination and its colour.
namespace PBR
{
	namespace IceSnow
	{
		float3 ExitTransmittance(float3 snowReflectance)
		{
			return 1.0f - saturate(snowReflectance);
		}

		void AddDirect(inout DirectLightingOutput output, MaterialProperties material, float3 slabScattering,
			float3 frontLight, float3 backLight, float lightInterface, float iceNdotL, bool frontLit)
		{
			float3 weight = frontLit ? material.IceSnowFrontScattering : material.IceSnowTransmission;
			float3 receivedLight = slabScattering;
			if (!frontLit) {
				// The snow redistributes the clear beam diffusely instead of showing a
				// refracted view or a narrow ice transmission highlight through the snow.
				receivedLight += material.IceViewTransmittance * lightInterface * iceNdotL * BRDF::Diffuse_Lambert();
			}
			output.transmission += material.IceHeightAttenuation * weight * receivedLight * (frontLit ? frontLight : backLight);
		}

		void AddIndirect(inout IndirectLobeWeights weights, MaterialProperties material, float slabWeight,
			float3 frontScattering, float3 backScattering)
		{
			// Front-side illumination crosses snow on entry and exit (T squared).
			weights.diffuse += material.IceHeightAttenuation * material.IceSnowFrontScattering * slabWeight * frontScattering;
			// Light arriving through the ice crosses snow once. Route even the clear
			// beam to diffuse transmitted ambient; snow never exposes a clear view.
			weights.backTransmission += material.IceHeightAttenuation * material.IceSnowTransmission *
			                            (slabWeight * backScattering + material.IceViewTransmittance);
		}
	}

}

#endif
