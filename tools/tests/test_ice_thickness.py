"""Geometry and NIF preservation checks for the offline ice thickness baker."""

import importlib.util
import struct
import unittest
from pathlib import Path

import numpy as np

spec = importlib.util.spec_from_file_location("ice_baker", Path(__file__).parents[1] / "bake-ice-thickness.py")
baker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(baker)


def fixture():
    shader = struct.pack("<iiIiiII", 0, -1, 1, 1, -1, 0x82400309, 0x00808021)
    ice = struct.pack("<iI7f", 0, 7, 0.35, 0.85, 0.95, 1, 1, 2, 1)
    opaque = b"opaque collision payload must survive"
    types = [b"BSLightingShaderProperty", b"NiFloatsExtraData", b"UnknownPreservedBlock"]
    return b"".join([
        b"Gamebryo File Format, Version 20.2.0.7\n",
        struct.pack("<IBIII", 0x14020007, 1, 12, 3, 100), b"\x01\x00" * 3,
        struct.pack("<H", len(types)), b"".join(baker.sized(t) for t in types),
        struct.pack("<3H3I", 0, 1, 2, len(shader), len(ice), len(opaque)),
        struct.pack("<II", 1, 6), baker.sized(b"PBRIce"), struct.pack("<I", 0),
        shader, ice, opaque, struct.pack("<Ii", 1, 0),
    ])


class IceThicknessTests(unittest.TestCase):
    def test_closed_box_exit_is_geometric_distance(self):
        points = np.array([[-1, -1, -1], [1, -1, -1], [1, 1, -1], [-1, 1, -1],
                           [-1, -1, 1], [1, -1, 1], [1, 1, 1], [-1, 1, 1]], dtype=float)
        faces = np.array([[0, 2, 1], [0, 3, 2], [4, 5, 6], [4, 6, 7],
                          [0, 1, 5], [0, 5, 4], [1, 2, 6], [1, 6, 5],
                          [2, 3, 7], [2, 7, 6], [3, 0, 4], [3, 4, 7]])
        origins = np.array([[0, 0, 0.99], [0.99, 0, 0], [0, -0.99, 0]])
        directions = np.array([[0, 0, -1], [-1, 0, 0], [0, 1, 0]])
        result = baker.ray_distances(origins, directions, points, faces, 0.001)
        np.testing.assert_allclose(result, 1.99, atol=1e-10)
        scaled = baker.ray_distances(origins * 3, directions, points * 3, faces, 0.001)
        np.testing.assert_allclose(scaled, result * 3, atol=1e-10)

    def test_open_surface_requires_explicit_fallback(self):
        points = np.array([[0, 0, 0], [10, 0, 0], [10, 10, 0], [0, 10, 0]], dtype=float)
        faces = np.array([[0, 1, 2], [0, 2, 3]])
        with self.assertRaisesRegex(ValueError, "mesh needs closure"):
            baker.bake(points, faces)
        samples, report = baker.bake(points, faces, open_depth=2)
        np.testing.assert_allclose(samples[:, 3] * baker.GAME_UNIT_TO_M, 2, rtol=1e-6)
        self.assertEqual(report["all_ray_hits"], 0)
        self.assertEqual(report["open_component_fallbacks"], 4)

    def test_extra_data_preserves_unrelated_blocks_and_footer(self):
        original = fixture()
        nif = baker.Nif(original)
        self.assertEqual(nif.encode(), original)
        before_shader, before_ice, before_collision = nif.blocks
        samples = np.array([[0, 1, 2, 25], [3, 4, 5, 50]], dtype="<f4")
        nif.add_thickness(0, samples)
        result = baker.Nif(nif.encode())
        self.assertEqual(result.blocks[1], before_ice)
        self.assertEqual(result.blocks[2], before_collision)
        self.assertEqual(result.tail, nif.tail)
        self.assertEqual(result.extras(0), [1, 3])
        self.assertEqual(result.blocks[0][20:], before_shader[16:])
        name, count = struct.unpack_from("<iI", result.blocks[3])
        self.assertEqual(result.strings[name], b"PBRIceThickness")
        self.assertEqual(count, 8)
        np.testing.assert_array_equal(np.frombuffer(result.blocks[3], dtype="<f4", offset=8).reshape(-1, 4), samples)
        result.add_thickness(0, samples * 2)
        self.assertEqual(len(result.blocks), 4)
        self.assertEqual(result.extras(0), [1, 3])


if __name__ == "__main__":
    unittest.main()
