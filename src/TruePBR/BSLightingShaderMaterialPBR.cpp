#include "BSLightingShaderMaterialPBR.h"

#include "TruePBR.h"

/** @brief Drops textureSet unless its NiRTTI derives from BSTextureSet; malformed meshes can link any block, and calling BSTextureSet virtuals on it is a CTD. */
static void DiscardMislinkedTextureSet(RE::NiPointer<RE::BSTextureSet>& textureSet)
{
	if (textureSet == nullptr) {
		return;
	}

	static const auto* textureSetRTTI = REL::Relocation<const RE::NiRTTI*>{ RE::BSTextureSet::Ni_RTTI }.get();
	const RE::NiRTTI* rtti = textureSet->GetRTTI();
	if (rtti == nullptr || !rtti->IsKindOf(textureSetRTTI)) {
		textureSet.reset();
	}
}

/** @brief Beer-Lambert absorption per game unit, from the color left after the absorption distance in meters. */
static std::array<float, 3> GetIceAbsorptionCoefficients(const RE::NiColor& color, float absorptionDistance)
{
	const float distance = std::clamp(absorptionDistance, 0.05f, 50.f) / Util::Units::GAME_UNIT_TO_M;
	const auto toIceAbsorption = [distance](float channel) { return -std::log(std::clamp(channel, 0.01f, 1.f)) / distance; };
	return { toIceAbsorption(color.red), toIceAbsorption(color.green), toIceAbsorption(color.blue) };
}

BSLightingShaderMaterialPBR::~BSLightingShaderMaterialPBR()
{
	All.erase(this);
}

BSLightingShaderMaterialPBR* BSLightingShaderMaterialPBR::Make()
{
	auto* scrapHeap = globals::game::memoryManager->GetThreadScrapHeap();
	auto* material = static_cast<BSLightingShaderMaterialPBR*>(scrapHeap->Allocate(sizeof(BSLightingShaderMaterialPBR), 8));
	if (material) {
		std::memset(material, 0, sizeof(BSLightingShaderMaterialPBR));
		std::construct_at(material);
	}
	return material;
}

RE::BSShaderMaterial* BSLightingShaderMaterialPBR::Create()
{
	// Must use regular heap (not scrap heap like Make()). BSLightingShaderProperty::LinkObject
	// calls ScrapHeap::Free() after LinkMaterial — if Create() used scrap heap, it would pop
	// the canonical off the stack, causing immediate use-after-free in property->material.
	return new BSLightingShaderMaterialPBR();
}

void BSLightingShaderMaterialPBR::CopyMembers(RE::BSShaderMaterial* that)
{
	BSLightingShaderMaterialBase::CopyMembers(that);

	auto* pbrThat = static_cast<BSLightingShaderMaterialPBR*>(that);

	loadedWithFeature = pbrThat->loadedWithFeature;
	pbrFlags = pbrThat->pbrFlags;
	nifThinSurfaceFlags = pbrThat->nifThinSurfaceFlags;
	nifIce = pbrThat->nifIce;
	subsurfaceBalance = pbrThat->subsurfaceBalance;
	thinSurfaceParameters = pbrThat->thinSurfaceParameters;
	iceAbsorption = pbrThat->iceAbsorption;
	iceTransmissionWeight = pbrThat->iceTransmissionWeight;
	iceDepthScale = pbrThat->iceDepthScale;
	iceScatter = pbrThat->iceScatter;
	iceSnowBlend = pbrThat->iceSnowBlend;
	coatRoughness = pbrThat->coatRoughness;
	coatSpecularLevel = pbrThat->coatSpecularLevel;
	fuzzColor = pbrThat->fuzzColor;
	fuzzWeight = pbrThat->fuzzWeight;
	glintParameters = pbrThat->glintParameters;
	projectedMaterialBaseColorScale = pbrThat->projectedMaterialBaseColorScale;
	projectedMaterialRoughness = pbrThat->projectedMaterialRoughness;
	projectedMaterialSpecularLevel = pbrThat->projectedMaterialSpecularLevel;
	projectedMaterialGlintParameters = pbrThat->projectedMaterialGlintParameters;

	rmaosTexture = pbrThat->rmaosTexture;
	emissiveTexture = pbrThat->emissiveTexture;
	displacementTexture = pbrThat->displacementTexture;
	featuresTexture0 = pbrThat->featuresTexture0;
	featuresTexture1 = pbrThat->featuresTexture1;

	All[this] = All[pbrThat];
}

