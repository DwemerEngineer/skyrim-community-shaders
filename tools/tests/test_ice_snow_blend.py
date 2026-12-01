"""Check per-NIF snow authoring without changing geometry or optical parameters."""

import importlib.util
import struct
import unittest
from pathlib import Path

from test_ice_thickness import baker, fixture

spec = importlib.util.spec_from_file_location("ice_snow", Path(__file__).parents[1] / "set-ice-snow-blend.py")
snow = importlib.util.module_from_spec(spec)
spec.loader.exec_module(snow)


class IceSnowBlendTests(unittest.TestCase):
    def test_add_blend_preserves_optics_geometry_and_footer(self):
        original = baker.Nif(fixture())
        modified = baker.Nif(fixture())
        changed = snow.set_snow_blend(modified, 0.5)
        result = baker.Nif(modified.encode())
        self.assertEqual(changed, {1})
        self.assertEqual(struct.unpack_from("<I", result.blocks[1], 4)[0], 8)
        self.assertEqual(result.blocks[1][8:36], original.blocks[1][8:36])
        self.assertEqual(struct.unpack_from("<f", result.blocks[1], 36)[0], 0.5)
        self.assertEqual(result.blocks[0], original.blocks[0])
        self.assertEqual(result.blocks[2], original.blocks[2])
        self.assertEqual(result.tail, original.tail)

    def test_existing_blend_replaced_without_appending_parameters(self):
        nif = baker.Nif(fixture())
        snow.set_snow_blend(nif, 0)
        snow.set_snow_blend(nif, 1)
        self.assertEqual(len(nif.blocks[1]), 40)
        self.assertEqual(struct.unpack_from("<f", nif.blocks[1], 36)[0], 1)

    def test_legacy_six_values_require_explicit_scattering(self):
        nif = baker.Nif(fixture())
        nif.blocks[1] = nif.blocks[1][:4] + struct.pack("<I", 6) + nif.blocks[1][8:32]
        before = nif.encode()
        with self.assertRaisesRegex(ValueError, "missing-scattering"):
            snow.set_snow_blend(nif, 0.5)
        self.assertEqual(nif.encode(), before)
        snow.set_snow_blend(nif, 0.5, missing_scattering=0.02)
        self.assertAlmostEqual(struct.unpack_from("<f", nif.blocks[1], 32)[0], 0.02)

    def test_invalid_blend_leaves_mesh_unchanged(self):
        for blend in (float("nan"), float("inf"), -0.1, 1.1):
            with self.subTest(blend=blend):
                nif = baker.Nif(fixture())
                with self.assertRaises(ValueError):
                    snow.set_snow_blend(nif, blend)
                self.assertEqual(nif.encode(), fixture())


if __name__ == "__main__":
    unittest.main()
