"""Test legacy Gowin strategy selection without requiring proprietary tools."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
import xml.etree.ElementTree as ET

spec = importlib.util.spec_from_file_location(
    "gowin_gen", Path(__file__).resolve().parents[1] / "tools" / "generate_m3_gowin_tcl.py"
)
gen = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gen)


class GowinOptionsTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.project = root / "test_fb.gprj"
        self.out = root / "impl" / "headless.tcl"
        self.out.parent.mkdir()
        (self.out.parent / "project_process_config.json").write_text(json.dumps({
            "TopModule": "top", "Synthesize_tool": "GowinSyn", "SSPI": True, "MSPI": True
        }), encoding="utf-8")
        proj = ET.Element("Project")
        ET.SubElement(proj, "Device", name="GW2AR-18C", pn="GW2AR-LV18QN88C8/I7")
        files = ET.SubElement(proj, "FileList")
        sources = [("fpga_sd_burst.sv", "verilog"),
                   ("a2n20v2_enhanced_dualrate.sdc", "sdc"),
                   ("a2n20v2_enhanced.cst", "cst")]
        sources += [(f"dummy{i}.sv", "verilog") for i in range(40)]
        for name, kind in sources:
            (root / name).touch()
            ET.SubElement(files, "File", path=name, type=f"file.{kind}", enable="1")
        ET.ElementTree(proj).write(self.project, encoding="utf-8")

    def test_default(self):
        info = gen.generate(self.project, self.out, "all")
        tcl = self.out.read_text()
        self.assertNotIn("-place_option", tcl)
        self.assertNotIn("-route_option", tcl)
        self.assertIn("    run all", tcl)
        self.assertIsNone(info["place_option"])
        self.assertIsNone(info["route_option"])

    def test_gowin_version_one_declaration(self):
        text = self.project.read_text(encoding="utf-8")
        self.project.write_text(
            '<?xml version="1" encoding="UTF-8"?>\n' + text,
            encoding="utf-8")
        root = gen.parse_gowin_project(self.project)
        self.assertEqual(root.tag, "Project")

    def test_all_legacy_options(self):
        gen.generate(self.project, self.out, "all")
        default = self.out.read_text()
        for place in (0, 1):
            for route in (0, 1, 2):
                with self.subTest(place=place, route=route):
                    info = gen.generate(self.project, self.out, "all", place, route)
                    tcl = self.out.read_text()
                    self.assertEqual(info["place_option"], place)
                    self.assertEqual(info["route_option"], route)
                    self.assertEqual(tcl, default.replace("    run all",
                        f"    set_option -place_option {place}\n"
                        f"    set_option -route_option {route}\n    run all"))

    def test_independent_options(self):
        gen.generate(self.project, self.out, "all", route_option=1)
        tcl = self.out.read_text()
        self.assertNotIn("-place_option", tcl)
        self.assertIn("set_option -route_option 1", tcl)

    def test_invalid_options(self):
        for place, route in ((2, None), (-1, None), (None, 3), (None, -1)):
            with self.subTest(place=place, route=route):
                with self.assertRaises(ValueError):
                    gen.generate(self.project, self.out, "all", place, route)
                self.assertFalse(self.out.exists())


if __name__ == "__main__":
    unittest.main()
