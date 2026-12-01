#!/usr/bin/ucode
'use strict';
// geodata-validate.uc - read-only structure validator for nikki-rs geodata files.
//
// Usage: ucode -S geodata-validate.uc mmdb|asn|geosite FILE
//
// mmdb/asn: MaxMind DB starts at search-tree node zero, not a magic header.
// Check the 16-byte zero separator after the tree, the exact metadata marker, and the
// metadata map that follows it decoded with bounded sizes, nesting depth and
// item count. Required metadata fields are validated: database_type,
// binary_format_major_version == 2, binary_format_minor_version, build_epoch,
// languages array, description map, ip_version 4 or 6, record_size 24/28/32 and
// a positive node_count. The derived search tree size must stay inside the file
// bounds and must leave a non-empty data section in front of the metadata.
// Mode mmdb only accepts country/city databases, mode asn only ASN databases.
//
// geosite: v2ray/sing-box protobuf GeoSiteList. Bounded varints (<= 10 bytes,
// <= 64 bit), nesting depth and length limits; every GeoSite needs a non-empty
// printable tag (country_code) and at least one Domain, every Domain a type
// enum in 0..3 and a printable value; attributes and unknown fields are skipped
// within their message bounds. The whole file must be consumed exactly.
//
// Read-only: opens the file for reading only, no network, no writes, no module
// besides fs, never echoes file contents or the inspected path. Prints one
// validated line on stdout and exits 0; failures go to stderr with a non-zero
// status.

import { readfile } from 'fs';

const MAX_FILE_BYTES = 268435456;
const MAX_META_BYTES = 131072;
const MAX_DEPTH = 32;
const MAX_ITEMS = 4096;
const MAX_TAG_BYTES = 64;
const MAX_DOMAIN_BYTES = 1024;
const MAX_GEOSITE_ENTRIES = 65536;
const DATA_SEPARATOR_BYTES = 16;

function fail(msg) {
    warn('invalid: ' + msg + '\n');
    exit(1);
}

function be(data, pos, len) {
    let value = 0;

    for (let i = 0; i < len; i++)
        value = value * 256 + ord(data, pos + i);

    return value;
}

function is_printable(data, pos, len) {
    const value = substr(data, pos, len);
    // Run byte classification in C instead of one VM invocation per byte.
    return index(value, '\x00') < 0 && match(value, /[^!-~]/) == null;
}

function is_text(data, pos, len) {
    for (let i = 0; i < len; i++) {
        const c = ord(data, pos + i);

        if (c < 0x20 || c > 0x7e)
            return false;
    }

    return true;
}

// ---------------------------------------------------------------------------
// MaxMind DB
// ---------------------------------------------------------------------------

function mmdb_size(data, pos, end, ctrl) {
    const size = ctrl & 0x1f;

    if (size < 29)
        return [size, pos];

    if (size == 29) {
        if (pos >= end)
            fail('truncated MMDB size');

        return [29 + ord(data, pos), pos + 1];
    }

    if (size == 30) {
        if (pos + 2 > end)
            fail('truncated MMDB size');

        return [285 + be(data, pos, 2), pos + 2];
    }

    if (pos + 3 > end)
        fail('truncated MMDB size');

    return [65821 + be(data, pos, 3), pos + 3];
}