std::uint32_t BSLightingShaderMaterialPBR::ComputeCRC32(uint32_t srcHash)
{
	struct HashContainer
	{
		uint32_t pbrFlags = 0;
		uint32_t nifThinSurfaceFlags = 0;
		uint32_t nifIce = 0;
		uint32_t iceThicknessHash = 0;
		uint32_t iceSnowSource = 0;
		float subsurfaceBalance = 0.75f;
		std::array<float, 3> thinSurfaceParameters = { 0.5f, 0.5f, 1.f };
		std::array<float, 3> iceAbsorption = { 0.f, 0.f, 0.f };
		float iceTransmissionWeight = 1.f;
		float iceDepthScale = 1.f;
		float iceScatter = 0.f;
		float iceSnowBlend = -1.f;
		float coatRoughness = 0.f;
		float coatSpecularLevel = 0.f;
		std::array<float, 3> fuzzColor = { 0.f, 0.f, 0.f };
		float fuzzWeight = 0.f;
		float screenSpaceScale = 0.f;
		float logMicrofacetDensity = 0.f;
		float microfacetRoughness = 0.f;
		float densityRandomization = 0.f;
		std::array<float, 3> projectedMaterialBaseColorScale = { 0.f, 0.f, 0.f };
		float projectedMaterialRoughness = 0.f;
		float projectedMaterialSpecularLevel = 0.f;
		float projectedMaterialScreenSpaceScale = 0.f;
		float projectedMaterialLogMicrofacetDensity = 0.f;
		float projectedMaterialMicrofacetRoughness = 0.f;
		float projectedMaterialDensityRandomization = 0.f;
		uint32_t rmaodHash = 0;
		uint32_t emissiveHash = 0;
		uint32_t displacementHash = 0;
		uint32_t features0Hash = 0;
		uint32_t features1Hash = 0;
		uint32_t baseHash = 0;
	} hashes;

	hashes.pbrFlags = pbrFlags.underlying();
	hashes.nifThinSurfaceFlags = nifThinSurfaceFlags.underlying();
	hashes.nifIce = nifIce;
	if (const auto& snow = All[this].iceSnow) {
		hashes.iceSnowSource = snow->source->GetFormID();
	}
	if (const auto& thickness = All[this].iceThickness) {
		hashes.iceThicknessHash = thickness->hash;
	}
	hashes.subsurfaceBalance = subsurfaceBalance;
	hashes.thinSurfaceParameters = thinSurfaceParameters;
	hashes.iceAbsorption = iceAbsorption;
	hashes.iceTransmissionWeight = iceTransmissionWeight;
	hashes.iceDepthScale = iceDepthScale;
	hashes.iceScatter = iceScatter;
	hashes.iceSnowBlend = iceSnowBlend;
	hashes.coatRoughness = coatRoughness * 100.f;
	hashes.coatSpecularLevel = coatSpecularLevel * 100.f;
	hashes.fuzzColor[0] = fuzzColor[0] * 100.f;
	hashes.fuzzColor[1] = fuzzColor[1] * 100.f;
	hashes.fuzzColor[2] = fuzzColor[2] * 100.f;
	hashes.fuzzWeight = fuzzWeight * 100.f;
	hashes.screenSpaceScale = glintParameters.screenSpaceScale * 100.f;
	hashes.logMicrofacetDensity = glintParameters.logMicrofacetDensity * 100.f;
	hashes.microfacetRoughness = glintParameters.microfacetRoughness * 100.f;
	hashes.densityRandomization = glintParameters.densityRandomization * 100.f;
	hashes.projectedMaterialBaseColorScale[0] = projectedMaterialBaseColorScale[0] * 100.f;
	hashes.projectedMaterialBaseColorScale[1] = projectedMaterialBaseColorScale[1] * 100.f;
	hashes.projectedMaterialBaseColorScale[2] = projectedMaterialBaseColorScale[2] * 100.f;
	hashes.projectedMaterialRoughness = projectedMaterialRoughness * 100.f;
	hashes.projectedMaterialSpecularLevel = projectedMaterialSpecularLevel * 100.f;
	hashes.projectedMaterialScreenSpaceScale = projectedMaterialGlintParameters.screenSpaceScale * 100.f;
	hashes.projectedMaterialLogMicrofacetDensity = projectedMaterialGlintParameters.logMicrofacetDensity * 100.f;
	hashes.projectedMaterialMicrofacetRoughness = projectedMaterialGlintParameters.microfacetRoughness * 100.f;
	hashes.projectedMaterialDensityRandomization = projectedMaterialGlintParameters.densityRandomization * 100.f;
	DiscardMislinkedTextureSet(textureSet);
	if (textureSet != nullptr) {
		hashes.rmaodHash = RE::BSCRC32<const char*>()(textureSet->GetTexturePath(RmaosTexture));
		hashes.emissiveHash = RE::BSCRC32<const char*>()(textureSet->GetTexturePath(EmissiveTexture));
		hashes.displacementHash = RE::BSCRC32<const char*>()(textureSet->GetTexturePath(DisplacementTexture));
		hashes.features0Hash = RE::BSCRC32<const char*>()(textureSet->GetTexturePath(FeaturesTexture0));
		hashes.features1Hash = RE::BSCRC32<const char*>()(textureSet->GetTexturePath(FeaturesTexture1));
	}

	hashes.baseHash = BSLightingShaderMaterialBase::ComputeCRC32(srcHash);

	return RE::detail::GenerateCRC32({ reinterpret_cast<const std::uint8_t*>(&hashes), sizeof(HashContainer) });
}

