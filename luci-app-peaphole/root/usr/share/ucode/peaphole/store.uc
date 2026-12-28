// Settings and guests in UCI

'use strict';

import { cursor } from 'uci';
import { access, chmod, open } from 'fs';
import { is_id, is_name, is_note, is_password, to_number } from 'peaphole.validate';

const SETTINGS = 'peaphole';
const GUESTS = 'peaphole_guests';
const TEXTS = [ 'ssid', 'listen_addr', 'secret', 'router_name', 'cert', 'key', 'ca' ];
const NUMBERS = {
	listen_port: 1822,
	acct_port: 1823,
	disconnect_port: 3799,
	default_days: 7,
	max_days: 90,
	session_hours: 8,
	retention_days: 30
};

// A directory of its own for unsaved changes. UCI's default is shared with the command line, and
// changes that somebody has not committed yet must not take effect here
function open_uci() {
	// UCI can only write to a file that exists
	for (let config in [ SETTINGS, GUESTS ])
		if (!access(`/etc/config/${config}`))
			open(`/etc/config/${config}`, 'w', 0600)?.close();

	return cursor('/etc/config', '/var/run/peaphole/uci');
}

function commit(uci, config) {
	if (chmod(`/etc/config/${config}`, 0600) && uci.commit(config) == true)
		return true;

	// Or the change could take effect together with a later one
	uci.revert(config);

	return false;
}

// Up to version 0.2, every access point had a secret, and this router was one of them
function convert_old(settings, main) {
	const router = (main.router_is_ap == null && settings.listen_addr !== '')
		? filter(settings.aps, ap => ap.address === settings.listen_addr)[0] : null;

	if (settings.secret === '')
		settings.secret = (router ?? settings.aps[0])?.secret ?? '';

	// The router cannot have a secret of its own, so it stays in the list if that is needed
	if (router && (router.secret === '' || router.secret === settings.secret)) {
		settings.router_is_ap = true;
		settings.aps = filter(settings.aps, ap => ap !== router);
	}

	for (let ap in settings.aps)
		if (ap.secret === settings.secret)
			ap.secret = '';
}

export function load_settings() {
	const uci = open_uci();
	const main = uci.get_all(SETTINGS, 'main') ?? {};
	const settings = { enabled: main.enabled === '1', router_is_ap: main.router_is_ap === '1', aps: [] };

	for (let name in TEXTS)
		settings[name] = main[name] ?? '';

	// Text that is not a number stays as it is, and is refused later
	for (let name, preset in NUMBERS)
		settings[name] = to_number(main[name] ?? `${preset}`) ?? main[name];

	uci.foreach(SETTINGS, 'ap', section => {
		push(settings.aps, {
			id: section['.name'],
			name: section.name ?? '',
			address: section.address ?? '',
			// Only if it differs from the shared secret of all others
			secret: section.secret ?? ''
		});
	});

	convert_old(settings, main);

	return settings;
};

export function save_settings(settings) {
	const uci = open_uci();
	const keep = {};

	uci.load(SETTINGS);
	uci.set(SETTINGS, 'main', 'peaphole');

	for (let name in [ 'enabled', 'router_is_ap' ])
		uci.set(SETTINGS, 'main', name, settings[name] ? '1' : '0');

	for (let name in [ ...TEXTS, ...keys(NUMBERS) ])
		uci.set(SETTINGS, 'main', name, `${settings[name]}`);

	for (let ap in settings.aps) {
		if (!is_id(ap.id))
			return false;

		uci.set(SETTINGS, ap.id, 'ap');
		uci.set(SETTINGS, ap.id, 'name', ap.name);
		uci.set(SETTINGS, ap.id, 'address', ap.address);

		// An empty value deletes the option
		uci.set(SETTINGS, ap.id, 'secret', ap.secret);
		keep[ap.id] = true;
	}

	const old = [];

	uci.foreach(SETTINGS, 'ap', section => { push(old, section['.name']); });

	for (let id in old)
		if (!keep[id])
			uci.delete(SETTINGS, id);

	return commit(uci, SETTINGS);
};

// This router's own networks with WPA Enterprise, and which RADIUS servers they use. Has secrets
export function load_networks() {
	const networks = [];
	// Several servers are a list. The first one is asked first
	const first = value => (type(value) == 'array' ? value[0] : value) ?? '';

	open_uci().foreach('wireless', 'wifi-iface', section => {
		if (section.mode !== 'ap' || !length(section.ssid) || section.disabled === '1' ||
		    !match(section.encryption ?? '', /^(mixed-)?wpa/))
			return;

		push(networks, {
			ssid: section.ssid,
			// "server", "port" and "key" are older names that still work
			auth_server: first(section.auth_server ?? section.server),
			auth_port: first(section.auth_port ?? section.port ?? '1812'),
			auth_secret: first(section.auth_secret ?? section.key),
			acct_server: first(section.acct_server),
			acct_port: first(section.acct_port ?? '1813'),
			acct_secret: first(section.acct_secret)
		});
	});

	return networks;
};

// Returns the valid guests, and how many entries were left out because they are not valid
export function load_guests() {
	const guests = [];
	const seen = {};
	let invalid = 0;

	open_uci().foreach(GUESTS, 'guest', section => {
		const expires = to_number(section.expires);
		const note = section.note ?? '';

		if (!is_name(section.name) || !is_password(section.password) || !expires || seen[section.name]) {
			invalid++;
			return;
		}

		seen[section.name] = true;
		push(guests, {
			name: section.name,
			id: is_id(section.id) ? section.id : '',
			password: section.password,
			expires,
			note: is_note(note) ? note : ''
		});
	});

	return { guests, invalid };
};

function find_section(uci, name) {
	let id;

	uci.foreach(GUESTS, 'guest', section => {
		if (section.name === name)
			id ??= section['.name'];
	});

	return id;
}

// Adds a guest, or changes the one with the same name
export function save_guest(guest) {
	const uci = open_uci();
	const id = find_section(uci, guest.name) ?? uci.add(GUESTS, 'guest');

	if (!id)
		return false;

	uci.set(GUESTS, id, 'name', guest.name);
	uci.set(GUESTS, id, 'password', guest.password);
	uci.set(GUESTS, id, 'expires', `${guest.expires}`);

	if (guest.id !== '')
		uci.set(GUESTS, id, 'id', guest.id);

	if (guest.note !== '')
		uci.set(GUESTS, id, 'note', guest.note);

	return commit(uci, GUESTS);
};

export function delete_guests(names) {
	const uci = open_uci();

	for (let name in names) {
		const id = find_section(uci, name);

		if (id)
			uci.delete(GUESTS, id);
	}

	return commit(uci, GUESTS);
};
