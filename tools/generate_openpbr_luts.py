"""Generate the TruePBR BRDF DDS from GGX integration and the published fuzz LTC table."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import struct

import numpy as np


GGX_SIZE = 128
FUZZ_SIZE = 32
SAMPLE_COUNT = 32768


def integrate_ggx(roughness, view, cos_phi, sin_phi, cap):
    if roughness == 0:
        grazing = (1 - view) ** 5
        return np.stack((grazing, np.ones_like(view), grazing * view * (1 - view)), axis=-1)

    # Spherical-cap GGX visible normal sampling (Dupuy and Benyoub, 2023).
    # Evaluate correlated Smith by taking the ratio of G2 to the sampler's G1.
    alpha = roughness**2
    rows = []
    for group in np.array_split(view, 5):
        nv = np.maximum(group[:, None], 1e-10)
        vx = np.sqrt(1 - nv * nv)
        sv = np.hypot(alpha * vx, nv)
        tx = alpha * vx / sv
        tz = nv / sv
        hz = (1 - cap) * (1 + tz) - tz
        radius = np.sqrt(np.maximum(0, 1 - hz * hz))
        hx = alpha * (radius * cos_phi + tx)
        hy = alpha * radius * sin_phi
        hz = np.maximum(0, hz + tz)
        length = np.sqrt(hx * hx + hy * hy + hz * hz)
        vh = np.clip((vx * hx + nv * hz) / length, 0, 1)
        nl = np.maximum(0, 2 * vh * hz / length - nv)
        sl = np.sqrt(alpha * alpha + (1 - alpha * alpha) * nl * nl)
        weight = nl * (nv + sv) / (nl * sv + nv * sl)
        grazing = (1 - vh) ** 5
        bias = (weight * grazing).mean(axis=1)
        ess = weight.mean(axis=1)
        f82 = (weight * grazing * vh * (1 - vh)).mean(axis=1)
        rows.append(np.stack((bias, ess, f82), axis=-1))
    return np.concatenate(rows)


def make_ggx_table():
    i = np.arange(SAMPLE_COUNT)
    phi = 2 * np.pi * (i + 0.5) / SAMPLE_COUNT
    cap = (i * ((np.sqrt(5) - 1) / 2) + 0.193) % 1
    cos_phi, sin_phi = np.cos(phi), np.sin(phi)
    roughnesses = np.linspace(0, 1, GGX_SIZE)
    cosines = np.linspace(0, 1, GGX_SIZE) ** 2
    with ThreadPoolExecutor(max_workers=4) as pool:
        table = np.stack(list(pool.map(
            lambda r: integrate_ggx(r, cosines, cos_phi, sin_phi, cap), roughnesses
        )))
    if not np.isfinite(table).all() or (table[..., 0] > table[..., 1]).any():
        raise ValueError("Invalid GGX integral")
    if abs(table[-1, -1, 1] - (1 - np.log(2))) >= 0.0002:
        raise ValueError("Roughness-one normal-incidence integral failed its analytic check")
    return table


def load_fuzz_table(path):
    # aInv, bInv and directional albedo from Zeltner, Burley and Chiang.
    # openpbr_ltc_data.h is available in Adobe's OpenPBR BSDF reference (Apache-2.0).
    entries = re.findall(r"vec3\(([^()]+)\)", path.read_text(encoding="utf-8"))
    table = np.asarray([[float(value) for value in triple.split(",")] for triple in entries])
    if table.shape != (FUZZ_SIZE**2, 3) or not np.isfinite(table).all():
        raise ValueError("Expected a finite 32×32 RGB LTC table")
    return table.reshape(FUZZ_SIZE, FUZZ_SIZE, 3)


def make_dds(atlas):
    height, width, _ = atlas.shape
    header = b"DDS " + struct.pack("<7I", 124, 0x100F, height, width, width * 8, 0, 1)
    pixel_format = struct.pack("<II4s5I", 32, 4, b"DX10", 0, 0, 0, 0, 0)
    caps = struct.pack("<5I", 0x1000, 0, 0, 0, 0)
    dx10 = struct.pack("<5I", 10, 3, 0, 1, 0)  # R16G16B16A16_FLOAT, Texture2D.
    return header + bytes(44) + pixel_format + caps + dx10 + atlas.astype("<f2").tobytes()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fuzz_table", type=Path, help="Adobe OpenPBR's impl/data/openpbr_ltc_data.h")
    parser.add_argument("output", type=Path)
    args = parser.parse_args()

    fuzz = load_fuzz_table(args.fuzz_table)
    atlas = np.zeros((GGX_SIZE + FUZZ_SIZE, GGX_SIZE, 4))
    atlas[:GGX_SIZE, :, :3] = make_ggx_table()
    atlas[:GGX_SIZE, :, 3] = 1
    atlas[GGX_SIZE:, :FUZZ_SIZE, :3] = fuzz
    atlas[GGX_SIZE:, :FUZZ_SIZE, 3] = 1
    args.output.write_bytes(make_dds(atlas))


if __name__ == "__main__":
    main()
