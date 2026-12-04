#!/usr/bin/ucode

'use strict';

import { popen, readfile, writefile, unlink, access } from 'fs';

// Prepend DIRECT rules for all proxy server addresses of an effective
// profile. Running after the profile/mixin/override merge guarantees the
// rules win over every other rule, including MATCH rules.

const path = ARGV[0] ?? '';
// Temporary payload path; the init script passes its per-run workspace so
// concurrent preview/start runs cannot collide.
const temp = ARGV[1] ?? sprintf('/tmp/nikki-direct-%d.json', time());

if (length(path) == 0 || !access(path, 'r'))
	exit(1);

// Validate compressed or expanded IPv6 literals (no zone or IPv4 suffix).
function valid_ipv6(value) {
	if (match(value, /^[0-9a-fA-F:]+$/) == null) return false;
	const halves = split(value, '::');
	if (length(halves) > 2) return false;
	let groups = 0;
	for (let half in halves) {
		if (length(half) == 0) continue;
		for (let part in split(half, ':')) {
			if (match(part, /^[0-9a-fA-F]{1,4}$/) == null) return false;
			groups++;
		}
	}
	if (length(halves) == 2) return groups < 8;
	return groups == 8;
}

// Build a DIRECT rule for a node server address. Values that could produce a
// rule the core rejects (or break the comma separated list) return null.
function direct_rule_for_server(server) {
	if (type(server) != 'string') return null;
	let value = trim(server);
	if (length(value) == 0) return null;

	// Accept bracketed IPv6 notation ("[2001:db8::1]").
	value = replace(value, /^\[/, '');
	value = replace(value, /\]$/, '');

	if (match(value, /^[0-9]{1,3}(\.[0-9]{1,3}){3}$/) != null) {
		for (let octet in split(value, '.'))
			if (+octet > 255) return null;
		return 'IP-CIDR,' + value + '/32,DIRECT,no-resolve';
	}

	if (index(value, ':') >= 0)
		return valid_ipv6(value) ? 'IP-CIDR6,' + value + '/128,DIRECT,no-resolve' : null;

	if (match(value, /^[A-Za-z0-9._-]+$/) == null) return null;
	return 'DOMAIN-SUFFIX,' + value + ',DIRECT';
}

// True when the candidate DIRECT rule is already covered by an existing rule
// string: an exact duplicate, or a DOMAIN-SUFFIX DIRECT rule matching it.
function direct_rule_covered(rule, existing) {
	const candidate = split(rule, ',');
	if (length(candidate) < 3) return false;
	for (let item in existing) {
		if (type(item) != 'string') continue;
		if (item == rule) return true;
		const parts = split(item, ',');
		if (length(parts) < 3 || parts[2] != 'DIRECT') continue;
		if (parts[0] == 'DOMAIN-SUFFIX' && candidate[0] == 'DOMAIN-SUFFIX' &&
			(candidate[1] == parts[1] ||
			 (length(candidate[1]) > length(parts[1]) &&
			  substr(candidate[1], length(candidate[1]) - length(parts[1]) - 1) == '.' + parts[1])))
			return true;
	}
	return false;
}

function read_config_json(expression) {
	const proc = popen("yq -M -p yaml -o json '" + expression + "' " + path);
	if (!proc) return null;
	const output = proc.read('all');
	proc.close();
	if (type(output) != 'string' || length(output) == 0 || length(output) > 8388608)
		return null;
	try { return json(output); } catch (e) { return null; }
}

const proxies = read_config_json('.proxies // []');
if (proxies == null || (type(proxies) != 'array' && type(proxies) != 'object'))
	exit(1);

const existing = read_config_json('.rules // []');
const servers = [];

if (type(proxies) == 'array') {
	for (let proxy in proxies)
		if (type(proxy) == 'object' && proxy != null && type(proxy.server) == 'string')
			push(servers, proxy.server);
}
else {
	for (let name in proxies) {
		const proxy = proxies[name];
		if (type(proxy) == 'object' && proxy != null && type(proxy.server) == 'string')
			push(servers, proxy.server);
	}
}

const rules = [];
const seen = {};

for (let server in servers) {
	const rule = direct_rule_for_server(server);
	if (rule == null || seen[rule] == true) continue;
	seen[rule] = true;
	if (type(existing) == 'array' && direct_rule_covered(rule, existing)) continue;
	push(rules, rule);
}

if (length(rules) == 0)
	exit(0);

const payload = writefile(temp, sprintf('%J', rules));
if (payload == null) exit(1);

const result = system(['yq', '-M', '-i', '.rules = (load("' + temp + '") + (.rules // []))', path]);
unlink(temp);

exit(result == 0 ? 0 : 1);
