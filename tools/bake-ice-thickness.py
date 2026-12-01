"""Bake local-space glacier thickness into PBRIceThickness NIF extra data.

Requires numpy. Supports static BSTriShape in little-endian Skyrim SE NIF
20.2.0.7, user version 12, Bethesda version 100. Input assets are never changed.
Vertex colors/alpha, geometry, collision and texture paths are preserved.

Wire layout references: niftools/nifxml and ousnius/nifly Geometry.cpp and
VertexData.hpp. Samples are independent of runtime vertex-buffer allocation.
"""

import argparse
import hashlib
import json
import struct
from pathlib import Path

import numpy as np

GAME_UNIT_TO_M = 0.01428


class Reader:
    def __init__(self, data, offset=0):
        self.data, self.offset = data, offset

    def read(self, fmt):
        values = struct.unpack_from("<" + fmt, self.data, self.offset)
        self.offset += struct.calcsize("<" + fmt)
        return values[0] if len(values) == 1 else values

    def sized(self):
        size = self.read("I")
        end = self.offset + size
        if end > len(self.data):
            raise ValueError("Truncated NIF string")
        result = self.data[self.offset:end]
        self.offset = end
        return result


def sized(value):
    return struct.pack("<I", len(value)) + value


class Nif:
    def __init__(self, data):
        r = Reader(data, data.index(b"\n") + 1)
        if (r.read("I"), r.read("B"), r.read("I")) != (0x14020007, 1, 12):
            raise ValueError("Only little-endian Skyrim SE NIF is supported")
        count = r.read("I")
        if r.read("I") != 100:
            raise ValueError("Only Bethesda version 100 is supported")
        for _ in range(3):
            size = r.read("B")
            r.offset += size
        self.prefix = data[:r.offset]
        self.types = [r.sized() for _ in range(r.read("H"))]
        self.indices = list(struct.unpack_from("<" + "H" * count, data, r.offset))
        r.offset += 2 * count
        sizes = list(struct.unpack_from("<" + "I" * count, data, r.offset))
        r.offset += 4 * count
        string_count, self.max_string = r.read("II")
        self.strings = [r.sized() for _ in range(string_count)]
        group_count = r.read("I")
        self.groups = data[r.offset:r.offset + 4 * group_count]
        r.offset += len(self.groups)
        self.blocks = []
        for size in sizes:
            end = r.offset + size
            if end > len(data):
                raise ValueError("Truncated NIF block")
            self.blocks.append(data[r.offset:end])
            r.offset = end
        self.tail = data[r.offset:]
        if self.encode() != data:
            raise ValueError("NIF did not round-trip exactly")

    def kind(self, index):
        return self.types[self.indices[index] & 0x7FFF]

    def string_id(self, value):
        if value not in self.strings:
            self.strings.append(value)
        return self.strings.index(value)

    def encode(self):
        prefix = bytearray(self.prefix)
        # numBlocks precedes the Bethesda stream header.
        count_offset = prefix.index(b"\n") + 1 + 4 + 1 + 4
        struct.pack_into("<I", prefix, count_offset, len(self.blocks))
        return b"".join([
            prefix, struct.pack("<H", len(self.types)),
            b"".join(sized(t) for t in self.types),
            struct.pack("<" + "H" * len(self.indices), *self.indices),
            struct.pack("<" + "I" * len(self.blocks), *map(len, self.blocks)),
            struct.pack("<II", len(self.strings), max(self.max_string, max(map(len, self.strings), default=0))),
            b"".join(sized(s) for s in self.strings),
            struct.pack("<I", len(self.groups) // 4), self.groups,
            b"".join(self.blocks), self.tail,
        ])

    def extras(self, shader):
        block = self.blocks[shader]
        count = struct.unpack_from("<I", block, 8)[0]
        return list(struct.unpack_from("<" + "i" * count, block, 12))

    def has_ice(self, shader):
        if self.kind(shader) != b"BSLightingShaderProperty":
            return False
        for ref in self.extras(shader):
            if self.kind(ref) == b"NiFloatsExtraData":
                name, count = struct.unpack_from("<iI", self.blocks[ref])
                if self.strings[name] == b"PBRIce" and count in (6, 7, 8):
                    return True
        return False

    def add_thickness(self, shader, values):
        name = self.string_id(b"PBRIceThickness")
        block = struct.pack("<iI", name, values.size) + values.astype("<f4").tobytes()
        refs = self.extras(shader)
        for ref in refs:
            if self.kind(ref) == b"NiFloatsExtraData" and struct.unpack_from("<i", self.blocks[ref])[0] == name:
                self.blocks[ref] = block
                return
        if b"NiFloatsExtraData" not in self.types:
            self.types.append(b"NiFloatsExtraData")
        refs.append(len(self.blocks))
        self.indices.append(self.types.index(b"NiFloatsExtraData"))
        self.blocks.append(block)
        old = self.blocks[shader]
        self.blocks[shader] = old[:8] + struct.pack("<I", len(refs)) + struct.pack("<" + "i" * len(refs), *refs) + old[12 + 4 * (len(refs) - 1):]

    def shapes(self):
        for index, block in enumerate(self.blocks):
            if self.kind(index) != b"BSTriShape":
                continue
            name, count = struct.unpack_from("<iI", block)
            av = 12 + 4 * count
            skin, shader, alpha = struct.unpack_from("<iii", block, av + 76)
            if shader < 0 or not self.has_ice(shader):
                continue
            desc, triangles, vertices, size = struct.unpack_from("<QHHI", block, av + 88)
            stride = (desc & 15) * 4
            flags = desc >> 44
            if skin != -1 or alpha != -1 or flags & 64 or not flags & 1 or size != stride * vertices + 6 * triangles:
                raise ValueError("Unsupported skinned/alpha/packed ice geometry")
            start = av + 104
            positions = np.ndarray((vertices, 3), dtype="<f4", buffer=block, offset=start, strides=(stride, 4)).copy()
            faces = np.frombuffer(block, dtype="<u2", count=triangles * 3, offset=start + vertices * stride).reshape(-1, 3).copy()
            if not np.isfinite(positions).all() or faces.max() >= vertices:
                raise ValueError("Invalid geometry")
            yield index, shader, self.strings[name].decode("latin-1"), positions, faces


def ray_distances(origins, directions, points, faces, epsilon):
    """Nearest outward-facing exit, using bounded batches of Moller-Trumbore rays."""
    a = points[faces[:, 0]]
    e1 = points[faces[:, 1]] - a
    e2 = points[faces[:, 2]] - a
    result = np.full(len(origins), np.nan)
    for first in range(0, len(origins), 32):
        origin = origins[first:first + 32, None, :]
        direction = directions[first:first + 32, None, :]
        p = np.cross(direction, e2)
        determinant = np.einsum("bti,ti->bt", p, e1)
        inverse = np.divide(1.0, determinant, out=np.zeros_like(determinant), where=abs(determinant) > 1e-10)
        offset = origin - a
        u = np.einsum("bti,bti->bt", offset, p) * inverse
        q = np.cross(offset, e1)
        v = np.einsum("bti,bti->bt", direction, q) * inverse
        distance = np.einsum("ti,bti->bt", e2, q) * inverse
        valid = (determinant < -1e-10) & (u >= -1e-6) & (v >= -1e-6) & (u + v <= 1 + 1e-6) & (distance > epsilon)
        nearest = np.min(np.where(valid, distance, np.inf), axis=1)
        result[first:first + len(nearest)] = np.where(np.isfinite(nearest), nearest, np.nan)
    return result


def bake(positions, faces, open_depth=None):
    # Exact duplicate positions are texture seams, not separate volume boundaries.
    points, inverse = np.unique(positions, axis=0, return_inverse=True)
    points = points.astype(np.float64)
    triangles = inverse[faces]
    area_normals = np.cross(points[triangles[:, 1]] - points[triangles[:, 0]], points[triangles[:, 2]] - points[triangles[:, 0]])
    normals = np.zeros_like(points)
    for corner in range(3):
        np.add.at(normals, triangles[:, corner], area_normals)
    normals /= np.maximum(np.linalg.norm(normals, axis=1, keepdims=True), 1e-10)
    epsilon = max(float(np.linalg.norm(np.ptp(points, axis=0))) * 1e-5, 0.02)
    origins = points - normals * epsilon
    depths = ray_distances(origins, -normals, points, triangles, epsilon) + epsilon
    normal_hits = int(np.isfinite(depths).sum())

    # Four nearby inward rays recover vertices on triangle boundaries and small holes.
    missing = np.flatnonzero(~np.isfinite(depths))
    if len(missing):
        n = normals[missing]
        axis = np.zeros_like(n)
        axis[:, 0] = 1
        axis[abs(n[:, 0]) > 0.8] = (0, 1, 0)
        t = np.cross(n, axis)
        t /= np.maximum(np.linalg.norm(t, axis=1, keepdims=True), 1e-10)
        b = np.cross(n, t)
        candidates = []
        for tangent in (t, -t, b, -b):
            direction = -n * np.sqrt(0.75) + tangent * 0.5
            distance = ray_distances(origins[missing], direction, points, triangles, epsilon)
            candidates.append(distance * np.sqrt(0.75) + epsilon)
        choices = np.stack(candidates)
        count = np.isfinite(choices).sum(axis=0)
        depths[missing] = np.divide(np.nansum(choices, axis=0), count, out=np.full(len(missing), np.nan), where=count > 0)
    ray_hits = int(np.isfinite(depths).sum())

    # Fill isolated open-edge misses from measured neighbours, retaining welded seams.
    edges = np.concatenate([triangles[:, [0, 1]], triangles[:, [1, 2]], triangles[:, [2, 0]]])
    edges = np.unique(np.sort(edges, axis=1), axis=0)
    src = np.concatenate([edges[:, 0], edges[:, 1]])
    dst = np.concatenate([edges[:, 1], edges[:, 0]])
    for _ in range(64):
        finite = np.isfinite(depths[src])
        sums = np.bincount(dst[finite], weights=depths[src[finite]], minlength=len(points))
        counts = np.bincount(dst[finite], minlength=len(points))
        fill = ~np.isfinite(depths) & (counts > 0)
        if not fill.any():
            break
        depths[fill] = sums[fill] / counts[fill]
    unresolved = int((~np.isfinite(depths)).sum())
    if unresolved and open_depth is None:
        raise ValueError(f"{unresolved} vertices have no measured exit or connected measured neighbour; mesh needs closure")
    if unresolved:
        depths[~np.isfinite(depths)] = open_depth / GAME_UNIT_TO_M
    depths = np.maximum(depths, 0.05 / GAME_UNIT_TO_M)
    # Tiny triangles and seams can produce spikes; one conservative neighbour pass smooths them.
    sums = np.bincount(dst, weights=depths[src], minlength=len(points))
    counts = np.bincount(dst, minlength=len(points))
    neighbour = np.divide(sums, counts, out=depths.copy(), where=counts > 0)
    depths = 0.75 * depths + 0.25 * neighbour
    samples = np.column_stack([points, depths]).astype("<f4")
    return samples, {
        "vertices": len(positions), "unique_vertices": len(points),
        "normal_ray_hits": normal_hits, "all_ray_hits": ray_hits,
        "neighbour_fills": len(points) - ray_hits - unresolved,
        "open_component_fallbacks": unresolved,
        "depth_m_percentiles": np.percentile(depths * GAME_UNIT_TO_M, [0, 5, 50, 95, 100]).tolist(),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path, help="Source meshes directory")
    parser.add_argument("output", type=Path, help="New output meshes directory")
    parser.add_argument("--open-depth", type=float, help="Fallback thickness in metres ONLY for disconnected components with no measured exit; otherwise refuse them")
    parser.add_argument("--resume", action="store_true", help="Reuse verified outputs whose source and output checksums still match")
    args = parser.parse_args()
    source, output = args.input.resolve(), args.output.resolve()
    if source == output or source in output.parents or output in source.parents:
        parser.error("Input and output must be separate directories")
    if args.open_depth is not None and (not np.isfinite(args.open_depth) or not 0.05 <= args.open_depth <= 50):
        parser.error("Open-component fallback must be finite and between 0.05 and 50 metres")
    if output.exists() and any(output.rglob("*.nif")) and not args.resume:
        parser.error("Output already contains meshes; use a new directory")
    previous = {}
    report_path = output.parent / "thickness-bake-report.json"
    if args.resume and report_path.exists():
        previous = {r["path"]: r for r in json.loads(report_path.read_text())["meshes"]}
    report, cache, failures = [], {}, []
    for path in sorted(source.rglob("*.nif")):
        data = path.read_bytes()
        nif = Nif(data)
        record = {"path": str(path.relative_to(source)), "input_sha256": hashlib.sha256(data).hexdigest(), "shapes": []}
        target = output / path.relative_to(source)
        old = previous.get(record["path"])
        if old and old["input_sha256"] == record["input_sha256"] and target.exists() and hashlib.sha256(target.read_bytes()).hexdigest() == old["output_sha256"]:
            report.append(old)
            print(f"VERIFIED {record['path']}", flush=True)
            continue
        try:
            original_shapes = list(nif.shapes())
            by_shader = {}
            for index, shader, name, positions, faces in original_shapes:
                key = hashlib.sha256(positions.tobytes() + faces.tobytes()).digest()
                if key not in cache:
                    cache[key] = bake(positions, faces, args.open_depth)
                samples, stats = cache[key]
                by_shader.setdefault(shader, []).append(samples)
                record["shapes"].append({"name": name, **stats})
            for shader, parts in by_shader.items():
                all_samples = np.concatenate(parts)
                positions, inverse = np.unique(all_samples[:, :3], axis=0, return_inverse=True)
                depths = np.full(len(positions), np.inf, dtype=np.float32)
                np.minimum.at(depths, inverse, all_samples[:, 3])
                if len(positions) > 65535:
                    raise ValueError("A shared ice material exceeds 65,535 unique thickness samples")
                nif.add_thickness(shader, np.column_stack([positions, depths]))
            result = nif.encode()
            verified = Nif(result)
            for index, *_ in original_shapes:
                if verified.blocks[index] != Nif(data).blocks[index]:
                    raise ValueError("Geometry bytes changed")
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(result)
            record["output_sha256"] = hashlib.sha256(result).hexdigest()
            report.append(record)
            print(f"OK {record['path']}: {len(record['shapes'])} baked shape(s)", flush=True)
        except ValueError as error:
            failures.append({"path": str(path), "error": str(error)})
            print(f"FAILED {path.name}: {error}", flush=True)
    output.mkdir(parents=True, exist_ok=True)
    report_path.write_text(json.dumps({"meshes": report, "failures": failures, "open_depth_m": args.open_depth}, indent=2) + "\n")
    print(f"Baked {len(report)} meshes; {len(failures)} failures", flush=True)
    if failures:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
