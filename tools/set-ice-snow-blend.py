"""Write a per-NIF PBRIce snow blend to a separate output mesh; requires NumPy."""

import argparse
import importlib.util
import math
import struct
from pathlib import Path

spec = importlib.util.spec_from_file_location("ice_baker", Path(__file__).with_name("bake-ice-thickness.py"))
baker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(baker)


def set_snow_blend(nif, blend, missing_scattering=None):
    """Change only referenced PBRIce blocks; preserve existing optical parameters."""
    if not math.isfinite(blend) or not 0 <= blend <= 1:
        raise ValueError("Snow blend must be finite and between 0 and 1")
    if missing_scattering is not None and (not math.isfinite(missing_scattering) or not 0 <= missing_scattering <= 50):
        raise ValueError("Missing scattering must be finite and between 0 and 50 per metre")
    referenced = set()
    for shader in range(len(nif.blocks)):
        if nif.kind(shader) == b"BSLightingShaderProperty":
            referenced.update(nif.extras(shader))
    updates = {}
    for index in referenced:
        if index < 0 or index >= len(nif.blocks) or nif.kind(index) != b"NiFloatsExtraData":
            continue
        block = nif.blocks[index]
        name, count = struct.unpack_from("<iI", block)
        if nif.strings[name] != b"PBRIce":
            continue
        if not 6 <= count <= 8 or len(block) != 8 + 4 * count:
            raise ValueError("Invalid PBRIce float array")
        values = list(struct.unpack_from("<" + "f" * count, block, 8))
        if not all(math.isfinite(value) for value in values):
            raise ValueError("PBRIce contains non-finite optical parameters")
        if count == 6:
            if missing_scattering is None:
                raise ValueError("Six-value PBRIce needs --missing-scattering to preserve its intended scattering")
            values.append(missing_scattering)
        updates[index] = struct.pack("<iI8f", name, 8, *values[:7], blend)
    if not updates:
        raise ValueError("No referenced PBRIce data found in this mesh")
    for index, block in updates.items():
        nif.blocks[index] = block
    return set(updates)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("blend", type=float, help="0 = glacier surface, 1 = snow surface")
    parser.add_argument("--missing-scattering", type=float, help="Explicit scattering per metre for legacy six-value PBRIce")
    args = parser.parse_args()
    if args.input.resolve() == args.output.resolve() or args.output.exists():
        parser.error("Use a separate, new output file")
    original = baker.Nif(args.input.read_bytes())
    modified = baker.Nif(args.input.read_bytes())
    try:
        changed = set_snow_blend(modified, args.blend, args.missing_scattering)
    except ValueError as error:
        parser.error(str(error))
    encoded = modified.encode()
    verified = baker.Nif(encoded)
    assert verified.tail == original.tail
    assert all(block == original.blocks[index] for index, block in enumerate(verified.blocks) if index not in changed)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(encoded)
    print(f"Updated {len(changed)} PBRIce block(s); all other blocks and the footer are unchanged: {args.output}")


if __name__ == "__main__":
    main()