RE::BSShaderMaterial::Feature BSLightingShaderMaterialPBR::GetFeature() const
{
	return RE::BSShaderMaterial::Feature::kDefault;
	//return FEATURE;
}

void BSLightingShaderMaterialPBR::ApplyTextureSetData(const TruePBR::PBRTextureSetData& textureSetData)
{
	specularColorScale = textureSetData.roughnessScale;
	specularPower = textureSetData.specularLevel;
	rimLightPower = textureSetData.displacementScale;
	subsurfaceBalance = std::clamp(textureSetData.subsurfaceBalance, 0.f, 1.f);
	pbrFlags.reset(PBRFlags::ThinSurface, PBRFlags::Foliage, PBRFlags::Ice);
	pbrFlags.set(nifThinSurfaceFlags.get());
	if (nifIce) {
		pbrFlags.set(PBRFlags::Ice);
	}
	if (textureSetData.thinSurface) {
		pbrFlags.set(PBRFlags::ThinSurface);
	}
	if (textureSetData.foliage) {
		pbrFlags.set(PBRFlags::Foliage);
	}
	if (textureSetData.ice) {
		pbrFlags.set(PBRFlags::Ice);
	}
	thinSurfaceParameters = { std::clamp(textureSetData.thinSurfaceSpecularWeight, 0.f, 1.f),
		std::clamp(textureSetData.thinSurfaceBackSpecularWeight, 0.f, 1.f),
		std::clamp(textureSetData.thinSurfaceBackRoughnessScale, 0.f, 3.f) };

	iceAbsorption = GetIceAbsorptionCoefficients(textureSetData.iceAbsorptionColor, textureSetData.iceAbsorptionDistance);
	iceTransmissionWeight = std::clamp(textureSetData.iceTransmissionWeight, 0.f, 1.f);
	iceDepthScale = std::clamp(textureSetData.iceDepthScale, 0.f, 10.f);
	iceScatter = std::clamp(textureSetData.iceScatter, 0.f, 50.f);

	if (pbrFlags.any(PBRFlags::TwoLayer)) {
		specularColor = textureSetData.coatColor;
		subSurfaceLightRolloff = textureSetData.coatStrength;
		coatRoughness = textureSetData.coatRoughness;
		coatSpecularLevel = textureSetData.coatSpecularLevel;
	} else {
		if (pbrFlags.any(PBRFlags::Subsurface)) {
			specularColor = textureSetData.subsurfaceColor;
			subSurfaceLightRolloff = textureSetData.subsurfaceOpacity;
		}

		if (pbrFlags.any(PBRFlags::Fuzz)) {
			fuzzColor = textureSetData.fuzzColor;
			fuzzWeight = textureSetData.fuzzWeight;
		}
	}

	glintParameters = textureSetData.glintParameters;
}

