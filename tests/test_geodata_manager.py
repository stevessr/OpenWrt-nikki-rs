"""Offline HTTP regression tests for effective-profile GeoData lifecycle.

NIKKI_UCODE may point to a host ucode build. No production router is modified.
"""
import gzip
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

try:
    from .test_geodata_validation import make_mmdb, make_geosite
except ImportError:
    from test_geodata_validation import make_mmdb, make_geosite

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'nikki-rs/files/scripts/geodata-manager.sh'
UCODE_DIR = ROOT / 'nikki-rs/files/ucode'
UCODE = os.environ.get('NIKKI_UCODE', 'ucode')


def archive(member, payload):
    result = io.BytesIO()
    with tarfile.open(fileobj=result, mode='w:gz') as tar:
        entry = tarfile.TarInfo(member)
        entry.size = len(payload)
        tar.addfile(entry, io.BytesIO(payload))
    return result.getvalue()


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        route = self.path.split('?', 1)[0]
        self.server.hits.append((route, self.headers.get('If-None-Match')))
        callback = self.server.callbacks.get(route)
        if callback:
            callback()
        if route in self.server.redirects:
            self.send_response(302)
            self.send_header('Location', self.server.redirects[route])
            self.send_header('Content-Length', '0')
            self.end_headers()
            return
        status, payload, etag = self.server.routes.get(route, (404, b'not found', ''))
        if status == 200 and etag and self.headers.get('If-None-Match') == etag:
            self.send_response(304)
            self.send_header('ETag', etag)
            self.end_headers()
            return
        self.send_response(status)
        self.send_header('Content-Type', 'application/octet-stream')
        self.send_header('Content-Length', str(len(payload)))
        if etag:
            self.send_header('ETag', etag)
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, *_):
        pass


