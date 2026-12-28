// The access points that may ask the guest server, and what is wrong with them

'use strict';

import { connect } from 'ubus';
import { mask_byte } from 'peaphole.validate';

// Only problems from this time are shown, in seconds
const RECENT = 3600;
const MAX_UNKNOWN = 5;
const LOG_LINES = 1000;

// All access points as { address, secret, name, router }. This router is one of them if it is
// switched on in the settings
export function list_access_points(settings) {
	const router = { address: settings.listen_addr, secret: settings.secret, name: settings.router_name, router: true };

	return [
		...(settings.router_is_ap ? [ router ] : []),
		...map(settings.aps, ap => ({
			address: ap.address,
			secret: length(ap.secret) ? ap.secret : settings.secret,
			name: ap.name,
			router: false
		}))
	];
};

// The length of the prefix if the address is in the subnet, otherwise -1. An address without a
// prefix is a subnet with a single address
function match_subnet(address, subnet) {
	const parts = split(subnet, '/');
	const a = iptoarr(address), b = iptoarr(parts[0]);

	if (!a || !b || length(a) != length(b))
		return -1;

	const prefix = length(parts) > 1 ? int(parts[1]) : length(b) * 8;

	for (let i = 0; i < length(b); i++) {
		if (mask_byte(a[i], i, prefix) != mask_byte(b[i], i, prefix))
			return -1;
	}

	return prefix;
}

// The entry for an address. FreeRADIUS uses the smallest subnet, too
export function find_access_point(settings, address) {
	let best = -1, found;

	for (let ap in list_access_points(settings)) {
		const prefix = match_subnet(address, ap.address);

		if (prefix > best) {
			best = prefix;
			found = ap;
		}
	}

	return found;
};

// How the page shows an access point. A name of a subnet does not belong to a single device
export function describe_access_point(settings, address) {
	const ap = find_access_point(settings, address);

	return {
		ap: address,
		ap_name: (ap && index(ap.address, '/') < 0) ? ap.name : '',
		router: ap?.router ?? false
	};
};

// This router's networks that use the guest server
function own_networks(settings, networks) {
	return filter(networks, network => network.auth_server === settings.listen_addr);
}

// The network name for the cards. If none is chosen, it is the only one that uses the guest server
export function card_network(settings, networks) {
	if (settings.ssid !== '' || !settings.router_is_ap)
		return settings.ssid;

	const names = uniq(map(own_networks(settings, networks), network => network.ssid));

	return length(names) == 1 ? names[0] : '';
};

// Compares the Wi-Fi settings of this router with those of the guest server
export function check_networks(settings, networks) {
	const problems = [];

	// In the list of the others, or in none. PEAPhole then cannot disconnect devices from it
	if (!settings.router_is_ap)
		return map(uniq(map(own_networks(settings, networks), n => n.ssid)), ssid => ({ kind: 'router_off', network: ssid }));

	for (let network in networks) {
		const add = kind => push(problems, { kind, network: network.ssid });

		if (network.auth_server !== settings.listen_addr) {
			// Other networks may use another server
			if (network.ssid === settings.ssid)
				add('wifi_server');

			continue;
		}

		if (network.auth_port !== `${settings.listen_port}`)
			add('wifi_port');

		if (network.auth_secret !== settings.secret)
			add('wifi_secret');

		if (network.acct_server !== settings.listen_addr || network.acct_port !== `${settings.acct_port}` ||
		    network.acct_secret !== settings.secret)
			add('wifi_accounting');
	}

	// Others may use another server on purpose, but one must use this
	if (settings.ssid === '' && length(networks) && !length(own_networks(settings, networks)))
		push(problems, { kind: 'wifi_none' });

	if (settings.ssid !== '' && !length(filter(networks, network => network.ssid === settings.ssid)))
		push(problems, { kind: 'wifi_missing', network: settings.ssid });

	return problems;
};

// Reads from the system log which access points the guest server refuses. "good" has the time of the
// last correct message of each access point
export function check_log(settings, lines, good, now) {
	const last = {};

	for (let line in lines) {
		// Names of users can contain anything, so only the beginning of a message counts
		const text = match(line.msg, /^radiusd\[[0-9]+\]: (.*)$/)?.[1];
		const time = int(line.time / 1000);

		if (!text || time < now - RECENT)
			continue;

		const wrong = match(text, /^Dropping packet without response because of error: Received [A-Za-z -]*packet from (client )?([0-9A-Fa-f.:]+) with invalid (Message-|Request )Authenticator!/);
		const unknown = match(text, /^Ignoring request to (auth|acct) address [^ ]+ port ([0-9]+) bound to server outer from unknown client ([0-9A-Fa-f.:]+) port /);

		if (wrong)
			last[wrong[2]] = { kind: 'secret', time };
		else if (unknown && int(unknown[2]) in [ settings.listen_port, settings.acct_port ])
			last[unknown[3]] = { kind: 'unknown', time };
	}

	const problems = [];
	let unknown = 0;

	for (let address, problem in last) {
		const known = !!find_access_point(settings, address);

		// check_networks() says what to do
		if (!known && address === settings.listen_addr)
			continue;

		// Solved in the meantime
		if (known != (problem.kind == 'secret') || problem.time <= (good[address] ?? 0))
			continue;

		if (known || ++unknown <= MAX_UNKNOWN)
			push(problems, { ...problem, ...describe_access_point(settings, address) });
	}

	return problems;
};

export function read_log() {
	return connect()?.call('log', 'read', { lines: LOG_LINES, stream: false, oneshot: true })?.log ?? [];
};