bool BSLightingShaderMaterialPBR::ApplyNifThinSurfaceParameters(std::span<const float> parameters)
{
	if (parameters.size() != 4 || std::ranges::any_of(parameters, [](float value) { return !std::isfinite(value); })) {
		return false;
	}

	subsurfaceBalance = std::clamp(parameters[0], 0.f, 1.f);
	thinSurfaceParameters = { std::clamp(parameters[1], 0.f, 1.f),
		std::clamp(parameters[2], 0.f, 1.f),
		std::clamp(parameters[3], 0.f, 3.f) };
	return true;
}

bool BSLightingShaderMaterialPBR::ApplyNifIceParameters(std::span<const float> parameters)
{
	if (parameters.size() < 6 || parameters.size() > 8 || std::ranges::any_of(parameters, [](float value) { return !std::isfinite(value); })) {
		return false;
	}

	nifIce = true;
	pbrFlags.set(PBRFlags::Ice);
	iceAbsorption = GetIceAbsorptionCoefficients(RE::NiColor(parameters[0], parameters[1], parameters[2]), parameters[3]);
	iceTransmissionWeight = std::clamp(parameters[4], 0.f, 1.f);
	iceDepthScale = std::clamp(parameters[5], 0.f, 10.f);
	if (parameters.size() >= 7) {
		iceScatter = std::clamp(parameters[6], 0.f, 50.f);
	}
	iceSnowBlend = parameters.size() == 8 ? std::clamp(parameters[7], 0.f, 1.f) : -1.f;
	return true;
}

bool BSLightingShaderMaterialPBR::ApplyNifIceThickness(std::span<const float> parameters)
{
	if (parameters.empty() || parameters.size() % 4 != 0 || parameters.size() > 4 * 65535 ||
		std::ranges::any_of(parameters, [](float value) { return !std::isfinite(value); })) {
		return false;
	}

	// Weld texture seams by position without depending on the renderer's vertex/index-buffer allocation.
	std::map<std::array<uint32_t, 3>, float> samples;
	std::array<float, 2> heightBounds{ parameters[2], parameters[2] };
	for (size_t i = 0; i < parameters.size(); i += 4) {
		if (parameters[i + 3] <= 0.f || parameters[i + 3] > 1e6f) {
			return false;
		}
		std::array<uint32_t, 3> position;
		heightBounds[0] = std::min(heightBounds[0], parameters[i + 2]);
		heightBounds[1] = std::max(heightBounds[1], parameters[i + 2]);
		for (size_t axis = 0; axis < 3; ++axis) {
			position[axis] = parameters[i + axis] == 0.f ? 0 : std::bit_cast<uint32_t>(parameters[i + axis]);
		}
		const auto [it, inserted] = samples.try_emplace(position, parameters[i + 3]);
		if (!inserted) {
			it->second = std::min(it->second, parameters[i + 3]);
		}
	}

	auto thickness = std::make_shared<IceThicknessData>();
	thickness->heightBounds = heightBounds;
	thickness->hash = RE::detail::GenerateCRC32({ reinterpret_cast<const std::uint8_t*>(parameters.data()), parameters.size_bytes() });
	for (size_t count = std::bit_ceil(samples.size() * 2); count <= (1u << 20); count *= 2) {
		thickness->vertices.assign(count, { 0.f, 0.f, 0.f, -1.f });
		bool complete = true;
		for (const auto& [position, depth] : samples) {
			// Must match IceThicknessHash in Lighting.hlsl.
			uint32_t hash = (position[0] * 0x8da6b343u) ^ (position[1] * 0xd8163841u) ^ (position[2] * 0xcb1ab31fu);
			hash ^= hash >> 16;
			bool inserted = false;
			for (size_t probe = 0; probe < 8; ++probe) {
				auto& entry = thickness->vertices[(hash + probe) & (count - 1)];
				if (entry[3] < 0.f) {
					entry = { std::bit_cast<float>(position[0]), std::bit_cast<float>(position[1]), std::bit_cast<float>(position[2]), depth };
					inserted = true;
					break;
				}
			}
			if (!inserted) {
				complete = false;
				break;
			}
		}
		if (complete) {
			All[this].iceThickness = std::move(thickness);
			return true;
		}
	}
	return false;
}

