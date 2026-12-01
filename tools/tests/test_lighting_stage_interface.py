"""Compile the shared Lighting VS against PBR PS inputs, as runtime pairs them."""

import itertools
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def find_fxc():
    configured = os.environ.get("FXC") or shutil.which("fxc")
    if configured:
        return Path(configured)
    sdk = Path(os.environ.get("ProgramFiles(x86)", "C:/Program Files (x86)")) / "Windows Kits/10/bin"
    return next(iter(sorted(sdk.glob("*/x64/fxc.exe"), reverse=True)), None)


def signature(assembly, section):
    block = assembly.split(f"// {section} signature:", 1)[1].split("\n//\n", 2)[1]
    rows = {}
    for line in block.splitlines():
        match = re.match(
            r"// (\w+)\s+(\d+)\s+([xyzw]+)\s+(\d+)\s+(\w+)\s+(\w+)\s*([xyzw]*)\s*$", line
        )
        if match:
            name, index, mask, register, system, fmt, used = match.groups()
            rows[(name.upper(), int(index))] = (mask, int(register), fmt, used, system)
    if not rows:
        raise ValueError(f"No {section} signature rows found")
    return rows


class LightingStageInterfaceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.fxc = find_fxc()
        if cls.fxc is None:
            raise unittest.SkipTest("Windows SDK FXC required; set FXC to its executable path")

    def compile_signature(self, folder, stage, defines):
        output = folder / f"{stage}.asm"
        command = [str(self.fxc), "/nologo", "/O3", "/T", f"{stage}_5_0", "/E", "main"]
        command += ["/I", str(ROOT / "package/Shaders")]
        for feature in sorted((ROOT / "features").glob("*/Shaders")):
            command += ["/I", str(feature)]
        for define in defines:
            command += ["/D", define]
        command += ["/Fo", str(folder / f"{stage}.bin"), "/Fc", str(output), str(ROOT / "package/Shaders/Lighting.hlsl")]
        result = subprocess.run(command, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return signature(output.read_text(), "Output" if stage == "vs" else "Input")

    def test_shared_vertex_shader_supplies_pbr_pixel_inputs(self):
        # State::ModifyShaderLookup removes TruePbr from the VS descriptor.
        # Compiling both stages with TRUE_PBR hides the interface regression.
        for geometry in ((), ("VC",), ("VC", "PROJECTED_UV"), ("VC", "PROJECTED_UV", "GLINT"), ("VC", "TREE_ANIM")):
            for deferred, ice in itertools.product(((), ("DEFERRED",)), ((), ("TRUE_PBR_ICE",))):
                with self.subTest(geometry=geometry, deferred=deferred, ice=ice), tempfile.TemporaryDirectory() as temp:
                    folder = Path(temp)
                    vertex = self.compile_signature(folder, "vs", ("VSHADER",) + geometry)
                    pixel = self.compile_signature(folder, "ps", ("PSHADER", "TRUE_PBR") + geometry + deferred + ice)
                    self.assertIn(("TEXCOORD", 13), vertex, "Shared VS must always export initialized ice depth")
                    self.assertIn(("TEXCOORD", 13), pixel, "PBR PS must consume ice depth")
                    for semantic, (mask, register, fmt, used, system) in pixel.items():
                        if not used or system not in ("NONE", "POS"):
                            continue
                        self.assertIn(semantic, vertex, f"PS input {semantic} has no VS output")
                        vs_mask, vs_register, vs_fmt, _, _ = vertex[semantic]
                        self.assertEqual((register, fmt), (vs_register, vs_fmt), semantic)
                        self.assertTrue(set(used) <= set(vs_mask), (semantic, used, vs_mask))


if __name__ == "__main__":
    unittest.main()
