#!/usr/bin/env python3
"""Tests for nikki-rs/files/ucode/geodata-validate.uc (read-only geodata validator).

Run with a host ucode interpreter:

    NIKKI_UCODE=/path/to/ucode python3 tests/test_geodata_validation.py -v

The fixture builders make_mmdb() and make_geosite() are imported by
tests/test_geodata_manager.py; importing this module never touches the network
or any router.  When no interpreter can be found (checked with
shutil.which(os.environ.get("NIKKI_UCODE", "ucode"))) the execution tests are
skipped with an explicit reason instead of failing.

All fixtures are deterministic, compact binary databases built from scratch:
make_mmdb() emits a complete MMDB container (search tree, zero data separator
with real node records, MaxMind data section, 0xAB 0xCD 0xEF "MaxMind.com"
delimiter and a full metadata map) and make_geosite() a protobuf GeoSiteList
with country tags, Domain entries and attribute messages.  Negative cases
truncate, re-type or corrupt those exact structures, never random bytes.
"""

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
VALIDATOR = ROOT / 'nikki-rs' / 'files' / 'ucode' / 'geodata-validate.uc'
UCODE = os.environ.get('NIKKI_UCODE', 'ucode')
UCODE_BIN = shutil.which(UCODE)

MMDB_MARKER = b'\xab\xcd\xefMaxMind.com'


# ---------------------------------------------------------------------------
# protobuf GeoSiteList fixture builders
# ---------------------------------------------------------------------------

def _pb_varint(value):
    out = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        out.append(byte | (0x80 if value else 0))
        if not value:
            return bytes(out)


def _pb_tag(field, wire):
    return _pb_varint((field << 3) | wire)


def _pb_varint_field(field, value):
    return _pb_tag(field, 0) + _pb_varint(value)


def _pb_len_field(field, payload):
    return _pb_tag(field, 2) + _pb_varint(len(payload)) + payload


def _pb_str_field(field, text):
    return _pb_len_field(field, text.encode('ascii'))


def _geosite_domain(dtype, value, attributes=()):
    out = _pb_varint_field(1, dtype) + _pb_str_field(2, value)
    for key in attributes:
        out += _pb_len_field(3, _pb_str_field(1, key))
    return out


def _geosite_site(tag, domains):
    out = _pb_str_field(1, tag)
    for domain in domains:
        if isinstance(domain, tuple):
            domain = _geosite_domain(*domain)
        out += _pb_len_field(2, domain)
    return out


_DEFAULT_SITES = (
    ('CN', (
        _geosite_domain(2, 'example.cn'),
        _geosite_domain(0, 'plain.example.cn', ('cn',)),
        _geosite_domain(3, 'full.example.cn'),
    )),
    ('PRIVATE', (_geosite_domain(3, 'router.local'),)),
    ('GEOLOCATION-!CN', (_geosite_domain(1, r'(^|\.)example\.net$'),)),
    ('CATEGORY-ADS-ALL', (_geosite_domain(2, 'ads.example.com'),)),
)


def make_geosite(sites=None):
    """Deterministic, structurally valid protobuf GeoSiteList bytes."""
    if sites is None:
        sites = _DEFAULT_SITES
    out = bytearray()
    for site in sites:
        if isinstance(site, tuple):
            site = _geosite_site(site[0], site[1])
        out += _pb_len_field(1, site)
    return bytes(out)


# ---------------------------------------------------------------------------
# MaxMind DB fixture builders
# ---------------------------------------------------------------------------

def _mmdb_control(type_id, size):
    if size < 29:
        return bytes([(type_id << 5) | size])
    if size < 285:
        return bytes([(type_id << 5) | 29, size - 29])
    if size < 65820:
        return bytes([(type_id << 5) | 30]) + (size - 285).to_bytes(2, 'big')
    return bytes([(type_id << 5) | 31]) + (size - 65821).to_bytes(3, 'big')


def _mmdb_extended(type_id, size):
    return _mmdb_control(0, size) + bytes([type_id - 7])