function mmdb_value(data, pos, end, depth, base, allow_pointer) {
    if (depth > MAX_DEPTH)
        fail('MMDB metadata nesting too deep');

    if (pos >= end)
        fail('truncated MMDB metadata');

    const ctrl = ord(data, pos);

    pos += 1;

    let vtype = (ctrl >> 5) & 0x07;

    if (vtype == 0) {
        if (pos >= end)
            fail('truncated MMDB extended type');

        vtype = 7 + ord(data, pos);
        pos += 1;

        if (vtype > 15)
            fail('invalid MMDB extended type');
    }

    if (vtype == 1) {
        if (!allow_pointer)
            fail('unexpected MMDB metadata pointer');

        const psize = (ctrl & 0x1f) >> 3;
        const high = ctrl & 0x07;
        const width = psize + 1;
        let offset;

        if (pos + width > end)
            fail('truncated MMDB pointer');

        if (psize == 0)
            offset = high * 256 + ord(data, pos);
        else if (psize == 1)
            offset = high * 65536 + be(data, pos, 2) + 2048;
        else if (psize == 2)
            offset = high * 16777216 + be(data, pos, 3) + 526336;
        else
            offset = be(data, pos, 4);

        pos += width;

        if (base + offset >= end)
            fail('MMDB metadata pointer out of bounds');

        const target = mmdb_value(data, base + offset, end, depth + 1, base, allow_pointer);

        return [target[0], pos];
    }

    if (vtype == 7) {
        const sz = mmdb_size(data, pos, end, ctrl);

        pos = sz[1];

        if (sz[0] > MAX_ITEMS)
            fail('MMDB metadata map too large');

        const obj = {};

        for (let i = 0; i < sz[0]; i++) {
            const key = mmdb_value(data, pos, end, depth + 1, base, allow_pointer);

            pos = key[1];

            if (type(key[0]) != 'string' || length(key[0]) < 1 || length(key[0]) > MAX_TAG_BYTES)
                fail('invalid MMDB metadata map key');

            const value = mmdb_value(data, pos, end, depth + 1, base, allow_pointer);

            pos = value[1];
            if (index(keys(obj), key[0]) >= 0) fail('duplicate MMDB map key');
            obj[key[0]] = value[0];
        }

        return [obj, pos];
    }

    if (vtype == 11) {
        const sz = mmdb_size(data, pos, end, ctrl);

        pos = sz[1];

        if (sz[0] > MAX_ITEMS)
            fail('MMDB metadata array too large');

        const arr = [];

        for (let i = 0; i < sz[0]; i++) {
            const value = mmdb_value(data, pos, end, depth + 1, base, allow_pointer);

            pos = value[1];
            push(arr, value[0]);
        }

        return [arr, pos];
    }

    if (vtype == 14) {
        if ((ctrl & 0x1f) > 1)
            fail('invalid MMDB boolean');

        return [(ctrl & 0x1f) == 1, pos];
    }

    if (vtype == 2 || vtype == 4) {
        const sz = mmdb_size(data, pos, end, ctrl);

        pos = sz[1];

        if (pos + sz[0] > end)
            fail('MMDB metadata value exceeds section');

        if (vtype == 2)
            return [substr(data, pos, sz[0]), pos + sz[0]];

        return [null, pos + sz[0]];
    }

    const raw = ctrl & 0x1f;
    let width;

    if (vtype == 5) {
        width = raw;
        if (width > 2) fail('invalid MMDB uint16 width');
    }
    else if (vtype == 6 || vtype == 8) {
        width = raw;
        if (width > 4) fail('invalid MMDB uint32 width');
    }
    else if (vtype == 9) {
        width = raw;
        if (width > 8) fail('invalid MMDB uint64 width');
    }
    else if (vtype == 10) {
        width = raw;
        if (width > 16) fail('invalid MMDB uint128 width');
    }
    else if (vtype == 3) {
        width = 8;
    }
    else if (vtype == 15) {
        width = 4;
    }
    else {
        fail('unsupported MMDB metadata type');
    }

    if (pos + width > end)
        fail('MMDB metadata value exceeds section');

    if (vtype == 5 || vtype == 6 || vtype == 8 || vtype == 9)
        return [be(data, pos, width), pos + width];

    return [null, pos + width];
}

function require_meta(meta, key, want) {
    const value = meta[key];

    if (type(value) != want)
        fail('MMDB metadata is missing "' + key + '"');

    return value;
}

