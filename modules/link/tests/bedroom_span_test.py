"""Guard the unmodified stock package and API-only boundary."""

import unittest
from pathlib import Path


class IsolationTest(unittest.TestCase):
    def test_stock_only(self):
        link = Path(__file__).resolve().parents[1]
        nix = (link / "ledfx.nix").read_text()
        self.assertIn("ExecStart = lib.getExe pkgs.ledfx;", nix)
        for forbidden in (
            "overrideAttrs",
            "postInstall",
            "substituteInPlace",
            ".patch",
        ):
            self.assertNotIn(forbidden, nix)
        for source in ("bedroom.py", "bedroom_controller.py"):
            text = (link / source).read_text()
            for forbidden in (
                "import ledfx",
                "from ledfx",
                "update_pixels",
                "assemble_frame",
                "global_brightness",
                "/api/devices",
                "/api/config",
                "ack.json",
            ):
                self.assertNotIn(forbidden, text)


if __name__ == "__main__":
    unittest.main()
