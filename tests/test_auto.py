import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
AUTO = ROOT / "auto.sh"
ARGOSBX = ROOT / "argosbx.sh"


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
        self.assertIn("argo=vmpt", result.stdout)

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


    def test_usage_plan_from_env(self):
        env = dict(self.env, AGSBX_TOTAL_BYTES="1099511627776", AGSBX_RESET_DAY="10")
        result = run_auto(env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("usage=on total=1099511627776 reset_day=10 display=monthly", result.stdout)
        env = dict(self.env, AGSBX_DISPLAY="cumulative")
        result = run_auto(env)
        self.assertIn("usage=on total=0 reset_day=1 display=cumulative", result.stdout)
        env = dict(self.env, AGSBX_DISPLAY="cumulative", AGSBX_TOTAL_BYTES="109951162777600")
        result = run_auto(env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("display=cumulative", result.stdout)

class PureIPv6Test(unittest.TestCase):
    def test_nat64_bootstrap_before_downloads(self):
        text = AUTO.read_text()
        # Header documents the manual first step (GitHub has no AAAA).
        self.assertIn("2a00:1098:2b::1", text)
        self.assertIn("ensure_nat64_dns()", text)
        main = text[text.index("\nmain() {"):]
        self.assertLess(main.index("\n  ensure_nat64_dns\n"), main.index("\n  run_install\n"))

    def test_dry_run_does_not_touch_resolv_conf(self):
        with tempfile.TemporaryDirectory() as tmp:
            resolv = Path(tmp, "resolv.conf")
            resolv.write_text("nameserver 8.8.8.8\n")
            env = {"AGSBX_HOME": tmp, "AGSBX_RESOLV_CONF": str(resolv)}
            result = run_auto(env)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(resolv.read_text(), "nameserver 8.8.8.8\n")

    def test_firewall_covers_both_stacks(self):
        text = AUTO.read_text()
        body = text[text.index("post_firewall() {"):text.index("post_subscription_systemd() {")]
        self.assertIn("for fw in iptables ip6tables", body)
        self.assertNotIn("iptables -C INPUT", body)

    def test_print_result_keeps_ipv6_brackets(self):
        text = AUTO.read_text()
        body = text[text.index("print_result() {"):text.index("\nmain() {")]
        self.assertNotIn("tr -d '[]'", body)
        self.assertIn("curl -s6m5", body)

    def test_subscription_server_fields_are_bare(self):
        text = ARGOSBX.read_text()
        # Clash YAML would parse server: [v6] as a list; sing-box JSON
        # server fields also need the bare address.
        self.assertIn("server_ip_bare=", text)
        self.assertIn("add_bare=", text)
        for bad in ["server: $server_ip\n", '"server": "$server_ip"',
                    "server: $add\n", '"server": "$add"']:
            self.assertNotIn(bad, text)
        # Share links keep the bracketed form.
        self.assertIn("@$server_ip:", text)


if __name__ == "__main__":
    unittest.main()