function validate_mmdb(data, kind) {
    const size = length(data);

    if (size < 96)
        fail('file too small for an MMDB database');

    const marker = rindex(data, '\xab\xcd\xefMaxMind.com');
    if (marker < 0) fail('metadata delimiter 0xAB 0xCD 0xEF MaxMind.com not found');
    const meta_start = marker + 14;
    const meta_size = size - meta_start;
    if (meta_size < 1 || size - marker > MAX_META_BYTES)
        fail('metadata section size out of bounds');

    // Metadata is a separate data section; its bounded pointers use this base.
    const parsed = mmdb_value(data, meta_start, size, 0, meta_start, true);

    if (type(parsed[0]) != 'object')
        fail('metadata section is not a map');

    if (parsed[1] != size)
        fail('metadata section has trailing bytes');

    const meta = parsed[0];

    if (require_meta(meta, 'binary_format_major_version', 'int') != 2)
        fail('metadata binary_format_major_version is not 2');

    const dbt = require_meta(meta, 'database_type', 'string');

    if (length(dbt) < 1 || length(dbt) > 256 || !is_text(dbt, 0, length(dbt)))
        fail('metadata database_type is not a printable string');

    const ip_version = require_meta(meta, 'ip_version', 'int');

    if (ip_version != 4 && ip_version != 6)
        fail('metadata ip_version is not 4 or 6');

    const record_size = require_meta(meta, 'record_size', 'int');

    if (record_size != 24 && record_size != 28 && record_size != 32)
        fail('metadata record_size is not 24, 28 or 32');

    const node_count = require_meta(meta, 'node_count', 'int');

    if (node_count < 1 || node_count > 0xffffffff)
        fail('metadata node_count is not positive');

    require_meta(meta, 'binary_format_minor_version', 'int');
    require_meta(meta, 'build_epoch', 'int');

    const languages = meta.languages ?? [];
    if (type(languages) != 'array') fail('invalid metadata languages');

    if (length(languages) > MAX_ITEMS)
        fail('metadata languages array too large');

    for (let i = 0; i < length(languages); i++) {
        const lang = languages[i];

        if (type(lang) != 'string' || length(lang) < 1 || length(lang) > 32)
            fail('metadata languages entry is invalid');
    }

    if (meta.description != null && type(meta.description) != 'object')
        fail('invalid metadata description');

    const node_bytes = record_size / 4;
    const tree_size = node_count * node_bytes;
    const data_start = DATA_SEPARATOR_BYTES + tree_size;
    const data_end = marker;

    if (data_start >= data_end)
        fail('search tree exceeds the data section bounds');

    for (let i = 0; i < DATA_SEPARATOR_BYTES; i++) {
        if (ord(data, tree_size + i) != 0)
            fail('nonzero search-tree/data separator');
    }

    // The first data section datum must at least decode structurally.
    mmdb_value(data, data_start, data_end, 0, data_start, true);

    const is_asn = match(dbt, /asn/i) != null;

    if (kind == 'asn') {
        if (!is_asn)
            fail('database_type is not an ASN database');
    }
    else if (is_asn || match(dbt, /country|city/i) == null) {
        fail('database_type is not a country or city database');
    }

    print(kind + ' validated: ' + dbt + ' (ip_version ' + ip_version +
          ', record_size ' + record_size + ', node_count ' + node_count + ')\n');
}

// ---------------------------------------------------------------------------
// geosite (protobuf GeoSiteList)
// ---------------------------------------------------------------------------

function gs_varint(data, pos, end) {
    let value = 0;
    let scale = 1;

    for (let i = 0; i < 10; i++) {
        if (pos >= end)
            fail('truncated protobuf varint');

        const byte = ord(data, pos);

        pos += 1;

        if (i == 9 && (byte & 0x7e) != 0)
            fail('protobuf varint exceeds 64 bit');

        value += (byte & 0x7f) * scale;

        if ((byte & 0x80) == 0)
            return [value, pos];

        scale *= 128;
    }

    fail('protobuf varint too long');
}

function gs_field(data, pos, end) {
    const v = gs_varint(data, pos, end);

    pos = v[1];

    const field = int(v[0] / 8);
    const wire = v[0] - field * 8;

    if (field < 1)
        fail('invalid protobuf field number 0');

    if (wire == 3 || wire == 4)
        fail('protobuf groups are not supported');

    if (wire == 0) {
        const num = gs_varint(data, pos, end);

        return { field: field, wire: wire, num: num[0], pos: num[1] };
    }

    if (wire == 2) {
        const len = gs_varint(data, pos, end);
        const start = len[1];

        if (len[0] < 0 || start + len[0] > end)
            fail('protobuf field length out of bounds');

        return { field: field, wire: wire, start: start, len: len[0], pos: start + len[0] };
    }

    if (wire == 1 || wire == 5) {
        const len = (wire == 1) ? 8 : 4;

        if (pos + len > end)
            fail('truncated protobuf fixed width field');

        return { field: field, wire: wire, len: len, pos: pos + len };
    }

    fail('unsupported protobuf wire type');
}

