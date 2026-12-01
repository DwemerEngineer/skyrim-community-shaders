"""Apply the PBR ice material to ice meshes and set their snow blend in a separate output tree; requires NumPy.

Shapes that already use PBR textures gain or keep PBRIce. Vanilla-shaded shapes whose diffuse has a
counterpart under textures\\pbr\\ are converted to PBR first. Texture sets regain the ice RMAOS and thickness
maps that a PGPatcher run resets, and a subsurface map is never left where ice reads optical density.
Geometry, collision and all other blocks are preserved. Run tools/bake-ice-thickness.py on the output to
measure geometry thickness for meshes that have none.
"""

import argparse
import importlib.util
import json
import re
import struct
from pathlib import Path

spec = importlib.util.spec_from_file_location("ice_baker", Path(__file__).with_name("bake-ice-thickness.py"))
baker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(baker)

ICE_MESHES = re.compile(r"glacier|iceberg|icefloe|icepile|icecave|icicle|frozen(marsh|lake|pool)|/ice/", re.I)
EXCLUDED = re.compile(r"(^|/)(lod|effects|_pgpatcher_dups)(/|$)|grass", re.I)
# Rock, snow and dirt shapes inside ice meshes keep their own material
ICE_TEXTURES = re.compile(r"glacier|ice|icicle", re.I)

# Absorption color, absorption distance (m), transmission weight, depth (m), scattering (/m), as the patched glaciers
DEFAULT_ICE = (0.6, 0.88, 0.94, 30.0, 1.0, 2.0, 0.02)
DEPTH = 5
# Snow blend and the depth in metres used where no geometry thickness can be baked, by mesh kind
MESH_KINDS = [
    (re.compile(r"icicle", re.I), 0.0, 0.3),
    (re.compile(r"icefloe|frozen(marsh|lake|pool)", re.I), 0.12, 0.5),
    (re.compile(r"icebergsmall", re.I), 0.1, DEFAULT_ICE[DEPTH]),
    (re.compile(r".", re.I), 0.25, DEFAULT_ICE[DEPTH]),
]

# BSLightingShaderProperty layout in Skyrim SE (bsver 100); fields after the extra data list up to lighting effect 2
FIXED = struct.Struct("<iIIffffi3ffIfff3ffff")
FIELDS = ["controller", "flags1", "flags2", "uv_offset_u", "uv_offset_v", "uv_scale_u", "uv_scale_v", "texture_set",
          "emissive_r", "emissive_g", "emissive_b", "emissive_multiple", "clamp", "alpha", "refraction", "glossiness",
          "specular_r", "specular_g", "specular_b", "specular_strength", "lighting_effect1", "lighting_effect2"]
TYPE_TAIL = {0: 0, 1: 1, 2: 0, 3: 0, 4: 0, 5: 3, 6: 3, 7: 2, 8: 0, 9: 0, 10: 0, 11: 5, 12: 0, 13: 0, 14: 4, 15: 0, 16: 7, 17: 0, 18: 0, 19: 0}
# Shader flags 1: environment mapping, parallax, refraction, fire refraction, eye environment, parallax occlusion
VANILLA_FLAGS1 = (1 << 7) | (1 << 11) | (1 << 15) | (1 << 16) | (1 << 17) | (1 << 28)
# Shader flags 2: glow map, fit slope, anisotropic, multilayer parallax, soft/rim/back and effect lighting all select PBR models
VANILLA_FLAGS2 = (1 << 6) | (1 << 12) | (1 << 21) | (1 << 24) | (1 << 25) | (1 << 26) | (1 << 27) | (1 << 30)
PBR_FLAG2 = 1 << 23  # Menu screen marks a PBR shader for Community Shaders
RMAOS_SLOT, FEATURE0_SLOT = 5, 7


def decode_shader(block):
    shader_type, name, extra_count = struct.unpack_from("<IiI", block, 0)
    offset = 12 + 4 * extra_count
    shader = {"type": shader_type, "name": name, "extras": list(struct.unpack_from("<" + "i" * extra_count, block, 12))}
    shader.update(zip(FIELDS, FIXED.unpack_from(block, offset)))
    offset += FIXED.size
    tail = TYPE_TAIL.get(shader_type)
    if tail is None or offset + 4 * tail != len(block):
        raise ValueError(f"Unsupported shader type {shader_type}")
    shader["tail"] = list(struct.unpack_from("<" + "f" * tail, block, offset))
    return shader


