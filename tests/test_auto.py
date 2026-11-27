import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
AUTO = ROOT / "auto.sh"


def run_auto(env_extra=None, args=("--dry-run",)):
    env = dict(os.environ)
    env.update(env_extra or {})
    return subprocess.run(
        ["bash", str(AUTO), *args],
        capture_output=True,
        text=True,
        env=env,
        timeout=60,
    )


class AutoDryRunTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.env = {"AGSBX_HOME": self.tmp.name}

    def tearDown(self):
        self.tmp.cleanup()

    def test_all_protocols_on_by_default(self):
        result = run_auto(self.env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        for var in [
            "vlpt", "vmpt", "hypt", "tupt", "xhpt", "vxpt",
            "anpt", "arpt", "xupt", "xcpt", "snpt",
        ]:
            self.assertIn(f"on  {var}:", result.stdout)
        for var in ["vwpt", "sspt", "sopt"]:
            self.assertIn(f"off {var}:", result.stdout)
        self.assertIn("argo=vxpt", result.stdout)

    def test_fixed_domain_protocols_absent(self):
        result = run_auto(self.env)
        self.assertNotIn("nvpt", result.stdout)
        self.assertNotIn("agn", result.stdout)

    def test_off_list_disables_protocols(self):
        env = dict(self.env, AGSBX_OFF="sopt,snpt")
        result = run_auto(env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("off sopt:", result.stdout)
        self.assertIn("off snpt:", result.stdout)

    def test_preset_port_is_kept(self):
        env = dict(self.env, hypt="8443")
        result = run_auto(env)
        self.assertIn("hypt:port_hy2:udp:Hysteria2 port=8443", result.stdout)

    def test_existing_install_blocks(self):
        Path(self.tmp.name, "sing-box").touch()
        result = run_auto(self.env, args=())
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("existing ArgoSBX install", result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