function gs_tag(data, start, len) {
    if (len < 1 || len > MAX_TAG_BYTES)
        fail('invalid geosite tag length');

    if (!is_printable(data, start, len))
        fail('invalid geosite tag characters');

    return substr(data, start, len);
}

function gs_domain(data, start, end) {
    let pos = start;
    let dtype = 0;
    let dvalue = null;

    while (pos < end) {
        const field = gs_field(data, pos, end);

        pos = field.pos;

        if (field.field == 1 && field.wire == 0) {
            if (field.num < 0 || field.num > 3)
                fail('geosite domain type out of range');

            dtype = field.num;
        }
        else if (field.field == 2 && field.wire == 2) {
            if (field.len < 1 || field.len > MAX_DOMAIN_BYTES)
                fail('invalid geosite domain value length');

            if (!is_printable(data, field.start, field.len))
                fail('invalid geosite domain value characters');

            dvalue = substr(data, field.start, field.len);
        }
        else if (field.field == 1 || field.field == 2) {
            fail('unexpected protobuf wire type for domain field');
        }
        // field 3 attributes and unknown fields are bounded and skipped
    }

    if (dvalue == null)
        fail('geosite domain entry without value');

    return 1;
}

function gs_site(data, start, end) {
    let pos = start;
    let tag = null;
    let domains = 0;

    while (pos < end) {
        const field = gs_field(data, pos, end);

        pos = field.pos;

        if (field.field == 1 && field.wire == 2) {
            if (tag != null)
                fail('duplicate geosite country_code');

            tag = gs_tag(data, field.start, field.len);
        }
        else if (field.field == 2 && field.wire == 2) {
            if (field.len < 1)
                fail('empty geosite domain entry');

            domains += gs_domain(data, field.start, field.pos);
        }
        else if (field.field == 1 || field.field == 2) {
            fail('unexpected protobuf wire type for geosite field');
        }
    }

    if (tag == null)
        fail('geosite entry without country_code');

    if (domains < 1)
        fail('geosite entry without domains');

    return domains;
}

function validate_geosite(data) {
    const size = length(data);
    let pos = 0;
    let sites = 0;
    let domains = 0;

    if (size < 4)
        fail('file too small for a GeoSiteList');

    while (pos < size) {
        const field = gs_field(data, pos, size);

        pos = field.pos;

        if (field.field == 1 && field.wire == 2) {
            if (field.len < 1)
                fail('empty geosite entry');

            domains += gs_site(data, field.start, field.pos);
            sites += 1;

            if (sites > MAX_GEOSITE_ENTRIES)
                fail('too many geosite entries');
        }
        else if (field.field == 1) {
            fail('unexpected protobuf wire type for GeoSiteList entry');
        }
    }

    if (sites < 1)
        fail('GeoSiteList contains no entries');

    print('geosite validated: GeoSiteList (' + sites + ' entries, ' + domains + ' domains)\n');
}

// ---------------------------------------------------------------------------

function main() {
    const args = ARGV;

    if (length(args) != 2) {
        warn('usage: geodata-validate.uc mmdb|asn|geosite FILE\n');
        exit(2);
    }

    const kind = args[0];
    const path = args[1];

    if (kind != 'mmdb' && kind != 'asn' && kind != 'geosite') {
        warn('unsupported kind: use mmdb, asn or geosite\n');
        exit(2);
    }

    let data;

    try {
        data = readfile(path);
    }
    catch (err) {
        data = null;
    }

    if (data == null || type(data) != 'string') {
        warn('cannot read database file\n');
        exit(2);
    }

    if (length(data) > MAX_FILE_BYTES)
        fail('database file exceeds the size limit');

    if (kind == 'geosite')
        validate_geosite(data);
    else
        validate_mmdb(data, kind);
}

main();
