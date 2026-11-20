"""Regression tests for the Nikki RS LuCI status fix, dashboard tab, and SubBoost removal."""
import json
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
MENU = ROOT / "luci-app-nikki-rs/root/usr/share/luci/menu.d/luci-app-nikki-rs.json"
TOOL = ROOT / "luci-app-nikki-rs/htdocs/luci-static/resources/tools/nikki-rs.js"
BACKEND = ROOT / "luci-app-nikki-rs/root/usr/share/rpcd/ucode/luci.nikki-rs"
APP = ROOT / "luci-app-nikki-rs/htdocs/luci-static/resources/view/nikki-rs/app.js"
DASHBOARD = ROOT / "luci-app-nikki-rs/htdocs/luci-static/resources/view/nikki-rs/dashboard.js"


class StatusFixTests(unittest.TestCase):
    def test_backend_has_service_status(self):
        src = BACKEND.read_text()
        self.assertIn('service_status: {', src)
        self.assertIn("ubus call service list", src)
        self.assertIn("pidof clash-rs", src)

    def test_frontend_status_uses_fallback(self):
        src = TOOL.read_text()
        self.assertIn("method: 'service_status'", src)
        # rc list must remain as fallback only
        self.assertIn("callRCList('nikki-rs')", src)

    def test_app_status_handles_rich_object(self):
        src = APP.read_text()
        self.assertIn('status.pid', src)


class DashboardTabTests(unittest.TestCase):
    def test_menu_has_dashboard_without_subboost(self):
        menu = json.loads(MENU.read_text())
        self.assertNotIn("admin/services/nikki-rs/subboost", menu)
        entry = menu["admin/services/nikki-rs/dashboard"]
        self.assertEqual(entry["action"]["path"], "nikki-rs/dashboard")

    def test_dashboard_view_exists_and_embeds_core_ui(self):
        src = DASHBOARD.read_text()
        self.assertIn('/ui/', src)
        self.assertIn('iframe', src)
        self.assertIn('secret', src)


class SubBoostRemovalTests(unittest.TestCase):
    def test_view_file_removed(self):
        self.assertFalse(
            (ROOT / "luci-app-nikki-rs/htdocs/luci-static/resources/view/nikki-rs/subboost.js").exists()
        )

    def test_no_subboost_references_in_luci_app(self):
        for path in (ROOT / "luci-app-nikki-rs").rglob("*"):
            if path.is_file() and path.suffix in {".js", ".json"}:
                self.assertNotIn("subboost", path.read_text().lower(), path)


if __name__ == "__main__":
    unittest.main()