@unittest.skipUnless(shutil.which(UCODE) and shutil.which('yq'), 'host ucode and mikefarah yq required')
class GeodataManagerTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name) / 'nikki-rs'
        self.run = self.home / 'run'
        self.run.mkdir(parents=True)
        self.profile = self.run / 'config.yaml'
        self.data = self.home / 'geodata'
        self.work = self.home / 'tmp'
        self.log = self.home / 'app.log'
        self.profile.write_text('{}')
        self.log.touch()
        self.env = os.environ.copy()
        self.env.update(NIKKI_HOME_DIR=str(self.home), NIKKI_UCODE_DIR=str(UCODE_DIR),
                        NIKKI_UCODE=UCODE, NIKKI_TMP_DIR=str(self.work),
                        NIKKI_APP_LOG=str(self.log), NIKKI_GEODATA_MODE='auto',
                        NIKKI_GEODATA_CHECK_INTERVAL='86400', NIKKI_GEODATA_TIMEOUT='2')
        self.server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        self.server.routes = {}
        self.server.hits = []
        self.server.callbacks = {}
        self.server.redirects = {}
        self.thread = threading.Thread(target=lambda: self.server.serve_forever(poll_interval=.01), daemon=True)
        self.thread.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.thread.join)
        self.addCleanup(self.server.shutdown)

    def route(self, path, payload, etag='v1', status=200):
        self.server.routes[path] = (status, payload, etag)
        return 'http://127.0.0.1:%s%s' % (self.server.server_port, path)

    def configure(self, cfg):
        self.profile.write_text(json.dumps(cfg))

    def ensure(self, action='ensure', ok=True):
        proc = subprocess.run(['sh', str(SCRIPT), action], env=self.env,
                              capture_output=True, text=True, timeout=30)
        if ok:
            self.assertEqual(proc.returncode, 0, proc.stderr)
        else:
            self.assertNotEqual(proc.returncode, 0, proc.stderr)
        self.assertFalse(list(self.work.glob('geodata.*')) if self.work.exists() else [])
        self.assertFalse(list(self.data.rglob('*.part.*')) if self.data.exists() else [])
        return proc

    def config(self):
        proc = subprocess.run(['yq', '-o=json', '.', str(self.profile)], check=True,
                              capture_output=True, text=True)
        return json.loads(proc.stdout)

    def selected(self, key='mmdb'):
        path = self.config()[key]
        p = Path(path)
        return p if p.is_absolute() else self.run / p

    def expire(self, path=None):
        db = path or self.selected()
        record = Path(str(db) + '.json')
        meta = json.loads(record.read_text())
        meta['checked'] = 0
        record.write_text(json.dumps(meta))

    def remote(self, url, path='Country.mmdb'):
        self.configure({'mmdb': path, 'mmdb-download-url': url})

    def test_unused_resources_do_not_download(self):
        self.configure({'rules': ['MATCH,DIRECT'], 'proxies': [{'name': 'GEOIP,CN', 'password': 'private'}]})
        self.ensure()
        self.assertEqual(self.server.hits, [])
        self.assertFalse(self.data.exists())

    def test_plain_download_and_recent_cache(self):
        payload = make_mmdb()
        url = self.route('/country.mmdb', payload)
        self.remote(url)
        self.ensure()
        db = self.selected()
        self.assertEqual(db.read_bytes(), payload)
        self.assertNotIn('mmdb-download-url', self.config())
        before = db.stat().st_mtime_ns
        self.ensure()
        self.assertEqual(db.stat().st_mtime_ns, before)
        self.assertEqual(self.server.hits, [('/country.mmdb', None)])

    def test_same_etag_is_never_reused_across_sources(self):
        first = make_mmdb()
        second = make_mmdb('GeoLite2-City')
        one = self.route('/one.mmdb', first, 'identical-etag')
        two = self.route('/two.mmdb', second, 'identical-etag')
        self.remote(one)
        self.ensure()
        old_db = self.selected()
        self.remote(two)
        self.ensure()
        self.assertNotEqual(old_db, self.selected())
        self.assertEqual(self.selected().read_bytes(), second)
        self.assertEqual(old_db.read_bytes(), first)
        self.assertEqual(self.server.hits[-1], ('/two.mmdb', None))
        self.remote(one)
        self.ensure()
        self.assertEqual(self.selected(), old_db)
        self.assertEqual(len(self.server.hits), 2)

    def test_update_and_force_ignore_etag(self):
        one = make_mmdb()
        two = make_mmdb('GeoLite2-City')
        url = self.route('/country.mmdb', one, 'same')
        self.remote(url)
        self.ensure()
        self.route('/country.mmdb', two, 'same')
        self.ensure('update')
        self.assertEqual(self.server.hits[-1][1], None)
        self.assertEqual(self.selected().read_bytes(), two)
        self.remote(url + '?force=true')
        self.ensure()
        self.assertEqual(self.server.hits[-1][1], None)

    def test_conditional_304_preserves_mtime(self):
        url = self.route('/country.mmdb', make_mmdb(), '"etag"')
        self.remote(url)
        self.ensure()
        before = self.selected().stat().st_mtime_ns
        self.expire()
        self.ensure()
        self.assertEqual(self.selected().stat().st_mtime_ns, before)
        self.assertEqual(self.server.hits[-1], ('/country.mmdb', '"etag"'))

    def test_invalid_refresh_keeps_only_matching_validated_cache(self):
        good = make_mmdb()
        url = self.route('/country.mmdb', good)
        self.remote(url)
        self.ensure()
        cached = self.selected()
        self.route('/country.mmdb', b'<html>access denied</html>')
        self.ensure('update')
        self.assertEqual(cached.read_bytes(), good)
        self.assertIn('keeping the validated cache for this source', self.log.read_text())
        self.remote(self.route('/other.mmdb', b'<html>bad source</html>'))
        self.ensure(ok=False)
        self.assertEqual(cached.read_bytes(), good)

    def test_missing_or_corrupt_cache_does_not_fall_back(self):
        url = self.route('/country.mmdb', make_mmdb())
        self.remote(url)
        self.ensure()
        self.selected().write_bytes(b'garbage MaxMind.com')
        self.route('/country.mmdb', b'broken database')
        self.ensure('update', ok=False)

    def test_download_failure_preserves_old_source(self):
        url = self.route('/country.mmdb', make_mmdb())
        self.remote(url)
        self.ensure()
        good = self.selected().read_bytes()
        self.route('/country.mmdb', b'unavailable', status=500)
        self.ensure('update')
        self.assertEqual(self.selected().read_bytes(), good)
        self.remote(self.route('/new.mmdb', b'unavailable', status=500))
        self.ensure(ok=False)

    def test_user_files_are_not_overwritten(self):
        user = self.home / 'my database.mmdb'
        original = make_mmdb('GeoLite2-City')
        user.write_bytes(original)
        url = self.route('/country.mmdb', make_mmdb())
        self.remote(url, str(user))
        self.ensure()
        self.assertNotEqual(self.selected(), user)
        self.assertEqual(user.read_bytes(), original)

    def test_local_only_validates_without_network(self):
        user = self.run / 'local.mmdb'
        payload = make_mmdb()
        self.env['NIKKI_GEODATA_MODE'] = 'local'
        self.remote(self.route('/country.mmdb', payload), 'local.mmdb')
        self.ensure(ok=False)
        user.write_bytes(payload)
        self.ensure()
        self.assertEqual(self.selected(), user)
        self.assertEqual(self.server.hits, [])
        self.assertFalse(self.data.exists())

    def test_custom_path_without_url_is_local_only(self):
        user = self.run / 'custom.mmdb'
        user.write_bytes(make_mmdb())
        self.configure({'mmdb': 'custom.mmdb'})
        self.ensure()
        self.assertEqual(self.selected(), user)
        self.assertEqual(self.server.hits, [])

    def test_core_mode_leaves_configuration_untouched(self):
        self.env['NIKKI_GEODATA_MODE'] = 'core'
        self.remote('https://example.invalid/db?token=secret')
        before = self.profile.read_bytes()
        self.ensure()
        self.assertEqual(self.profile.read_bytes(), before)
        self.assertEqual(self.server.hits, [])

    def test_native_asn_and_geosite_types_are_distinct(self):
        asn = make_mmdb('GeoLite2-ASN')
        geo = make_geosite()
        self.configure({'asn-mmdb-download-url': self.route('/asn.mmdb', asn),
                        'geosite-download-url': self.route('/geosite.dat', geo)})
        self.ensure()
        self.assertEqual(self.selected('asn-mmdb').read_bytes(), asn)
        self.assertEqual(self.selected('geosite').read_bytes(), geo)
        self.remote(self.route('/wrong.mmdb', asn))
        self.ensure(ok=False)

    def test_infer_geoip_from_logical_rules_and_dns_fallback(self):
        url = self.route('/country.mmdb', make_mmdb())
        self.env['NIKKI_DEFAULT_MMDB_URL'] = url
        for cfg in [{'rules': ['AND,((GEOIP,CN),(DOMAIN,example.org)),DIRECT']},
                    {'dns': {'enable': True, 'fallback': ['1.1.1.1']}}]:
            self.configure(cfg)
            self.ensure()
            self.assertEqual(self.selected().read_bytes(), make_mmdb())
        self.assertEqual(len(self.server.hits), 1)

    def test_infer_geosite_dns_but_not_mrs_rule_set(self):
        url = self.route('/geosite.dat', make_geosite())
        self.env['NIKKI_DEFAULT_GEOSITE_URL'] = url
        self.configure({'dns': {'enable': True, 'nameserver-policy': {'geosite:cn': ['223.5.5.5']}}})
        self.ensure()
        self.assertEqual(self.selected('geosite').read_bytes(), make_geosite())
        self.configure({'rules': ['RULE-SET,geosite-cn,DIRECT'],
                        'rule-providers': {'geosite-cn': {'type': 'file', 'format': 'mrs'}}})
        self.ensure()
        self.assertEqual(len(self.server.hits), 1)

    def test_gzip_and_tar_payloads(self):
        good = make_mmdb()
        for name, body in [('country.mmdb.gz', gzip.compress(good)),
                           ('country.tar.gz', archive('GeoLite2-Country/db.mmdb', good))]:
            self.remote(self.route('/' + name, body))
            self.ensure()
            self.assertEqual(self.selected().read_bytes(), good)

    def test_ambiguous_or_traversing_archives_are_rejected(self):
        for member in ['../outside.mmdb', '/absolute.mmdb']:
            self.remote(self.route('/' + member.replace('/', '_'), archive(member, make_mmdb())))
            self.ensure(ok=False)
        self.assertFalse((self.home / 'outside.mmdb').exists())

    def test_path_traversal_and_symlink_are_rejected(self):
        url = self.route('/country.mmdb', make_mmdb())
        self.remote(url, '../outside.mmdb')
        self.ensure(ok=False)
        target = self.run / 'link.mmdb'
        outside = self.home / 'outside.mmdb'
        outside.write_bytes(make_mmdb())
        target.symlink_to(outside)
        self.remote(url, 'link.mmdb')
        self.ensure(ok=False)
        self.assertEqual(outside.read_bytes(), make_mmdb())

    def test_cache_parent_symlink_is_rejected(self):
        outside = self.home / 'outside'
        outside.mkdir()
        self.data.symlink_to(outside, target_is_directory=True)
        self.remote(self.route('/country.mmdb', make_mmdb()))
        self.ensure(ok=False)
        self.assertEqual(list(outside.iterdir()), [])

    def test_symlinked_tmp_parent_is_resolved(self):
        # OpenWrt exposes /var as a symlink to /tmp; the runtime root must work
        # through that platform alias instead of failing the component check.
        alias = self.home / 'var'
        alias.symlink_to(self.home, target_is_directory=True)
        self.env['NIKKI_TMP_DIR'] = str(alias / 'tmp')
        self.remote(self.route('/country.mmdb', make_mmdb()))
        self.ensure()
        self.assertEqual(self.selected().read_bytes(), make_mmdb())

    def test_symlinked_work_directory_is_rejected(self):
        target = self.home / 'real-tmp'
        target.mkdir()
        link = self.home / 'tmp-link'
        link.symlink_to(target, target_is_directory=True)
        self.env['NIKKI_TMP_DIR'] = str(link)
        self.remote(self.route('/country.mmdb', make_mmdb()))
        self.ensure(ok=False)
        self.assertEqual(self.server.hits, [])

    def test_empty_lock_is_not_stolen(self):
        self.work.mkdir()
        lock = self.work / 'geodata.lock'
        lock.mkdir()
        self.remote(self.route('/country.mmdb', make_mmdb()))
        proc = subprocess.run(['sh', str(SCRIPT), 'ensure'], env=self.env,
                              capture_output=True, text=True, timeout=30)
        self.assertEqual(proc.returncode, 75, proc.stderr)
        self.assertTrue(lock.is_dir())
        self.assertEqual(self.server.hits, [])

    def test_local_cache_edits_do_not_reuse_remote_etag(self):
        good = make_mmdb()
        self.remote(self.route('/country.mmdb', good))
        self.ensure()
        self.selected().write_bytes(make_mmdb('GeoLite2-City'))
        self.expire()
        self.ensure()
        self.assertEqual(self.server.hits[-1][1], None)
        self.assertEqual(self.selected().read_bytes(), good)

    def test_configuration_change_during_download_is_preserved(self):
        url = self.route('/country.mmdb', make_mmdb())
        self.remote(url)
        changed = {'rules': ['MATCH,DIRECT']}
        self.server.callbacks['/country.mmdb'] = lambda: self.configure(changed)
        self.ensure(ok=False)
        self.assertEqual(self.config(), changed)

    def test_oversized_download_is_rejected(self):
        self.env['NIKKI_GEODATA_MAX_BYTES'] = '512'
        self.remote(self.route('/country.mmdb', b'x' * 1024))
        self.ensure(ok=False)
        self.assertNotIn('published', self.log.read_text())

    def test_plan_is_offline_and_hides_urls(self):
        self.configure({'mmdb-download-url': 'https://example.invalid/db/token-secret',
                        'proxies': [{'password': 'node-secret'}]})
        before = self.profile.read_bytes()
        proc = self.ensure('plan')
        self.assertNotIn('token-secret', proc.stdout + proc.stderr)
        self.assertNotIn('node-secret', proc.stdout + proc.stderr)
        self.assertEqual(self.profile.read_bytes(), before)
        self.assertEqual(self.server.hits, [])
        self.assertFalse(self.data.exists())


    def test_changed_redirect_cannot_reuse_old_destination_etag(self):
        one = make_mmdb()
        two = make_mmdb('GeoLite2-City')
        origin = self.route('/origin', b'')
        self.route('/first.mmdb', one, 'same-etag')
        self.route('/second.mmdb', two, 'same-etag')
        self.server.redirects['/origin'] = '/first.mmdb'
        self.remote(origin)
        self.ensure()
        self.server.redirects['/origin'] = '/second.mmdb'
        self.expire()
        self.ensure()
        self.assertEqual(self.selected().read_bytes(), two)
        self.assertEqual(self.server.hits[-1], ('/second.mmdb', None))

    def test_force_query_and_fragment_do_not_split_source_cache(self):
        url = self.route('/country.mmdb', make_mmdb())
        self.remote(url)
        self.ensure()
        before = self.selected()
        self.remote(url + '?force=true#ignored')
        self.ensure()
        self.assertEqual(self.selected(), before)
        self.assertEqual(self.server.hits[-1], ('/country.mmdb', None))


    def test_source_profile_argument_cannot_be_overwritten(self):
        source = self.home / 'profiles' / 'source.yaml'
        source.parent.mkdir()
        content = json.dumps({'mmdb-download-url': self.route('/country.mmdb', make_mmdb())})
        source.write_text(content)
        proc = subprocess.run(['sh', str(SCRIPT), 'ensure', str(source)], env=self.env,
                              capture_output=True, text=True, timeout=30)
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(source.read_text(), content)
        self.assertEqual(self.server.hits, [])
        self.assertFalse(self.data.exists())

    def test_validator_change_invalidates_cached_proof(self):
        self.remote(self.route('/country.mmdb', make_mmdb()))
        self.ensure()
        cached = self.selected()
        record = Path(str(cached) + '.json')
        meta = json.loads(record.read_text())
        meta['validator_sha256'] = 'obsolete-validator'
        record.write_text(json.dumps(meta))
        alternate = self.home / 'alternate-ucode'
        alternate.mkdir()
        shutil.copy2(UCODE_DIR / 'geodata-plan.uc', alternate / 'geodata-plan.uc')
        (alternate / 'geodata-validate.uc').write_text("'use strict'; exit(1);\n")
        self.env['NIKKI_UCODE_DIR'] = str(alternate)
        self.ensure(ok=False)
        self.assertEqual(cached.read_bytes(), make_mmdb())


class GeodataPackagingTest(unittest.TestCase):
    def test_shell_syntax_and_package_hooks(self):
        for path in [SCRIPT, ROOT / 'nikki-rs/files/nikki-rs.init', ROOT / 'nikki-rs/files/scripts/override-manager.sh']:
            subprocess.run(['sh', '-n', str(path)], check=True)
        makefile = (ROOT / 'nikki-rs/Makefile').read_text()
        for name in ['geodata-manager.sh', 'geodata-plan.uc', 'geodata-validate.uc', '+ucode-mod-fs']:
            self.assertIn(name, makefile)
        self.assertIn('/etc/nikki-rs/geodata/', (ROOT / 'nikki-rs/files/nikki-rs.upgrade').read_text())
        init = (ROOT / 'nikki-rs/files/nikki-rs.init').read_text()
        self.assertIn('geodata-manager.sh" ensure "$RUN_PROFILE_PATH"', init)
        self.assertIn('geodata-manager.sh" update "$RUN_PROFILE_PATH"', init)


if __name__ == '__main__':
    unittest.main()
