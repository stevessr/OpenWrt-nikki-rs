"""Checks for the Mixin proxy node importer (view, RPC contract, YAML output)."""
from pathlib import Path
import json
import shutil
import subprocess
import unittest

import yaml

ROOT = Path(__file__).resolve().parents[1]
VIEW = ROOT / "luci-app-nikki-rs/htdocs/luci-static/resources/view/nikki-rs/mixin.js"
TOOL = ROOT / "luci-app-nikki-rs/htdocs/luci-static/resources/tools/nikki-rs.js"
MOCK = ROOT / "tests/browser/mock.js"


class NodeImportWiringTests(unittest.TestCase):
    def test_view_offers_import_button_and_dialog(self):
        source = VIEW.read_text()
        self.assertIn("'_import_config_nodes'", source)
        self.assertIn("_('Import nodes from config file')", source)
        self.assertIn("function showNodeImportDialog(map)", source)
        self.assertIn("nikki.listImportableConfigs()", source)
        self.assertIn("nikki.extractConfigProxies(", source)

    def test_dialog_creates_enabled_proxy_node_sections(self):
        source = VIEW.read_text()
        self.assertIn("uci.set('nikki-rs', 'mixin', 'proxy_node', '1')", source)
        self.assertIn("uci.add('nikki-rs', 'proxy_node')", source)
        self.assertIn("uci.set('nikki-rs', section, 'yaml', yaml)", source)
        self.assertIn("_('Provide a node link or a YAML configuration.')", source)
        self.assertNotIn("linkOption.rmempty = false", source)

    def test_client_declares_the_import_rpc(self):
        source = TOOL.read_text()
        self.assertIn("method: 'list_importable_configs'", source)
        self.assertIn("method: 'extract_config_proxies'", source)
        self.assertIn("listImportableConfigs: function ()", source)
        self.assertIn("extractConfigProxies: function (path, content)", source)

    def test_browser_mock_answers_the_import_rpc(self):
        source = MOCK.read_text()
        self.assertIn("listImportableConfigs:", source)
        self.assertIn("extractConfigProxies:", source)


@unittest.skipUnless(shutil.which("node"), "Node.js is required")
class NodeImportBehaviorTests(unittest.TestCase):
    PROXIES = [
        {
            "name": "HK 01",
            "type": "ss",
            "server": "hk.example.org",
            "port": 8443,
            "cipher": "aes-128-gcm",
            "password": "p@ss word",
            "udp": True,
            "plugin": "obfs",
            "plugin-opts": {"mode": "http", "host": "bing.com"},
            "alpn": ["h2", "http/1.1"],
        },
        {
            "name": "VLESS R",
            "type": "vless",
            "server": "203.0.113.9",
            "port": 443,
            "uuid": "uuid-1",
            "tls": True,
            "servername": "example.org",
            "reality-opts": {"public-key": "pubkey", "short-id": "abcd"},
            "ws-opts": {"path": "/ws", "headers": {"Host": "example.org"}},
            "flow": "xtls-rprx-vision",
        },
    ]

    @classmethod
    def setUpClass(cls):
        cls.helpers = cls._run_helpers()

    @classmethod
    def _run_helpers(cls):
        script = r'''
const fs = require('node:fs');
const source = fs.readFileSync(process.argv[1], 'utf8');
const marker = '\nreturn view.extend({';
const index = source.lastIndexOf(marker);
if (index < 0) throw new Error('view.extend block not found');
const body = source.substring(0, index) + '\n;return {' +
    ['objectToYaml', 'parseProxyLinksFromText', 'looksLikeProxyLinkList',
     'uniqueProxyNodeName', 'importNodeLabel', 'proxyNameFromYaml'].join(',') + '};';
const helpers = new Function('uci', 'window', body)(
    { sections: () => [] },
    { atob: value => Buffer.from(value, 'base64').toString('binary') });

const proxies = JSON.parse(process.argv[2]);
const used = new Set(['HK-01']);
const result = {
    yaml: proxies.map(proxy => helpers.objectToYaml(proxy)),
    linkList: helpers.looksLikeProxyLinkList('trojan://secret@1.2.3.4:443#Node%20A'),
    yamlIsList: helpers.looksLikeProxyLinkList('proxies:\n  - name: a\n    type: ss'),
    links: helpers.parseProxyLinksFromText('# comment\ntrojan://secret@1.2.3.4:443#Node%20A\n'),
    names: [helpers.uniqueProxyNodeName('HK-01', used), helpers.uniqueProxyNodeName('HK-01', used)],
    labels: [helpers.importNodeLabel({ name: '  A  ' }),
             helpers.importNodeLabel({ server: 'example.org', port: 8080 }),
             helpers.importNodeLabel({ type: 'ss' })],
    parsedNames: [helpers.proxyNameFromYaml('name: "HK 01"\ntype: ss\n'),
                  helpers.proxyNameFromYaml('type: ss\n')]
};
console.log(JSON.stringify(result));
'''
        output = subprocess.run(
            ["node", "-e", script, str(VIEW), json.dumps(cls.PROXIES)],
            check=True, capture_output=True, text=True).stdout
        return json.loads(output)

    def test_generated_yaml_roundtrips_through_yaml(self):
        for proxy, text in zip(self.PROXIES, self.helpers["yaml"]):
            self.assertEqual(yaml.safe_load(text), proxy, text)

    def test_generated_yaml_is_a_proxy_mapping_not_a_list(self):
        text = self.helpers["yaml"][0]
        self.assertTrue(text.startswith("name:"), text)
        self.assertNotIn("- name:", text)

    def test_link_list_detection_and_parsing(self):
        self.assertTrue(self.helpers["linkList"])
        self.assertFalse(self.helpers["yamlIsList"])
        links = self.helpers["links"]
        self.assertEqual(len(links), 1)
        self.assertEqual(links[0]["type"], "trojan")
        self.assertEqual(links[0]["server"], "1.2.3.4")
        self.assertEqual(links[0]["port"], 443)
        self.assertEqual(links[0]["name"], "Node A")

    def test_duplicate_names_are_renamed(self):
        self.assertEqual(self.helpers["names"], ["HK-01 2", "HK-01 3"])

    def test_labels_and_yaml_names(self):
        self.assertEqual(self.helpers["labels"], ["A", "example.org:8080", "imported-node"])
        self.assertEqual(self.helpers["parsedNames"], ["HK 01", ""])


if __name__ == "__main__":
    unittest.main()
