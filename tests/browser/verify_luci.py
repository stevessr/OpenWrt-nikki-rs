"""Browser regressions with REAL LuCI runtime/forms and Bootstrap CSS.

Run: python tests/browser/verify_luci.py --luci /path/to/openwrt/luci
Requires Playwright and Chromium. Only RPC data is mocked; no router is changed.
Artifacts default to /tmp/nikki-luci-ui. Not part of backend unittest discovery.
"""
import argparse
import json
import mimetypes
from pathlib import Path
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Thread
from urllib.parse import parse_qs, urlparse
from playwright.sync_api import sync_playwright

parser = argparse.ArgumentParser()
parser.add_argument("--luci", type=Path, required=True)
parser.add_argument("--output", type=Path, default=Path("/tmp/nikki-luci-ui"))
parser.add_argument("--chromium", default="/usr/bin/chromium")
args = parser.parse_args()
ROOT = Path(__file__).resolve().parents[2]
RESOURCE = args.luci / "modules/luci-base/htdocs/luci-static/resources"
APP = ROOT / "luci-app-nikki-rs/htdocs/luci-static/resources"
THEME = args.luci / "themes/luci-theme-bootstrap/htdocs/luci-static/bootstrap"
args.output.mkdir(parents=True, exist_ok=True)
assert (RESOURCE / "luci.js").is_file()

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *unused): pass
    def respond(self, body, mime="text/javascript"):
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.end_headers()
        self.wfile.write(body.encode() if isinstance(body, str) else body)

    def do_GET(self):
        path = urlparse(self.path).path
        if path.startswith("/luci-static/resources/"):
            name = path.removeprefix("/luci-static/resources/")
            if name == "tools/nikki-rs.js":
                return self.respond("'require baseclass'; return baseclass.extend(window.mock);")
            file = (APP if (APP / name).is_file() else RESOURCE) / name
        elif path.startswith("/luci-static/bootstrap/"):
            file = THEME / path.removeprefix("/luci-static/bootstrap/")
        elif path == "/mock.js":
            file = Path(__file__).with_name("mock.js")
        else:
            name = path.rsplit("/", 1)[-1]
            if name not in ("settings", "collections", "overrides", "rules-builder", "app", "editor", "mixin", "profile", "core"):
                name = "settings"
            return self.respond("""<!DOCTYPE html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
<link rel="stylesheet" href="/luci-static/bootstrap/cascade.css">
<link rel="stylesheet" href="/luci-static/bootstrap/mobile.css" media="(max-width: 767px)">
<script>window.cbi_init=function(){};window._=s=>s;</script>
<script src="/luci-static/resources/cbi.js"></script><script src="/mock.js"></script><script src="/luci-static/resources/luci.js"></script>
<script>
window.L=new LuCI({scriptname:'/cgi-bin/luci',pathinfo:'/admin/services/nikki-rs/NAME',
requestpath:['admin','services','nikki-rs','NAME'],resource:'/luci-static/resources',
ubuspath:'/ubus/',sessionid:'mock',token:'mock',pollinterval:0});
L.require('view.nikki-rs.NAME').then(v=>window.currentView=v);
</script></head><body><div class="main"><div id="maincontent" class="container"><div id="view"></div></div></div></body></html>""".replace("NAME", name), "text/html")
        if file.is_file():
            return self.respond(file.read_bytes(), mimetypes.guess_type(str(file))[0] or "application/octet-stream")
        self.send_error(404)

    def do_POST(self):
        path = urlparse(self.path).path
        raw = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        if path.endswith("/cgi-download"):
            fields = parse_qs(raw.decode())
            requested = fields.get("path", [""])[0]
            if requested == "/etc/nikki-rs/profiles/test.yaml":
                return self.respond("mode: rule\nrules:\n  - MATCH,DIRECT\n", "text/plain")
            return self.send_error(404)
        try:
            message = json.loads(raw)
        except (ValueError, KeyError):
            return self.respond("{}", "application/json")
        added = [0]
        def result(req):
            params = req.get("params") or []
            method = params[2] if len(params) > 2 else ""
            if method == "get" and params[3].get("config") == "nikki-rs":
                return {"jsonrpc":"2.0","id":req["id"],"result":[0,{"values":{
                    "config":{".name":"config",".type":"config","enabled":"1","profile":"file:test.yaml","scheduled_restart":"1","scheduled_restart_cron":"15 4 * * 2"},
                    "procd":{".name":"procd",".type":"procd"},
                    "editor":{".name":"editor",".type":"editor"},
                    "mixin":{".name":"mixin",".type":"mixin","rule":"0","rule_provider":"0","mixin_file_content":"0"},
                    "rule1":{".name":"rule1",".type":"rule","enabled":"1","type":"DOMAIN-SUFFIX","matcher":"example.com","node":"PROXY"},
                    "subscription1":{".name":"subscription1",".type":"subscription","name":"Broken feed","success":"0","error":"HTTP 403: access denied","update":"2026-11-16 10:00:00","last_attempt":"2026-11-17 18:40:00","url":"https://secret.example/sub?token=hidden","user_agent":"clash-rs","prefer":"remote"},
                    "status":{".name":"status",".type":"status"}
                }}]}
            if method == "list":
                path = params[3].get("path", "") if len(params) > 3 else ""
                entries = []
                if path.rstrip("/") == "/etc/nikki-rs/profiles":
                    entries = [
                        {"name":"test.yaml","type":"file","size":1024,"mtime":1794950000},
                        {"name":"ruleset","type":"directory","size":4096,"mtime":1794950000}
                    ]
                return {"jsonrpc":"2.0","id":req["id"],"result":[0,{"entries":entries}]}
            if method in ("apply", "confirm"):
                return {"jsonrpc":"2.0","id":req["id"],"result":[0,0]}
            if method == "add":
                added[0] += 1
                return {"jsonrpc":"2.0","id":req["id"],"result":[0,{"section":"cfg%04d" % added[0]}]}
            data = {"access": True} if method == "access" else {"values": {}} if method == "get" else {}
            return {"jsonrpc":"2.0","id":req["id"],"result":[0,data]}
        self.respond(json.dumps([result(r) for r in message] if isinstance(message, list) else result(message)), "application/json")