def _mmdb_encode(value):
    if isinstance(value, dict):
        out = bytearray(_mmdb_control(7, len(value)))
        for key, item in value.items():
            out += _mmdb_encode(key)
            out += _mmdb_encode(item)
        return bytes(out)
    if isinstance(value, (list, tuple)):
        out = bytearray(_mmdb_extended(11, len(value)))
        for item in value:
            out += _mmdb_encode(item)
        return bytes(out)
    if isinstance(value, str):
        raw = value.encode('ascii')
        return _mmdb_control(2, len(raw)) + raw
    if isinstance(value, int):
        if 0 <= value <= 0xFFFF:
            return bytes([(5 << 5) | 2]) + value.to_bytes(2, 'big')
        if 0 <= value <= 0xFFFFFFFF:
            return bytes([(6 << 5) | 4]) + value.to_bytes(4, 'big')
        if 0 <= value <= 0xFFFFFFFFFFFFFFFF:
            return _mmdb_extended(9, 8) + value.to_bytes(8, 'big')
    raise TypeError('unsupported fixture value: %r' % (value,))


def _mmdb_data(database_type):
    if 'ASN' in database_type.upper():
        return _mmdb_encode({
            'autonomous_system_number': 64500,
            'autonomous_system_organization': 'Fixture Net',
        })
    return _mmdb_encode({
        'country': {'iso_code': 'DE', 'names': {'en': 'Germany'}},
        'registered_country': {'iso_code': 'DE'},
    })


