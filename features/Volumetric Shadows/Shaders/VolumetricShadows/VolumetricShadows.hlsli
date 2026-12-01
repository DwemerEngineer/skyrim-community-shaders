#ifndef __VOLUMETRIC_SHADOWS_HLSLI__
#define __VOLUMETRIC_SHADOWS_HLSLI__

// Variance Shadow Maps (VSM)
// Chebyshev's inequality on filtered depth moments

namespace VolumetricShadows
{
	Texture2D<float2> SharedShadowMap : register(t18);

	static const float VSM_MIN_VARIANCE = 0.00001;
	static const float VSM_BLEEDING_REDUCTION = 0.2;

	// Chebyshev upper bound on P(X >= t)
	// moments.x = mean(z), moments.y = mean(z^2)
	float ComputeVSM(float2 moments, float depth)
	{
		float variance = max(moments.y - moments.x * moments.x, VSM_MIN_VARIANCE);
		float d = depth - moments.x;
		float pMax = variance / (variance + d * d);
		return (depth <= moments.x) ? 1.0 : pMax;
	}

	// Reduces light bleeding by remapping shadow values below a threshold to zero
	float ReduceBleeding(float shadow, float amount)
	{
		return saturate((shadow - amount) / (1.0 - amount));
	}

	// Sample a single cascade for VSM shadow
	float SampleVSMCascade3D(
		uint cascadeIndex,
		float noise,
		uint sampleCount,
		float rcpSampleCount,
		float3 startPositionLS,
		float3 endPositionLS,
		out float firstSample)
	{
		float shadow = 0.0;
		firstSample = 1.0;

		[loop] for (uint k = 0; k < sampleCount; k++)
		{
			float t = (float(k) + noise) * rcpSampleCount;
			float3 samplePosLS = lerp(endPositionLS, startPositionLS, t);

			float2 moments = SharedShadowMap.SampleLevel(LinearSampler, samplePosLS.xy, 1u - cascadeIndex);
			float lit = ComputeVSM(moments, samplePosLS.z);

			// Last to set firstSample is start position
			firstSample = lit;

			shadow += lit;
		}

		return shadow * rcpSampleCount;
	}

	float GetVSMShadow3D(float3 startPosition, float3 endPosition, float noise, uint baseSampleCount, out float surfaceShadow)
	{
		DirectionalShadowLightData directionalShadowLightData = DirectionalShadowLights[0];

		// View-space z — matches the linear cascade split distances from BSShadowDirectionalLight.
		float3 midPosition = (startPosition + endPosition) * 0.5;
		float shadowMapDepth = SharedData::GetScreenDepth(FrameBuffer::GetShadowDepth(midPosition));

		// Cascade projections are world-space; positions come in camera-relative.
		startPosition += FrameBuffer::CameraPosAdjust.xyz;
		endPosition += FrameBuffer::CameraPosAdjust.xyz;

		// Early out beyond cascade range
		if (shadowMapDepth >= directionalShadowLightData.EndSplitDistances.y) {
			surfaceShadow = 1.0;
			return 1.0;
		}

		// Reduce over distance
		float fade = saturate(shadowMapDepth / directionalShadowLightData.EndSplitDistances.y);

		uint sampleCount = max(1, ceil(float(baseSampleCount) * (1.0 - fade)));
		float rcpSampleCount = rcp(sampleCount);

		// Compute cascade blend factor
		float cascadeSelect = saturate((shadowMapDepth - directionalShadowLightData.StartSplitDistances.y) / (directionalShadowLightData.EndSplitDistances.x - directionalShadowLightData.StartSplitDistances.y));

		// Determine which cascade(s) to sample
		uint primaryCascade = uint(cascadeSelect);
		bool needsBlending = (cascadeSelect > 0.0) && (cascadeSelect < 1.0);

		// Transform ray to light space for primary cascade
		float4x4 shadowProj = directionalShadowLightData.ShadowProj[primaryCascade];
		float3 startLS = mul(shadowProj, float4(startPosition, 1)).xyz;
		float3 endLS = mul(shadowProj, float4(endPosition, 1)).xyz;
		startLS.xy = saturate(startLS.xy);
		endLS.xy = saturate(endLS.xy);

		// Sample primary cascade
		float primaryFirstSample;
		float shadow = SampleVSMCascade3D(primaryCascade, noise, sampleCount, rcpSampleCount, startLS, endLS, primaryFirstSample);
		surfaceShadow = primaryFirstSample;

		// Blend with secondary cascade if needed
		[branch] if (needsBlending)
		{
			uint secondaryCascade = 1 - primaryCascade;

			shadowProj = directionalShadowLightData.ShadowProj[secondaryCascade];
			startLS = mul(shadowProj, float4(startPosition, 1)).xyz;
			endLS = mul(shadowProj, float4(endPosition, 1)).xyz;
			startLS.xy = saturate(startLS.xy);
			endLS.xy = saturate(endLS.xy);

			float secondaryFirstSample;
			float shadowBlend = SampleVSMCascade3D(secondaryCascade, noise, sampleCount, rcpSampleCount, startLS, endLS, secondaryFirstSample);
			float blendFactor = smoothstep(0, 1, cascadeSelect);
			shadow = lerp(shadow, shadowBlend, blendFactor);
			surfaceShadow = lerp(surfaceShadow, secondaryFirstSample, blendFactor);
		}

		// Apply distance fade
		float fadeFactor = 1.0 - pow(fade * fade, 8);
		surfaceShadow = lerp(1.0, surfaceShadow, fadeFactor);
		return lerp(1.0, shadow, fadeFactor);
	}