server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
Thread(target=server.serve_forever, daemon=True).start()
base = f"http://127.0.0.1:{server.server_port}/cgi-bin/luci/admin/services/nikki-rs"
results = []
try:
    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=args.chromium, headless=True, args=["--no-sandbox", "--no-proxy-server"])
        page = browser.new_page(viewport={"width":1440,"height":1000}, screen={"width":390,"height":844})
        errors = []
        page.on("pageerror", lambda error: (errors.append(str(error)), print("PAGE ERROR", error, getattr(error, "stack", ""), flush=True)))
        dialogs = []
        def accept_dialog(dialog):
            dialogs.append(dialog.message)
            dialog.accept()
        page.on("dialog", accept_dialog)
        def visit(name, selector="#view h2"):
            page.goto(base + "/" + name, wait_until="networkidle")
            try:
                page.locator(selector).first.wait_for(timeout=10000)
            except Exception:
                (args.output / "failure.html").write_text(page.content())
                page.screenshot(path=str(args.output / "failure.png"), full_page=True)
                print(page.locator("body").inner_text(), flush=True)
                raise
            assert not errors, errors
        def click(text):
            target = page.get_by_role("button", name=text, exact=True)
            if target.count() > 1:
                target = page.locator('#view [data-tab-active="true"]').get_by_role("button", name=text, exact=True)
            # Long Mixin tabs keep buttons below the sticky tab menu; dispatch
            # the click directly so actionability checks do not fail on layout.
            target.first.evaluate("el => el.click()")
            page.wait_for_timeout(150)
        def screenshot(name):
            page.screenshot(path=str(args.output / (name + ".png")), full_page=True)
        def mobile(name):
            page.mouse.move(0, 0)
            page.wait_for_timeout(600)
            page.set_viewport_size({"width":390,"height":844})
            page.wait_for_timeout(100)
            if not page.evaluate("document.documentElement.scrollWidth <= innerWidth"):
                screenshot(name + "-overflow")
                print(page.evaluate("[...document.querySelectorAll('*')].filter(e=>e.getBoundingClientRect().right>innerWidth).map(e=>[e.tagName,e.className,e.getBoundingClientRect().width]).slice(-15)"), flush=True)
                raise AssertionError(name)
            screenshot(name + "-mobile")
            page.set_viewport_size({"width":1440,"height":1000})
        visit("app")
        page.locator('[data-name="scheduled_restart_cron"]').wait_for()
        (args.output / "cron.html").write_text(page.content())
        state = page.evaluate("""async () => {
            const dom = await L.require('dom'), uci = await L.require('uci');
            const map = dom.findClassInstance(document.querySelector('.cbi-map'));
            const option = map.lookupOption('scheduled_restart_cron', 'config')[0];
            const widget = option.getUIElement('config');
            const original = widget.getValue();
            widget.setValue('0 3 * * 0');
            await map.parse();
            const preset = uci.get('nikki-rs','config','scheduled_restart_cron');
            widget.setValue('*/15  1-5 * * 1,3');
            await map.parse();
            const custom = uci.get('nikki-rs','config','scheduled_restart_cron');
            widget.setValue('60 3 * * *');
            let rejected = false;
            try { await map.parse(); } catch { rejected = true; }
            widget.setValue('0 3 * * 0');
            await map.parse();
            return {original,preset,custom,rejected};
        }""")
        assert state == {"original":"15 4 * * 2","preset":"0 3 * * 0","custom":"*/15 1-5 * * 1,3","rejected":True}, state
        screenshot("cron")
        mobile("cron")
        results.append("restart Cron: native preset/custom combobox, preserve stored schedule, validation, normalized UCI write")
        visit("settings")
        assert page.locator(".cbi-tabmenu").count() == 1
        assert page.locator(".cbi-tabmenu li").count() == 3
        assert page.get_by_text("Duplicate mode", exact=True).count() == 0
        page.get_by_label("Change behavior for Routing mark").select_option("set")
        page.get_by_label("Routing mark", exact=True).fill("42")
        click("Save settings")
        assert page.evaluate("calls.find(c=>c.op==='settingsPatch').delta['routing-mark']") == 42
        assert page.locator(".cbi-tabmenu").count() == 1
        assert page.get_by_label("Bind address", exact=True).is_disabled()
        page.locator(".cbi-tabmenu a").filter(has_text="Cache").click()
        page.get_by_label("Store selected", exact=True).select_option("false")
        click("Review merged configuration")
        assert page.locator(".modal textarea").input_value() == "mode: rule\n"
        click("Close")
        click("Test and apply safely")
        assert page.evaluate("calls.some(c=>c.op==='configApply')")
        screenshot("settings")
        mobile("settings")
        results.append("settings: native tabs, reload, typed save, inheritance, preview, safe apply")
        visit("collections")
        page.locator('#view .cbi-tabmenu li[data-tab="proxy-groups"] a').click()
        assert page.locator(".cbi-section-table").count() > 0
        page.locator('#view [data-tab-active="true"]').get_by_role("button", name="Edit", exact=True).first.click()
        page.locator(".modal").wait_for(state="visible")
        (args.output / "collection-modal.html").write_text(page.content())
        page.locator('.modal input[id$=".name"]').fill("Renamed")
        click("Save")
        click("Save collection")
        payload = page.evaluate("calls.filter(c=>c.op==='collectionWrite'&&!c.draft).at(-1).data")
        assert payload[0]["name"] == "Renamed", payload
        assert payload[0]["custom"] == {"retained": True}, payload
        assert payload[0]["proxies"] == ["DIRECT"], payload
        assert not any(k.startswith(".") for k in payload[0]), payload
        page.locator('#view [data-tab-active="true"]').get_by_role("button", name="Clone", exact=True).first.click()
        page.wait_for_timeout(200)
        click("Save collection")
        cloned = page.evaluate("calls.filter(c=>c.op==='collectionWrite'&&!c.draft).at(-1).data")
        assert len(cloned) == 3 and cloned[-1]["name"] == "Renamed-copy", cloned
        page.locator('#view [data-tab-active="true"]').get_by_role("button", name="Delete", exact=True).last.click()
        page.wait_for_timeout(200)
        click("Save collection")
        assert len(page.evaluate("calls.filter(c=>c.op==='collectionWrite'&&!c.draft).at(-1).data")) == 2
        page.locator('#view [data-tab-active="true"]').get_by_role("button", name="Edit", exact=True).first.click()
        page.locator('.modal input[id$=".name"]').fill("Unsaved group")
        click("Save")
        page.locator('#view .cbi-tabmenu li[data-tab="listeners"] a').click()
        page.wait_for_timeout(200)
        page.locator('#view [data-tab-active="true"]').get_by_role("button", name="Edit", exact=True).first.click()
        page.locator('.modal input[id$=".port"]').fill("70000")
        click("Save")
        assert page.locator(".modal").is_visible()
        page.locator('.modal input[id$=".port"]').fill("9090")
        click("Save")
        click("Save collection")
        assert page.evaluate("calls.filter(c=>c.op==='collectionWrite'&&!c.draft).at(-1).data[0].port") == 9090
        screenshot("collections")
        mobile("collections")
        page.locator('#view .cbi-tabmenu li[data-tab="proxy-groups"] a').click()
        assert page.get_by_text("Unsaved group", exact=True).count() == 1
        click("Save collection")
        saved = page.evaluate("calls.filter(c=>c.op==='collectionWrite'&&!c.draft).at(-1)")
        assert saved["module"] == "proxy-groups" and saved["data"][0]["name"] == "Unsaved group", saved
        page.locator('#view .cbi-tabmenu li[data-tab="proxy-providers"] a').click()
        page.wait_for_timeout(200)
        assert page.locator("#view .cbi-tabmenu").count() == 1
        assert page.locator("#view .cbi-tabmenu li").count() == 3
        assert page.locator("#collection-module").count() == 0
        assert page.evaluate("""() => {
            const ids = [...document.querySelectorAll('#view [id]')].map(n => n.id);
            return new Set(ids).size === ids.length;
        }""")
        page.locator('#view [data-tab-active="true"]').get_by_role("button", name="Edit", exact=True).first.click()
        click("Save")
        click("Preview effective YAML")
        assert page.evaluate("calls.filter(c=>c.op==='collectionWrite').at(-1).data.provider['health-check'].enable")
        click("Close")
        results.append("collections: real GridSection/modal, edit, range validation, typed payload, unknown fields, provider maps, native tabs, independent drafts")
        visit("collections?fail=listeners")
        page.locator('#view .cbi-tabmenu li[data-tab="listeners"] a').click()
        assert page.locator('#view [data-tab="listeners"] .alert-message').inner_text() == "Error: Mock read failure"
        page.locator('#view .cbi-tabmenu li[data-tab="proxy-groups"] a').click()
        assert page.locator('#view [data-tab="proxy-groups"] .cbi-section-table').count() == 1
        results.append("collections: one failed module does not break the other native tabs")
        visit("overrides?module=rules")
        assert page.get_by_label("Module", exact=True).input_value() == "rules"
        assert "nikki-rules" in page.locator("#view textarea").input_value()
        click("Preview routing rules")
        rule_preview = page.locator(".modal").inner_text()
        assert "example.com" in rule_preview and "PROXY" in rule_preview, rule_preview
        assert "MATCH" in rule_preview and "DIRECT" in rule_preview, rule_preview
        click("Close")
        click("Preview merged configuration")
        click("Close")
        click("Review configuration changes")
        click("Close")
        screenshot("overrides")
        mobile("overrides")
        visit("rules-builder")
        assert page.url.endswith("/overrides?module=rules"), page.url
        results.append("advanced: module deep link, existing rule YAML, preview/review, legacy bookmark")
        visit("editor", "#view textarea")
        assert page.get_by_role("button", name="Compare effective configuration", exact=True).count() == 1
        page.get_by_label("Choose File", exact=True).select_option("/etc/nikki-rs/mixin.yaml")
        click("Compare effective configuration")
        page.locator(".modal").wait_for(state="visible")
        modal = page.locator(".modal").inner_text()
        assert "223.5.5.5" in modal and "127.0.0.1" in modal, modal
        assert "test comparison" in modal, modal
        page.get_by_role("button", name="Rules view", exact=True).click()
        rule_view = page.locator(".modal").inner_text()
        assert "new.example" in rule_view and "REJECT" in rule_view, rule_view
        assert "Added rule providers: block" in rule_view, rule_view
        screenshot("editor-diff-rules")
        mobile("editor-diff")
        click("Close")
        results.append("editor: effective configuration comparison, readable YAML diff, credential warning, mobile layout")
        visit("profile", "#view .cbi-map")
        click("Compare selected profile with effective config")
        page.locator(".modal").wait_for(state="visible")
        profile_modal = page.locator(".modal").inner_text()
        assert "test profile comparison" in profile_modal, profile_modal
        assert "MATCH" in profile_modal and "DIRECT" in profile_modal, profile_modal
        assert "Added lines: 1" in profile_modal, profile_modal
        page.get_by_label("Show unchanged rules").check()
        assert "example.com" in page.locator(".modal").inner_text()
        page.get_by_role("button", name="YAML diff", exact=True).click()
        assert "mode: rule" in page.locator(".modal").inner_text()
        screenshot("profile-effective-diff")
        mobile("profile-effective-diff")
        click("Close")
        results.append("profile: effective configuration diff after mixin and overrides, rules and YAML views")
        inventory = page.locator("#view").inner_text()
        assert "Profile Files" in inventory and "test.yaml" in inventory and "SELECTED" in inventory.upper(), inventory
        assert "HTTP 403: access denied" in inventory and "Last Update Error" in inventory, inventory
        assert "token=hidden" not in inventory, "subscription URL/token leaked into the table"
        assert "test.yaml" in inventory and "SELECTED" in inventory.upper(), inventory
        assert page.get_by_role("link", name="Open in Editor", exact=True).count() == 1
        click("Update")
        assert page.get_by_role("button", name="Updating…", exact=True).is_disabled()
        page.wait_for_timeout(2100)
        page.get_by_text("HTTP 403: access denied", exact=False).last.wait_for(timeout=3000)
        assert page.evaluate("calls.some(c=>c.op==='updateSubscription')"), "update handler should surface structured failure"
        page.get_by_role("link", name="Open in Editor", exact=True).click()
        page.locator("#view textarea").wait_for()
        assert page.url.endswith("?file=%2Fetc%2Fnikki-rs%2Fprofiles%2Ftest.yaml"), page.url
        assert page.get_by_label("Choose File", exact=True).input_value() == "/etc/nikki-rs/profiles/test.yaml"
        assert "MATCH,DIRECT" in page.locator("#view textarea").input_value()
        results.append("profile: profile file inventory, direct editor navigation, subscription failure detail and retry feedback")
        visit("mixin", "#view .cbi-map")
        page.locator(".cbi-tabmenu a").filter(has_text="Rule Config").click()
        page.wait_for_timeout(200)
        click("Import rules from selected profile")
        page.wait_for_timeout(1800)
        assert page.evaluate("sessionStorage.getItem('profileRuleImportCalled') === '1'"), "rule import RPC not called: " + repr(dialogs)
        assert any("Imported rules: 1" in message for message in dialogs), dialogs
        assert any("duplicates skipped: 2" in message for message in dialogs), dialogs
        assert any("unsupported skipped: 1" in message for message in dialogs), dialogs
        screenshot("mixin-rule-import")
        results.append("mixin: one-click rule import from selected profile with deduplication")
        click("Import nodes from config file")
        page.wait_for_timeout(300)
        click("Load and preview")
        page.wait_for_timeout(600)
        assert page.evaluate("sessionStorage.getItem('extractConfigProxiesCalled') === '1'"), "node import RPC not called"
        modal = page.locator("#modal_overlay")
        assert modal.get_by_text("HK-01", exact=False).count() >= 1 and modal.get_by_text("US-02", exact=False).count() >= 1, modal.inner_text()
        screenshot("mixin-node-import")
        click("Import selected")
        page.wait_for_timeout(1800)
        assert any("Imported nodes: 2" in message for message in dialogs), dialogs
        results.append("mixin: import proxy nodes from another configuration file with preview and selection")
        visit("core", "#view .cbi-map")
        click("Install / Update Core")
        assert page.evaluate("calls.some(c=>c.op==='coreUpdate')")
        assert "Core download failed" in page.locator("#view").inner_text()
        results.append("core: asynchronous operation feedback and update log")
        assert not errors, errors
        browser.close()
finally:
    server.shutdown()
(args.output / "result.json").write_text(json.dumps({"passed":results,"page_errors":errors,"backend":"mock RPC, real LuCI modules and Bootstrap CSS"}, indent=2))
print(json.dumps(results, indent=2))