def _mmdb_tree(node_count, tree_nodes, record_size, data_len):
    # Node zero starts at offset zero. Leaf pointers include the 16-byte separator.
    bits = record_size if record_size in (24, 28, 32) else 24
    limit = (1 << bits) - 1
    tree = bytearray()
    for index in range(tree_nodes):
        if index + 1 < tree_nodes:
            left = right = index + 1
        else:
            left, right = node_count, node_count + 16
        left, right = min(left, limit), min(right, limit)
        if bits == 28:
            tree += (left & 0xffffff).to_bytes(3, 'big')
            tree += bytes([((left >> 24) << 4) | (right >> 24)])
            tree += (right & 0xffffff).to_bytes(3, 'big')
        else:
            tree += left.to_bytes(bits // 8, 'big')
            tree += right.to_bytes(bits // 8, 'big')
    return bytes(tree)


def make_mmdb(database_type='GeoLite2-Country', ip_version=4, record_size=24,
              node_count=16, build_epoch=1735689600, major=2,
              corrupt_separator=False, tree_nodes=None, include_marker=True,
              include_data=True, include_metadata=True):
    """Deterministic, structurally valid MaxMind DB bytes."""
    data = _mmdb_data(database_type) if include_data else b''
    if tree_nodes is None:
        tree_nodes = min(node_count, 64)
    tree = _mmdb_tree(node_count, tree_nodes, record_size, len(data))
    meta = _mmdb_encode({
        'binary_format_major_version': major,
        'binary_format_minor_version': 0,
        'build_epoch': build_epoch,
        'database_type': database_type,
        'description': {'en': 'nikki-rs geodata-validate fixture'},
        'ip_version': ip_version,
        'languages': ['en'],
        'node_count': node_count,
        'record_size': record_size,
    }) if include_metadata else b''
    separator = (b'\x01' if corrupt_separator else b'\x00') + b'\x00' * 15
    blob = tree + separator + data
    if include_marker:
        blob += MMDB_MARKER
    return blob + meta


# ---------------------------------------------------------------------------
# execution tests
# ---------------------------------------------------------------------------

@unittest.skipUnless(UCODE_BIN and VALIDATOR.is_file(),
                     'ucode interpreter %r or validator not available' % UCODE)
class GeodataValidationTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._dir = tempfile.TemporaryDirectory(prefix='geodata-validation-')
        cls.tmp = Path(cls._dir.name)

    @classmethod
    def tearDownClass(cls):
        cls._dir.cleanup()

    def run_validator(self, kind, payload, name='fixture.bin'):
        path = self.tmp / name
        path.write_bytes(payload)
        before = path.read_bytes()
        proc = subprocess.run(
            [UCODE_BIN, '-S', str(VALIDATOR), kind, str(path)],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            timeout=120, check=False)
        self.assertEqual(path.read_bytes(), before, 'validator modified its input')
        combined = (proc.stdout + proc.stderr).decode('utf-8', 'replace')
        self.assertNotIn(str(path), combined, 'validator echoed the input path')
        self.assertNotIn('Type error', combined, 'validator crashed')
        self.assertNotIn('Reference error', combined, 'validator crashed')
        return proc

    def assert_valid(self, proc, *needles):
        text = (proc.stdout + proc.stderr).decode('utf-8', 'replace')
        self.assertEqual(proc.returncode, 0, text)
        out = proc.stdout.decode('utf-8', 'replace')
        self.assertIn('validated', out)
        for needle in needles:
            self.assertIn(needle, out)

    def assert_invalid(self, proc, needle=None):
        text = (proc.stdout + proc.stderr).decode('utf-8', 'replace')
        self.assertNotEqual(proc.returncode, 0, 'validator accepted garbage: ' + text)
        self.assertIn(needle if needle else 'invalid', text)

    # -- MMDB acceptance ---------------------------------------------------

    def test_mmdb_country_valid(self):
        self.assert_valid(self.run_validator('mmdb', make_mmdb()),
                          'mmdb validated: GeoLite2-Country')

    def test_mmdb_city_valid(self):
        self.assert_valid(self.run_validator('mmdb', make_mmdb('GeoLite2-City')),
                          'GeoLite2-City')

    def test_mmdb_ipv6_valid(self):
        self.assert_valid(self.run_validator('mmdb', make_mmdb(ip_version=6)),
                          'ip_version 6')

    def test_mmdb_record_sizes_valid(self):
        for record_size in (24, 28, 32):
            with self.subTest(record_size=record_size):
                self.assert_valid(self.run_validator('mmdb', make_mmdb(record_size=record_size),
                                                     'record_size ' + str(record_size)))

    def test_mmdb_uint64_epoch_valid(self):
        self.assert_valid(self.run_validator('mmdb', make_mmdb(build_epoch=2 ** 40)))

    def test_asn_valid(self):
        self.assert_valid(self.run_validator('asn', make_mmdb('GeoLite2-ASN')),
                          'asn validated: GeoLite2-ASN')

    # -- MMDB rejection ----------------------------------------------------

    def test_country_rejected_in_asn_mode(self):
        self.assert_invalid(self.run_validator('asn', make_mmdb()))

    def test_asn_rejected_in_mmdb_mode(self):
        self.assert_invalid(self.run_validator('mmdb', make_mmdb('GeoLite2-ASN')))

    def test_html_rejected(self):
        html = b'<html><body>GeoLite2-Country database</body></html>' * 8
        for kind in ('mmdb', 'asn', 'geosite'):
            with self.subTest(kind=kind):
                self.assert_invalid(self.run_validator(kind, html))

    def test_plain_text_rejected(self):
        text = b'this is not a database, just plain text lines' * 8
        for kind in ('mmdb', 'asn', 'geosite'):
            with self.subTest(kind=kind):
                self.assert_invalid(self.run_validator(kind, text))

    def test_empty_rejected(self):
        for kind in ('mmdb', 'asn', 'geosite'):
            with self.subTest(kind=kind):
                self.assert_invalid(self.run_validator(kind, b''))

    def test_marker_only_garbage_rejected(self):
        payload = b'\x00\x00\x00\x02' + b'\x00' * 12 + MMDB_MARKER + b'\xff' * 64
        self.assert_invalid(self.run_validator('mmdb', payload))

    def test_bad_delimiter_rejected(self):
        blob = make_mmdb()
        self.assert_invalid(self.run_validator('mmdb', blob[:-len(MMDB_MARKER)] +
                                                b'\x00\x00\x00MaxMind.com'))

    def test_truncated_metadata_rejected(self):
        blob = make_mmdb()
        for cut in (1, 8, 24):
            with self.subTest(cut=cut):
                self.assert_invalid(self.run_validator('mmdb', blob[:-cut]))

    def test_truncated_container_rejected(self):
        blob = make_mmdb()
        self.assert_invalid(self.run_validator('mmdb', blob[:64]))
        self.assert_invalid(self.run_validator('mmdb', blob[:16]))

    def test_trailing_garbage_after_metadata_rejected(self):
        self.assert_invalid(self.run_validator('mmdb', make_mmdb() + b'\x00'))

    def test_bad_data_separator_rejected(self):
        self.assert_invalid(self.run_validator('mmdb', make_mmdb(corrupt_separator=True)))

    def test_bad_metadata_major_rejected(self):
        self.assert_invalid(self.run_validator('mmdb', make_mmdb(major=3)))

    def test_zero_node_count_rejected(self):
        self.assert_invalid(self.run_validator('mmdb', make_mmdb(node_count=0)))

    def test_oversized_tree_rejected(self):
        self.assert_invalid(self.run_validator('mmdb', make_mmdb(node_count=1 << 28)))

    def test_bad_record_size_rejected(self):
        self.assert_invalid(self.run_validator('mmdb', make_mmdb(record_size=20)))

    def test_bad_ip_version_rejected(self):
        self.assert_invalid(self.run_validator('mmdb', make_mmdb(ip_version=5)))

    def test_empty_data_section_rejected(self):
        self.assert_invalid(self.run_validator('mmdb', make_mmdb(include_data=False)))

    def test_deeply_nested_metadata_rejected(self):
        body = _mmdb_encode('x')
        for _ in range(48):
            body = _mmdb_extended(11, 1) + body
        header = b'\x00\x00\x00\x02' + b'\x00' * 12
        self.assert_invalid(self.run_validator('mmdb', header + MMDB_MARKER + body))

    # -- geosite acceptance ------------------------------------------------

    def test_geosite_valid(self):
        self.assert_valid(self.run_validator('geosite', make_geosite()),
                          'geosite validated: GeoSiteList', '4 entries', '6 domains')

    def test_geosite_minimal_valid(self):
        payload = make_geosite(sites=[('CN', [(2, 'example.cn')])])
        self.assert_valid(self.run_validator('geosite', payload),
                          '1 entries', '1 domains')

    def test_geosite_unknown_bounded_fields_valid(self):
        domain = _pb_varint_field(1, 2) + _pb_str_field(2, 'example.cn')
        domain += _pb_varint_field(7, 12345)
        domain += _pb_len_field(9, b'\x01\x02\x03')
        site = _pb_str_field(1, 'CN') + _pb_len_field(2, domain)
        site += _pb_varint_field(5, 77)
        payload = _pb_len_field(1, site)
        self.assert_valid(self.run_validator('geosite', payload))

    # -- geosite rejection -------------------------------------------------

    def test_geosite_truncated_rejected(self):
        blob = make_geosite()
        for cut in (1, 3, 12):
            with self.subTest(cut=cut):
                self.assert_invalid(self.run_validator('geosite', blob[:-cut]))

    def test_geosite_truncated_varint_rejected(self):
        self.assert_invalid(self.run_validator('geosite', b'\x0a\x80'))

    def test_geosite_mmdb_rejected(self):
        self.assert_invalid(self.run_validator('geosite', make_mmdb()))

    def test_mmdb_geosite_rejected(self):
        self.assert_invalid(self.run_validator('mmdb', make_geosite()))

    def test_geosite_bad_tag_rejected(self):
        for tag in ('C N', 'GEO\n', '', 'X' * 65):
            with self.subTest(tag=tag):
                payload = make_geosite(sites=[(tag, [(2, 'example.cn')])])
                self.assert_invalid(self.run_validator('geosite', payload))

    def test_geosite_missing_tag_rejected(self):
        domain = _pb_varint_field(1, 2) + _pb_str_field(2, 'example.cn')
        payload = _pb_len_field(1, _pb_len_field(2, domain))
        self.assert_invalid(self.run_validator('geosite', payload))

    def test_geosite_missing_domain_rejected(self):
        payload = _pb_len_field(1, _pb_str_field(1, 'CN'))
        self.assert_invalid(self.run_validator('geosite', payload))

    def test_geosite_bad_domain_type_rejected(self):
        payload = make_geosite(sites=[('CN', [(9, 'example.cn')])])
        self.assert_invalid(self.run_validator('geosite', payload))

    def test_geosite_missing_domain_value_rejected(self):
        domain = _pb_varint_field(1, 2)
        payload = _pb_len_field(1, _geosite_site('CN', [domain]))
        self.assert_invalid(self.run_validator('geosite', payload))

    # -- CLI surface --------------------------------------------------------

    def test_unknown_kind_rejected(self):
        proc = self.run_validator('mp4', make_mmdb())
        self.assert_invalid(proc, 'unsupported kind')

    def test_missing_argument_rejected(self):
        for args in ([], ['mmdb']):
            proc = subprocess.run([UCODE_BIN, '-S', str(VALIDATOR)] + args,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                  timeout=120, check=False)
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn('usage', (proc.stdout + proc.stderr).decode('utf-8', 'replace'))

    def test_missing_file_rejected(self):
        path = self.tmp / 'does-not-exist.mmdb'
        proc = subprocess.run([UCODE_BIN, '-S', str(VALIDATOR), 'mmdb', str(path)],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              timeout=120, check=False)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn('cannot read', (proc.stdout + proc.stderr).decode('utf-8', 'replace'))
        self.assertNotIn(str(path), (proc.stdout + proc.stderr).decode('utf-8', 'replace'))


    def test_metadata_backpointer_valid(self):
        blob = make_mmdb()
        start = blob.rindex(MMDB_MARKER) + len(MMDB_MARKER)
        meta = blob[start:]
        encoded = _mmdb_encode('en')
        first, last = meta.find(encoded), meta.rfind(encoded)
        self.assertGreater(last, first)
        self.assertLess(first, 2048)
        pointer = bytes([0x20 | (first >> 8), first & 0xff])
        patched = meta[:last] + pointer + meta[last + len(encoded):]
        self.assert_valid(self.run_validator('mmdb', blob[:start] + patched))

    def test_marker_text_inside_description_is_not_a_delimiter(self):
        blob = make_mmdb()
        original = _mmdb_encode('nikki-rs geodata-validate fixture')
        replacement = _mmdb_encode('A database from MaxMind.com')
        self.assert_valid(self.run_validator('mmdb', blob.replace(original, replacement)))

    def test_optional_metadata_fields_can_be_omitted(self):
        blob = make_mmdb()
        start = blob.rindex(MMDB_MARKER) + len(MMDB_MARKER)
        meta = _mmdb_encode({
            'binary_format_major_version': 2, 'binary_format_minor_version': 0,
            'build_epoch': 1735689600, 'database_type': 'GeoLite2-Country',
            'ip_version': 4, 'node_count': 16, 'record_size': 24,
        })
        self.assert_valid(self.run_validator('mmdb', blob[:start] + meta))

    def test_zero_length_uint64_epoch_is_valid(self):
        blob = make_mmdb()
        start = blob.rindex(MMDB_MARKER) + len(MMDB_MARKER)
        meta = blob[start:].replace(_mmdb_encode(1735689600), _mmdb_extended(9, 0))
        self.assert_valid(self.run_validator('mmdb', blob[:start] + meta))

    def test_duplicate_metadata_keys_are_rejected(self):
        blob = make_mmdb()
        start = blob.rindex(MMDB_MARKER) + len(MMDB_MARKER)
        repeated = _mmdb_encode('record_size') + _mmdb_encode(24)
        proc = self.run_validator('mmdb', blob[:start] + _mmdb_control(7, 2) + repeated * 2)
        self.assert_invalid(proc)
        self.assertIn(b'duplicate MMDB map key', proc.stderr)


class FixtureBuilderTest(unittest.TestCase):
    def test_make_mmdb_is_deterministic_and_structured(self):
        blob = make_mmdb()
        self.assertIsInstance(blob, bytes)
        self.assertEqual(blob, make_mmdb())
        self.assertEqual(blob[:6], b'\x00\x00\x01' * 2)
        self.assertEqual(blob[16 * 6:16 * 6 + 16], b'\x00' * 16)
        self.assertEqual(blob.count(MMDB_MARKER), 1)
        self.assertGreater(blob.rindex(MMDB_MARKER), 16 + 16 * 6)
        self.assertGreater(len(blob), 200)

    def test_make_mmdb_variants_differ(self):
        self.assertNotEqual(make_mmdb(), make_mmdb('GeoLite2-City'))
        self.assertNotEqual(make_mmdb(), make_mmdb(record_size=32))
        self.assertNotEqual(make_mmdb(), make_mmdb(node_count=24))

    def test_make_geosite_is_deterministic_and_structured(self):
        blob = make_geosite()
        self.assertIsInstance(blob, bytes)
        self.assertEqual(blob, make_geosite())
        self.assertTrue(blob.startswith(b'\x0a'))
        self.assertIn(b'CN', blob)
        self.assertIn(b'GEOLOCATION-!CN', blob)
        self.assertIn(b'ads.example.com', blob)
        self.assertGreater(len(blob), 60)


if __name__ == '__main__':
    unittest.main()