	// Sample a single cascade for VSM shadow (2D point sample)
	float SampleVSMCascade2D(uint cascadeIndex, float3 positionLS)
	{
		float2 moments = SharedShadowMap.SampleLevel(LinearSampler, positionLS.xy, 1u - cascadeIndex);
		return ComputeVSM(moments, positionLS.z);
	}

	float GetVSMShadow2D(float3 position, out float detailedShadow)
	{
		DirectionalShadowLightData directionalShadowLightData = DirectionalShadowLights[0];

		float shadowMapDepth = SharedData::GetScreenDepth(FrameBuffer::GetShadowDepth(position));

		// Early out beyond cascade range
		if (shadowMapDepth >= directionalShadowLightData.EndSplitDistances.y) {
			detailedShadow = 1.0;
			return 1.0;
		}

		// Reduce over distance
		float fade = saturate(shadowMapDepth / directionalShadowLightData.EndSplitDistances.y);

		// Cascade projections are world-space; position comes in camera-relative.
		float3 positionWS = position + FrameBuffer::CameraPosAdjust.xyz;

		// Compute cascade blend factor
		float cascadeSelect = saturate((shadowMapDepth - directionalShadowLightData.StartSplitDistances.y) / (directionalShadowLightData.EndSplitDistances.x - directionalShadowLightData.StartSplitDistances.y));

		// Determine which cascade(s) to sample
		uint primaryCascade = uint(cascadeSelect);
		bool needsBlending = (cascadeSelect > 0.0) && (cascadeSelect < 1.0);

		// Transform position to light space for primary cascade
		float3 positionLS = mul(directionalShadowLightData.ShadowProj[primaryCascade], float4(positionWS, 1)).xyz;
		positionLS.xy = saturate(positionLS.xy);

		// Sample primary cascade
		float shadow = SampleVSMCascade2D(primaryCascade, positionLS);

		// Blend with secondary cascade if needed
		[branch] if (needsBlending)
		{
			uint secondaryCascade = 1 - primaryCascade;

			positionLS = mul(directionalShadowLightData.ShadowProj[secondaryCascade], float4(positionWS, 1)).xyz;
			positionLS.xy = saturate(positionLS.xy);

			float shadowBlend = SampleVSMCascade2D(secondaryCascade, positionLS);
			shadow = lerp(shadow, shadowBlend, smoothstep(0, 1, cascadeSelect));
		}

		// Apply distance fade
		float fadeFactor = 1.0 - pow(fade * fade, 8);
		detailedShadow = lerp(1.0, ReduceBleeding(shadow, VSM_BLEEDING_REDUCTION), fadeFactor);
		return lerp(1.0, shadow, fadeFactor);
	}

	// Game units along the light between the cascade's mean occluder depth and a light-space position.
	// Clamped edge texels would measure an unrelated caster, so positions outside the cascade are not covered.
	float GetVSMOccluderDistanceCascade(uint cascadeIndex, float3 positionLS, float depthToGameUnits, out bool covered)
	{
		covered = all(positionLS.xy >= 0.0) && all(positionLS.xy <= 1.0);
		float2 moments = SharedShadowMap.SampleLevel(LinearSampler, saturate(positionLS.xy), 1u - cascadeIndex);
		return max(positionLS.z - moments.x, 0.0) * depthToGameUnits;
	}

	// The orthographic depth row scales game units along the light into shadow map depth
	float GetVSMDepthToGameUnits(float4x4 shadowProj)
	{
		return rcp(max(length(shadowProj[2].xyz), 1e-8));
	}

	// Blends the cascades like GetVSMShadow2D; returns -1 where the primary cascade does not cover the position.
	// Selects rather than indexes the per-cascade values, which would spill them to indexable memory.
	float GetVSMOccluderDistanceBlended(float3 positionLS[2], float depthToGameUnits[2], float cascadeSelect)
	{
		uint primaryCascade = uint(cascadeSelect);
		bool covered;
		float distance = GetVSMOccluderDistanceCascade(primaryCascade, primaryCascade == 0 ? positionLS[0] : positionLS[1], primaryCascade == 0 ? depthToGameUnits[0] : depthToGameUnits[1], covered);
		[branch] if (covered && cascadeSelect > 0.0 && cascadeSelect < 1.0)
		{
			uint secondaryCascade = 1 - primaryCascade;
			bool secondaryCovered;
			float distanceBlend = GetVSMOccluderDistanceCascade(secondaryCascade, secondaryCascade == 0 ? positionLS[0] : positionLS[1], secondaryCascade == 0 ? depthToGameUnits[0] : depthToGameUnits[1], secondaryCovered);
			if (secondaryCovered)
				distance = lerp(distance, distanceBlend, smoothstep(0, 1, cascadeSelect));
		}
		return covered ? distance : -1.0;
	}