void BSLightingShaderMaterialPBR::ApplyMaterialObjectData(const TruePBR::PBRMaterialObjectData& materialObjectData)
{
	projectedMaterialBaseColorScale = materialObjectData.baseColorScale;
	projectedMaterialRoughness = materialObjectData.roughness;
	projectedMaterialSpecularLevel = materialObjectData.specularLevel;
	projectedMaterialGlintParameters = materialObjectData.glintParameters;
}

void BSLightingShaderMaterialPBR::ClearMaterialObjectData()
{
	projectedMaterialBaseColorScale = { 1.f, 1.f, 1.f };
	projectedMaterialRoughness = 1.f;
	projectedMaterialSpecularLevel = 0.04f;
	projectedMaterialGlintParameters = GlintParameters{};
}

void BSLightingShaderMaterialPBR::OnLoadTextureSet(std::uint64_t arg1, RE::BSTextureSet* inTextureSet)
{
	const auto& stateData = globals::game::graphicsState->GetRuntimeData();

	if (diffuseTexture == nullptr || diffuseTexture == stateData.defaultTextureNormalMap) {
		BSLightingShaderMaterialBase::OnLoadTextureSet(arg1, inTextureSet);

		auto* lock = &unk98;
		while (_InterlockedCompareExchange(lock, 1, 0)) {
			Sleep(0);
		}
		_mm_mfence();

		if (inTextureSet != nullptr) {
			textureSet = RE::NiPointer(inTextureSet);
		}
		DiscardMislinkedTextureSet(textureSet);
		if (textureSet != nullptr) {
			textureSet->SetTexture(RmaosTexture, rmaosTexture);
			textureSet->SetTexture(EmissiveTexture, emissiveTexture);
			textureSet->SetTexture(DisplacementTexture, displacementTexture);
			textureSet->SetTexture(FeaturesTexture0, featuresTexture0);
			textureSet->SetTexture(FeaturesTexture1, featuresTexture1);

			auto* bgsTextureSet = globals::features::truePBR.currentTextureSet;
			if (bgsTextureSet == nullptr) {
				bgsTextureSet = skyrim_cast<RE::BGSTextureSet*>(inTextureSet);
			}
			if (bgsTextureSet) {
				if (auto* textureSetData = globals::features::truePBR.GetPBRTextureSetData(bgsTextureSet)) {
					ApplyTextureSetData(*textureSetData);
					All[this].textureSetData = textureSetData;
				}
			}
		}

		if (lock != nullptr) {
			*lock = 0;
			_mm_mfence();
		}
	}
}

void BSLightingShaderMaterialPBR::ClearTextures()
{
	BSLightingShaderMaterialBase::ClearTextures();
	rmaosTexture.reset();
	emissiveTexture.reset();
	displacementTexture.reset();
	featuresTexture0.reset();
	featuresTexture1.reset();
}

void BSLightingShaderMaterialPBR::ReceiveValuesFromRootMaterial(bool skinned, bool rimLighting, bool softLighting, bool backLighting, bool MSN)
{
	BSLightingShaderMaterialBase::ReceiveValuesFromRootMaterial(skinned, rimLighting, softLighting, backLighting, MSN);
	const auto& stateData = globals::game::graphicsState->GetRuntimeData();
	if (rmaosTexture == nullptr) {
		rmaosTexture = stateData.defaultTextureWhite;
	}
	if (emissiveTexture == nullptr) {
		emissiveTexture = stateData.defaultTextureBlack;
	}
	if (displacementTexture == nullptr) {
		displacementTexture = stateData.defaultTextureBlack;
	}
	if (featuresTexture0 == nullptr) {
		featuresTexture0 = stateData.defaultTextureWhite;
	}
	if (featuresTexture1 == nullptr) {
		featuresTexture1 = stateData.defaultTextureWhite;
	}
}

uint32_t BSLightingShaderMaterialPBR::GetTextures(RE::NiSourceTexture** textures)
{
	uint32_t textureIndex = 0;
	if (diffuseTexture != nullptr) {
		textures[textureIndex++] = diffuseTexture.get();
	}
	if (normalTexture != nullptr) {
		textures[textureIndex++] = normalTexture.get();
	}
	if (rimSoftLightingTexture != nullptr) {
		textures[textureIndex++] = rimSoftLightingTexture.get();
	}
	if (specularBackLightingTexture != nullptr) {
		textures[textureIndex++] = specularBackLightingTexture.get();
	}
	if (rmaosTexture != nullptr) {
		textures[textureIndex++] = rmaosTexture.get();
	}
	if (emissiveTexture != nullptr) {
		textures[textureIndex++] = emissiveTexture.get();
	}
	if (displacementTexture != nullptr) {
		textures[textureIndex++] = displacementTexture.get();
	}
	if (featuresTexture0 != nullptr) {
		textures[textureIndex++] = featuresTexture0.get();
	}
	if (featuresTexture1 != nullptr) {
		textures[textureIndex++] = featuresTexture1.get();
	}

	return textureIndex;
}

