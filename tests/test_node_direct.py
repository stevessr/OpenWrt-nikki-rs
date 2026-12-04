"""Checks for automatic DIRECT rules for proxy node server addresses."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

import yaml

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "nikki-rs/files/ucode/proxy-direct.uc"
INIT = ROOT / "nikki-rs/files/nikki-rs.init"
INCLUDE = ROOT / "nikki-rs/files/scripts/include.sh"
MAKEFILE = ROOT / "nikki-rs/Makefile"
VIEW = ROOT / "luci-app-nikki-rs/htdocs/luci-static/resources/view/nikki-rs/mixin.js"


class NodeDirectWiringTests(unittest.TestCase):
    def test_script_builds_cidr_and_domain_rules(self):
        source = SCRIPT.read_text()
        self.assertIn("function direct_rule_for_server", source)
        self.assertIn("function valid_ipv6", source)
        self.assertIn("'IP-CIDR,' + value + '/32,DIRECT,no-resolve'", source)
        self.assertIn("'IP-CIDR6,' + value + '/128,DIRECT,no-resolve'", source)
        self.assertIn("'DOMAIN-SUFFIX,' + value + ',DIRECT'", source)

    def test_script_prepends_rules(self):
        source = SCRIPT.read_text()
        self.assertIn("'.rules = (load(", source)
        self.assertIn("+ (.rules // []))'", source)
        self.assertIn("direct_rule_covered", source)

    def test_init_runs_the_step_after_overrides(self):
        source = INIT.read_text()
        override = source.index('override-manager.sh" apply "$RUN_PROFILE_PATH"')
        hook = source.index('"$PROXY_DIRECT_UC"')
        self.assertLess(override, hook)
        self.assertIn('config_get_bool node_direct "mixin" "proxy_node_direct" 1', source)
        self.assertIn('[ "$node_direct" = 1 ]', source)
        self.assertLess(hook, source.index('mv -f "$RUN_PROFILE_PATH" "$mixin_target"'))

    def test_path_variable_and_packaging(self):
        self.assertIn('PROXY_DIRECT_UC="$UCODE_DIR/proxy-direct.uc"', INCLUDE.read_text())
        self.assertIn("files/ucode/proxy-direct.uc", MAKEFILE.read_text())

    def test_view_offers_toggle_in_rule_tab(self):
        source = VIEW.read_text()
        self.assertIn("s.taboption('rule', form.Flag, 'proxy_node_direct'", source)
        self.assertIn("_('Node Addresses Direct')", source)


@unittest.skipUnless(shutil.which("ucode") and shutil.which("yq"), "ucode and yq are required")
class NodeDirectBehaviorTests(unittest.TestCase):
    CONFIG = """mode: rule
proxies:
  - name: v4
    type: ss
    server: 203.0.113.7
    port: 443
  - name: v6
    type: ss
    server: "2001:db8::1"
    port: 443
  - name: v6b
    type: ss
    server: "[2001:db8::2]"
    port: 443
  - name: dom
    type: trojan
    server: node.example.org
    port: 443
  - name: sub
    type: trojan
    server: a.covered.example
    port: 443
  - name: bad4
    type: ss
    server: 999.1.1.1
    port: 443
  - name: bad6
    type: ss
    server: "2001:::1"
    port: 443
  - name: badhost
    type: ss
    server: "bad,host"
    port: 443
rules:
  - DOMAIN-SUFFIX,covered.example,DIRECT
  - MATCH,GLOBAL
"""

    def test_direct_rules_are_prepended_deduped_and_valid(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "config.yaml"
            path.write_text(self.CONFIG)
            subprocess.run(["ucode", "-S", str(SCRIPT), str(path)], check=True)
            rules = yaml.safe_load(path.read_text())["rules"]
            self.assertEqual(rules[:4], [
                "IP-CIDR,203.0.113.7/32,DIRECT,no-resolve",
                "IP-CIDR6,2001:db8::1/128,DIRECT,no-resolve",
                "IP-CIDR6,2001:db8::2/128,DIRECT,no-resolve",
                "DOMAIN-SUFFIX,node.example.org,DIRECT",
            ])
            self.assertEqual(rules[-2:], ["DOMAIN-SUFFIX,covered.example,DIRECT", "MATCH,GLOBAL"])
            self.assertEqual(len(rules), 6)
            # Re-running must not duplicate anything.
            subprocess.run(["ucode", "-S", str(SCRIPT), str(path)], check=True)
            self.assertEqual(len(yaml.safe_load(path.read_text())["rules"]), 6)

    def test_mapping_style_proxies_and_missing_rules(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "config.yaml"
            path.write_text("proxies:\n  HK:\n    type: ss\n    server: hk.example.net\n    port: 443\n")
            subprocess.run(["ucode", "-S", str(SCRIPT), str(path)], check=True)
            self.assertEqual(yaml.safe_load(path.read_text())["rules"],
                             ["DOMAIN-SUFFIX,hk.example.net,DIRECT"])


if __name__ == "__main__":
    unittest.main()
