// Bakes the lattice of the ice cloud noise in IceVolume.hlsli for its texture lookups.
// One extra texel per axis repeats the first, so filtering reaches the next corner without wrap addressing.

#include "TruePBR/IceVolume.hlsli"

RWTexture3D<unorm float> IceCloudNoise : register(u0);

[numthreads(4, 4, 4)] void main(uint3 id : SV_DispatchThreadID) {
	if (any(id > PBR::IceVolume::CloudNoisePeriod))
		return;
	IceCloudNoise[id] = PBR::IceVolume::LatticeValue(id);
}