def encode_shader(shader):
    extras = shader["extras"]
    return (struct.pack("<IiI", shader["type"], shader["name"], len(extras)) + struct.pack("<" + "i" * len(extras), *extras) +
            FIXED.pack(*(shader[field] for field in FIELDS)) + struct.pack("<" + "f" * len(shader["tail"]), *shader["tail"]))


def decode_textures(block):
    count = struct.unpack_from("<i", block)[0]
    offset, paths = 4, []
    for _ in range(count):
        size = struct.unpack_from("<I", block, offset)[0]
        paths.append(block[offset + 4:offset + 4 + size].decode("latin-1"))
        offset += 4 + size
    if offset != len(block):
        raise ValueError("Texture set size mismatch")
    return paths


def encode_textures(paths):
    return struct.pack("<i", len(paths)) + b"".join(struct.pack("<I", len(p)) + p.encode("latin-1") for p in paths)


class Textures:
    """Case-insensitive lookup of the installed PBR textures."""

    def __init__(self, data):
        root = data / "textures"
        self.files = {p.relative_to(data).as_posix().lower().replace("/", "\\") for p in (root / "pbr").rglob("*.dds")} if (root / "pbr").exists() else set()

    def find(self, path):
        path = path.lower().replace("/", "\\")
        return path if path in self.files else ""

    def pbr_base(self, diffuse):
        """PBR texture set base for a diffuse that may already be under textures\\pbr\\; empty without normal and RMAOS maps."""
        path = diffuse.lower().replace("/", "\\")
        if not path.startswith("textures\\") or not path.endswith(".dds"):
            return ""
        if not path.startswith("textures\\pbr\\"):
            path = "textures\\pbr\\" + path[len("textures\\"):]
        base = path[:-4]
        complete = self.find(path) and self.find(base + "_n.dds") and (self.find(base + "_rmaos.dds") or self.find(base + "_ice_rmaos.dds"))
        return base if complete else ""


def ice_texture_set(paths, base, textures):
    """PBR slots with the ice RMAOS and thickness maps where they exist; slot 7 never keeps another feature map."""
    paths = list(paths) + [""] * (9 - len(paths))
    paths[RMAOS_SLOT] = textures.find(base + "_ice_rmaos.dds") or textures.find(base + "_rmaos.dds") or paths[RMAOS_SLOT]
    paths[FEATURE0_SLOT] = textures.find(base + "_ice_thickness.dds")
    return paths


def mesh_kind(relative):
    return next((blend, depth) for pattern, blend, depth in MESH_KINDS if pattern.search(relative))


def surface_values(values, relative):
    """Set mesh-specific snow and clearer small-ice optics, preserving bulk depth and absorption hue."""
    blend, depth = mesh_kind(relative)
    result = list(DEFAULT_ICE) if values is None else list(values[:7])
    if values is None:
        result[DEPTH] = depth
    elif len(result) == 6:
        result.append(DEFAULT_ICE[6])
    if re.search(r"icefloe|frozen(marsh|lake|pool)|icebergsmall", relative, re.I):
        result[3] = max(result[3], 45.0)  # Less absorption; retain an already clearer authored preset.
        result[4] = 1.0
        result[6] = min(result[6], 0.012)
    return result + [blend]


def ice_values(nif, shader):
    for ref in shader["extras"]:
        if 0 <= ref < len(nif.blocks) and nif.kind(ref) == b"NiFloatsExtraData":
            name, count = struct.unpack_from("<iI", nif.blocks[ref])
            if nif.strings[name] == b"PBRIce" and 6 <= count <= 8:
                return ref, list(struct.unpack_from("<" + "f" * count, nif.blocks[ref], 8))
    return None, None


