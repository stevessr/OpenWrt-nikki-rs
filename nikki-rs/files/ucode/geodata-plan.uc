#!/usr/bin/ucode
'use strict';
// Pure planner: input is the fully composed profile, never a subscription URL.
import { readfile } from 'fs';
if (length(ARGV) != 1) die('Usage: geodata-plan.uc CONFIG_JSON\n');
const cfg = json(readfile(ARGV[0]));
if (type(cfg) != 'object') die('Expected a single configuration mapping\n');
const needed = { mmdb: false, 'asn-mmdb': false, geosite: false };
function rules(value, depth) {
    if (depth > 16) die('Rule nesting exceeds the planner limit\n');
    if (type(value) == 'array') {
        for (let item in value) rules(item, depth + 1);
    } else if (type(value) == 'object') {
        for (let key in value) rules(value[key], depth + 1);
    } else if (type(value) == 'string') {
        if (match(value, /(^|[,([:space:]])(SRC-)?GEOIP[[:space:]]*,/i)) needed.mmdb = true;
        if (match(value, /(^|[,([:space:]])(SRC-)?IP-ASN[[:space:]]*,/i)) needed['asn-mmdb'] = true;
        if (match(value, /(^|[,([:space:]])GEOSITE[[:space:]]*,/i)) needed.geosite = true;
    }
}
rules(cfg.rules, 0);
rules(cfg['sub-rules'], 0);
if (type(cfg['rule-providers']) == 'object') {
    for (let key in cfg['rule-providers']) {
        const provider = cfg['rule-providers'][key];
        if (provider?.behavior == 'classical') rules(provider.payload ?? provider['inline-rules'], 0);
    }
}
const dns = cfg.dns ?? {};
if (dns.enable == true) {
    if (length(dns.fallback ?? []) > 0 && dns['fallback-filter']?.geoip != false)
        needed.mmdb = true;
    if (length(dns['fallback-filter']?.geosite ?? []) > 0) needed.geosite = true;
    if (type(dns['nameserver-policy']) == 'object') {
        for (let key in dns['nameserver-policy']) {
            if (match(key, /^geosite:/i)) needed.geosite = true;
        }
    }
    for (let field in ['fake-ip-filter', 'black-filter']) {
        for (let item in (dns[field] ?? [])) {
            if (type(item) == 'string' && match(item, /^geosite:/i)) needed.geosite = true;
        }
    }
}
function source_url(url) {
    // force=true is a reserved clash-rs refresh flag, not a database identity.
    // HTTP fragments never reach the server and must not split cache entries.
    let forced = false;
    const fragment = index(url, '#');
    if (fragment >= 0) url = substr(url, 0, fragment);
    const question = index(url, '?');
    if (question >= 0) {
        const parts = [];
        for (let part in split(substr(url, question + 1), '&')) {
            if (part == 'force=true') forced = true;
            else push(parts, part);
        }
        url = substr(url, 0, question) + (length(parts) ? '?' + join('&', parts) : '');
    }
    return { url: url, force: forced };
}
const defaults = {
    mmdb: ['Country.mmdb', getenv('NIKKI_DEFAULT_MMDB_URL') ?? 'https://cdn.jsdelivr.net/gh/DustinWin/ruleset_geodata@mihomo-geodata/Country.mmdb', 'mmdb'],
    'asn-mmdb': ['Country-ASN.mmdb', getenv('NIKKI_DEFAULT_ASN_URL') ?? 'https://cdn.jsdelivr.net/gh/DustinWin/ruleset_geodata@mihomo-geodata/Country-ASN.mmdb', 'asn'],
    geosite: ['geosite.dat', getenv('NIKKI_DEFAULT_GEOSITE_URL') ?? 'https://cdn.jsdelivr.net/gh/DustinWin/ruleset_geodata@mihomo-geodata/geosite-lite.dat', 'geosite']
};
const resources = [];
for (let id in ['mmdb', 'asn-mmdb', 'geosite']) {
    let path = cfg[id];
    let url = cfg[id + '-download-url'];
    if (url == null) url = cfg['geox-url']?.[id == 'asn-mmdb' ? 'asn' : id];
    if (path != null && type(path) != 'string') die('Invalid database path type\n');
    if (url != null && type(url) != 'string') die('Invalid database URL type\n');
    if (!length(path ?? '') && !length(url ?? '') && !needed[id]) continue;
    const inferred = !length(path ?? '');
    if (inferred) path = defaults[id][0];
    // Custom path without a URL is local-only. Empty URL explicitly requests local-only.
    if (url == null && (inferred || path == defaults[id][0])) url = defaults[id][1];
    if (match(path, /[[:cntrl:]]/) || length(path) > 1024) die('Invalid database path\n');
    if (length(url ?? '') > 4096 || match(url ?? '', /[[:cntrl:][:space:]]/))
        die('Invalid database URL\n');
    const source = source_url(url ?? '');
    push(resources, { id: id, kind: defaults[id][2], path: path, url: source.url, force: source.force, inferred: inferred });
}
printf('%J\n', { resources: resources });
