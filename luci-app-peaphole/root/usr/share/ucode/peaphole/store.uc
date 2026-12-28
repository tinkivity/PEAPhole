// Settings and guests in UCI

'use strict';

import { cursor } from 'uci';
import { access, chmod, open, readfile, rename, unlink } from 'fs';
import { RUN, log } from 'peaphole.common';
import { is_id, is_name, is_note, is_password, normalize_address, to_number } from 'peaphole.validate';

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

	return cursor('/etc/config', `${RUN}/uci`);
}

// A file with an error in it must not look like an empty one, or everybody would be locked out
function open_config(config) {
	const uci = open_uci();

	if (!uci.load(config))
		die(`Cannot read /etc/config/${config}: ${uci.error()}`);

	return uci;
}

// The sections in their order. UCI may give new names to sections without a name
function read_values(uci, config) {
	const sections = [];

	uci.foreach(config, null, section => {
		push(sections, map(filter(sort(keys(section)), name => !(name in [ '.name', '.index' ])),
			name => [ name, section[name] ]));
	});

	return sprintf('%J', sections);
}

function write_back(config, text) {
	const path = `/etc/config/${config}`, copy = `/etc/config/.${config}.new`;
	const file = open(copy, 'w', 0600);
	const written = file?.write(text) == length(text);

	if (file?.close() && written && rename(copy, path))
		return;

	unlink(copy);
	log('err', `Cannot restore ${path}`);
}

function commit(uci, config) {
	const path = `/etc/config/${config}`;
	const old = readfile(path) ?? '';
	const wanted = read_values(uci, config);

	if (!chmod(path, 0600) || uci.commit(config) != true) {
		// Or the change could take effect together with a later one
		uci.revert(config);
		return false;
	}

	// UCI does not notice if the storage is full, and then leaves an empty file
	const stored = open_uci();

	if (stored.load(config) && read_values(stored, config) === wanted)
		return true;

	write_back(config, old);
	log('err', `Cannot write ${path}. Is the storage full?`);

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
	const uci = open_config(SETTINGS);
	const main = uci.get_all(SETTINGS, 'main') ?? {};
	const settings = { enabled: main.enabled === '1', router_is_ap: main.router_is_ap === '1', aps: [] };

	for (let name in TEXTS)
		settings[name] = main[name] ?? '';

	settings.listen_addr = normalize_address(settings.listen_addr);

	// Text that is not a number stays as it is, and is refused later
	for (let name, preset in NUMBERS)
		settings[name] = to_number(main[name] ?? `${preset}`) ?? main[name];

	uci.foreach(SETTINGS, 'ap', section => {
		push(settings.aps, {
			id: section['.name'],
			name: section.name ?? '',
			address: normalize_address(section.address ?? ''),
			// Only if it differs from the shared secret of all others
			secret: section.secret ?? ''
		});
	});

	convert_old(settings, main);

	return settings;
};

export function save_settings(settings) {
	const uci = open_config(SETTINGS);
	const keep = {};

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
			auth_server: normalize_address(first(section.auth_server ?? section.server)),
			auth_port: first(section.auth_port ?? section.port ?? '1812'),
			auth_secret: first(section.auth_secret ?? section.key),
			acct_server: normalize_address(first(section.acct_server)),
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

	open_config(GUESTS).foreach(GUESTS, 'guest', section => {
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

// The sections of these guests. A name can be there twice after a change by hand
function find_sections(uci, names) {
	const found = [];

	uci.foreach(GUESTS, 'guest', section => {
		if (section.name in names)
			push(found, section);
	});

	return found;
}

// Adds a guest, or changes the one with the same name
export function save_guest(guest) {
	const uci = open_config(GUESTS);
	const found = find_sections(uci, [ guest.name ]);
	const used = filter(found, section => section.password === guest.password)[0] ?? found[0];
	const id = used?.['.name'] ?? uci.add(GUESTS, 'guest');

	if (!id)
		return false;

	uci.set(GUESTS, id, 'name', guest.name);
	uci.set(GUESTS, id, 'password', guest.password);
	uci.set(GUESTS, id, 'expires', `${guest.expires}`);

	// An empty value deletes the option
	uci.set(GUESTS, id, 'id', guest.id);
	uci.set(GUESTS, id, 'note', guest.note);

	for (let section in found)
		if (section['.name'] !== id)
			uci.delete(GUESTS, section['.name']);

	return commit(uci, GUESTS);
};

export function delete_guests(names) {
	const uci = open_config(GUESTS);

	for (let section in find_sections(uci, names))
		uci.delete(GUESTS, section['.name']);

	return commit(uci, GUESTS);
};