void BSLightingShaderMaterialPBR::LoadBinary(RE::NiStream& stream)
{
	BSLightingShaderMaterialBase::LoadBinary(stream);

	if (loadedWithFeature == RE::BSLightingShaderMaterial::Feature::kMultilayerParallax) {
		std::array<float, 4> parameters;
		stream.iStr->read(parameters.data(), 4);

		coatRoughness = parameters[0];
		coatSpecularLevel = parameters[1];

		fuzzColor = { parameters[0],
			parameters[1],
			parameters[2] };
		fuzzWeight = parameters[3];

		glintParameters.screenSpaceScale = parameters[0];
		glintParameters.logMicrofacetDensity = parameters[1];
		glintParameters.microfacetRoughness = parameters[2];
		glintParameters.densityRandomization = parameters[3];

		if (stream.header.version > 0x4A) {
			float dummy;
			stream.iStr->read(&dummy, 1);
		}
	}
}

float BSLightingShaderMaterialPBR::GetRoughnessScale() const
{
	return specularColorScale;
}

float BSLightingShaderMaterialPBR::GetSpecularLevel() const
{
	return specularPower;
}

float BSLightingShaderMaterialPBR::GetDisplacementScale() const
{
	return rimLightPower;
}

const RE::NiColor& BSLightingShaderMaterialPBR::GetSubsurfaceColor() const
{
	return specularColor;
}

float BSLightingShaderMaterialPBR::GetSubsurfaceOpacity() const
{
	return subSurfaceLightRolloff;
}

float BSLightingShaderMaterialPBR::GetSubsurfaceBalance() const
{
	return subsurfaceBalance;
}

const std::array<float, 3>& BSLightingShaderMaterialPBR::GetThinSurfaceParameters() const
{
	return thinSurfaceParameters;
}

const std::array<float, 3>& BSLightingShaderMaterialPBR::GetIceAbsorption() const
{
	return iceAbsorption;
}

float BSLightingShaderMaterialPBR::GetIceTransmissionWeight() const
{
	return iceTransmissionWeight;
}

float BSLightingShaderMaterialPBR::GetIceDepthScale() const
{
	return iceDepthScale;
}

float BSLightingShaderMaterialPBR::GetIceScatter() const
{
	return iceScatter;
}

float BSLightingShaderMaterialPBR::GetIceSnowBlend() const
{
	return iceSnowBlend;
}

const RE::NiColor& BSLightingShaderMaterialPBR::GetCoatColor() const
{
	return specularColor;
}

float BSLightingShaderMaterialPBR::GetCoatStrength() const
{
	return subSurfaceLightRolloff;
}

float BSLightingShaderMaterialPBR::GetCoatRoughness() const
{
	return coatRoughness;
}

float BSLightingShaderMaterialPBR::GetCoatSpecularLevel() const
{
	return coatSpecularLevel;
}

const std::array<float, 3>& BSLightingShaderMaterialPBR::GetProjectedMaterialBaseColorScale() const
{
	return projectedMaterialBaseColorScale;
}

float BSLightingShaderMaterialPBR::GetProjectedMaterialRoughness() const
{
	return projectedMaterialRoughness;
}

float BSLightingShaderMaterialPBR::GetProjectedMaterialSpecularLevel() const
{
	return projectedMaterialSpecularLevel;
}

const GlintParameters& BSLightingShaderMaterialPBR::GetProjectedMaterialGlintParameters() const
{
	return projectedMaterialGlintParameters;
}

const RE::NiColor& BSLightingShaderMaterialPBR::GetFuzzColor() const
{
	return fuzzColor;
}

float BSLightingShaderMaterialPBR::GetFuzzWeight() const
{
	return fuzzWeight;
}

const GlintParameters& BSLightingShaderMaterialPBR::GetGlintParameters() const
{
	return glintParameters;
}