def patch(nif, relative, textures):
    """Patch every eligible shape; returns a per-shape log."""
    blend, depth = mesh_kind(relative)
    log = []
    new_ice = None
    for index in range(len(nif.blocks)):
        if nif.kind(index) != b"BSLightingShaderProperty":
            continue
        shader = decode_shader(nif.blocks[index])
        if shader["texture_set"] < 0:
            continue
        paths = decode_textures(nif.blocks[shader["texture_set"]])
        if not paths or not paths[0]:
            continue
        if not ICE_TEXTURES.search(paths[0].replace("/", "\\").rsplit("\\", 1)[-1]):
            log.append({"shader": index, "action": "skipped", "reason": f"not an ice texture: {paths[0]}"})
            continue
        is_pbr = bool(shader["flags2"] & PBR_FLAG2)
        base = textures.pbr_base(paths[0])
        if not base:
            log.append({"shader": index, "action": "skipped", "reason": f"no complete PBR texture set for {paths[0]}"})
            continue
        if is_pbr and shader["type"] != 0:
            # A PBR coat or other layered model excludes ice; the ice slab replaces it
            shader.update(type=0, tail=[], flags2=shader["flags2"] & ~VANILLA_FLAGS2)
        elif not is_pbr:
            paths = [base + ".dds", textures.find(base + "_n.dds"), "", textures.find(base + "_p.dds"), "", "", "", "", ""]
            # Default material as PGPatcher writes it: ice specular level, unit roughness and displacement scales
            shader.update(type=0, tail=[], flags1=shader["flags1"] & ~VANILLA_FLAGS1, flags2=(shader["flags2"] & ~VANILLA_FLAGS2) | PBR_FLAG2,
                          glossiness=0.02, specular_strength=1.0, specular_r=1.0, specular_g=1.0, specular_b=1.0,
                          lighting_effect1=1.0, lighting_effect2=1.0, refraction=0.0)
        paths = ice_texture_set(paths, base, textures)
        nif.blocks[shader["texture_set"]] = encode_textures(paths)

        ref, values = ice_values(nif, shader)
        if values is None:
            if new_ice is None:
                name = nif.string_id(b"PBRIce")
                if b"NiFloatsExtraData" not in nif.types:
                    nif.types.append(b"NiFloatsExtraData")
                new_ice = len(nif.blocks)
                nif.indices.append(nif.types.index(b"NiFloatsExtraData"))
                values = surface_values(None, relative)
                nif.blocks.append(struct.pack("<iI8f", name, 8, *values))
            shader["extras"].append(new_ice)
            action = "converted" if not is_pbr else "added ice"
        else:
            values = surface_values(values, relative)
            nif.blocks[ref] = struct.pack("<iI8f", struct.unpack_from("<i", nif.blocks[ref])[0], 8, *values)
            action = "updated ice"
        nif.blocks[index] = encode_shader(shader)
        log.append({"shader": index, "action": action, "snow_blend": blend, "rmaos": paths[RMAOS_SLOT], "thickness_map": paths[FEATURE0_SLOT]})
    return log


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("data", type=Path, help="Skyrim Data directory holding meshes and textures\\pbr")
    parser.add_argument("output", type=Path, help="New output directory; patched meshes keep their relative paths")
    args = parser.parse_args()
    data, output = args.data.resolve(), args.output.resolve()
    if output == data or data in output.parents:
        parser.error("Output must be outside the Data directory")
    if output.exists() and any(output.rglob("*.nif")):
        parser.error("Output already contains meshes; use a new directory")
    textures = Textures(data)
    report, failures = [], []
    for path in sorted((data / "meshes").rglob("*.nif")):
        relative = path.relative_to(data).as_posix()
        mesh = relative[len("meshes/"):]
        if not ICE_MESHES.search("/" + mesh) or EXCLUDED.search(mesh):
            continue
        source = path.read_bytes()
        try:
            nif = baker.Nif(source)
            original = baker.Nif(source)
            log = patch(nif, mesh, textures)
            if not any(entry["action"] != "skipped" for entry in log):
                report.append({"path": relative, "shapes": log})
                continue
            encoded = nif.encode()
            verified = baker.Nif(encoded)
            changed = {e["shader"] for e in log if e["action"] != "skipped"}
            changed |= {decode_shader(original.blocks[i])["texture_set"] for i in changed}
            changed |= {i for i, block in enumerate(original.blocks) if original.kind(i) == b"NiFloatsExtraData"}
            if verified.tail != original.tail or any(block != verified.blocks[i] for i, block in enumerate(original.blocks) if i not in changed):
                raise ValueError("A block outside the shader, texture set and ice data changed")
            target = output / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(encoded)
            report.append({"path": relative, "shapes": log})
        except ValueError as error:
            failures.append({"path": relative, "error": str(error)})
    output.mkdir(parents=True, exist_ok=True)
    (output / "ice-patch-report.json").write_text(json.dumps({"meshes": report, "failures": failures}, indent=2) + "\n")
    patched = [m for m in report if any(s["action"] != "skipped" for s in m["shapes"])]
    actions = {}
    for mesh in patched:
        for shape in mesh["shapes"]:
            actions[shape["action"]] = actions.get(shape["action"], 0) + 1
    print(f"Patched {len(patched)} meshes ({actions}); {len(report) - len(patched)} without eligible shapes; {len(failures)} failures")
    for failure in failures:
        print(f"FAILED {failure['path']}: {failure['error']}")
    if failures:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