	float GetVSMCascadeSelect(DirectionalShadowLightData directionalShadowLightData, float shadowMapDepth)
	{
		return saturate((shadowMapDepth - directionalShadowLightData.StartSplitDistances.y) / (directionalShadowLightData.EndSplitDistances.x - directionalShadowLightData.StartSplitDistances.y));
	}

	// Distance the directional light travels through shadow casters before reaching a position, in game units
	// [Dachsbacher and Stamminger 2003, "Translucent Shadow Maps"]. The mean of the depth moments stands in for
	// the first caster, so the distance is filtered like the shadow map. Weight is 1 where the cascades cover
	// the position and fades to 0 at their far end.
	float GetVSMOccluderDistance(float3 position, out float weight)
	{
		DirectionalShadowLightData directionalShadowLightData = DirectionalShadowLights[0];

		float shadowMapDepth = SharedData::GetScreenDepth(FrameBuffer::GetShadowDepth(position));
		if (shadowMapDepth >= directionalShadowLightData.EndSplitDistances.y) {
			weight = 0.0;
			return 0.0;
		}

		float3 positionWS = position + FrameBuffer::CameraPosAdjust.xyz;
		float3 positionLS[2];
		float depthToGameUnits[2];
		[unroll] for (uint cascade = 0; cascade < 2; cascade++)
		{
			positionLS[cascade] = mul(directionalShadowLightData.ShadowProj[cascade], float4(positionWS, 1)).xyz;
			depthToGameUnits[cascade] = GetVSMDepthToGameUnits(directionalShadowLightData.ShadowProj[cascade]);
		}
		float distance = GetVSMOccluderDistanceBlended(positionLS, depthToGameUnits, GetVSMCascadeSelect(directionalShadowLightData, shadowMapDepth));

		float fade = saturate(shadowMapDepth / directionalShadowLightData.EndSplitDistances.y);
		weight = distance >= 0.0 ? 1.0 - pow(fade * fade, 8) : 0.0;
		return max(distance, 0.0);
	}

	// GetVSMOccluderDistance at four fractions of a segment, each with its own cascade blend and coverage.
	// The view depth and the cascade projections are affine, so only the segment's ends are transformed.
	// Samples outside the cascades return -1.
	float4 GetVSMOccluderDistances(float3 startPosition, float3 endPosition, float4 fractions, out float weight)
	{
		DirectionalShadowLightData directionalShadowLightData = DirectionalShadowLights[0];

		float startDepth = SharedData::GetScreenDepth(FrameBuffer::GetShadowDepth(startPosition));
		float endDepth = SharedData::GetScreenDepth(FrameBuffer::GetShadowDepth(endPosition));
		if (min(startDepth, endDepth) >= directionalShadowLightData.EndSplitDistances.y) {
			weight = 0.0;
			return -1.0;
		}

		float3 startLS[2], endLS[2];
		float depthToGameUnits[2];
		[unroll] for (uint cascade = 0; cascade < 2; cascade++)
		{
			float4x4 shadowProj = directionalShadowLightData.ShadowProj[cascade];
			startLS[cascade] = mul(shadowProj, float4(startPosition + FrameBuffer::CameraPosAdjust.xyz, 1)).xyz;
			endLS[cascade] = mul(shadowProj, float4(endPosition + FrameBuffer::CameraPosAdjust.xyz, 1)).xyz;
			depthToGameUnits[cascade] = GetVSMDepthToGameUnits(shadowProj);
		}

		float4 distances;
		[unroll] for (uint i = 0; i < 4; i++)
		{
			float shadowMapDepth = lerp(startDepth, endDepth, fractions[i]);
			float3 positionLS[2] = { lerp(startLS[0], endLS[0], fractions[i]), lerp(startLS[1], endLS[1], fractions[i]) };
			distances[i] = shadowMapDepth < directionalShadowLightData.EndSplitDistances.y ?
			                   GetVSMOccluderDistanceBlended(positionLS, depthToGameUnits, GetVSMCascadeSelect(directionalShadowLightData, shadowMapDepth)) :
			                   -1.0;
		}

		float fade = saturate(0.5 * (startDepth + endDepth) / directionalShadowLightData.EndSplitDistances.y);
		weight = 1.0 - pow(fade * fade, 8);
		return distances;
	}
}

#endif  // __VOLUMETRIC_SHADOWS_HLSLI__
