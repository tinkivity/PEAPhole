// What the ubus methods and the command line do

'use strict';

import { open, readfile, unlink, writefile } from 'fs';
import * as store from 'peaphole.store';
import * as server from 'peaphole.server';
import * as sessions from 'peaphole.sessions';
import { check_settings, is_expires, is_id, is_name, is_note } from 'peaphole.validate';

const WORDS = '/usr/share/peaphole/words.txt';
const WORDS_IN_PASSWORD = 5;

function failure(error, message) {
	return { error, message };
}

const NOT_FOUND = failure('not_found', 'There is no guest with this name');
const INVALID_NAME = failure('invalid_name', 'A name has 1 to 32 lowercase letters, digits, dots, hyphens and underscores');
const INVALID_EXPIRES = failure('invalid_expires', 'The end date must be in the future and within the maximum validity');

function random_bytes(count) {
	const file = open('/dev/urandom', 'r');
	const bytes = file?.read(count);

	file?.close();

	if (length(bytes) != count)
		die('No random numbers');

	return bytes;
}

// A random whole number below the limit, each with the same probability
function random_number(limit) {
	const usable = 65536 - 65536 % limit;
	let number = usable;

	while (number >= usable) {
		const bytes = random_bytes(2);

		number = ord(bytes, 0) * 256 + ord(bytes, 1);
	}

	return number % limit;
}

export function make_password() {
	const file = open(WORDS, 'r');
	const words = split(trim(file?.read('all') ?? ''), '\n');

	file?.close();

	if (length(words) < 1290)
		die('The word list is incomplete');

	const chosen = [];

	while (length(chosen) < WORDS_IN_PASSWORD)
		push(chosen, words[random_number(length(words))]);

	return join('-', chosen);
};

function make_card(guest, settings) {
	const cert = server.get_state().cert;

	return {
		ssid: settings.ssid,
		name: guest.name,
		password: guest.password,
		expires: guest.expires,
		cert_name: cert?.name ?? '',
		cert_fingerprint: cert?.fingerprint ?? ''
	};
}

function find_guest(guests, name) {
	return filter(guests, guest => guest.name === name)[0];
}

// Applies a change of the guests if the server is switched on, and saves it
function change_guests(settings, guests, save) {
	if (settings.enabled)
		return server.apply(settings, guests, save);

	if (!save())
		return failure('save_failed', 'Cannot write the configuration');
}

// The guests and their connections, with all reports taken over
function load_connections() {
	return server.with_lock(() => {
		const guests = store.load_guests().guests;

		return { guests, data: sessions.collect(guests, store.load_settings().session_hours) };
	});
}

export function list_guests() {
	const loaded = load_connections();

	if (loaded.error)
		return loaded;

	return {
		guests: map(loaded.guests, guest => ({
			name: guest.name,
			note: guest.note,
			expires: guest.expires,
			...sessions.summary(loaded.data, guest)
		})),
		reports: loaded.data.reports
	};
};

export function get_connections(name) {
	if (!is_name(name))
		return INVALID_NAME;

	const loaded = load_connections();

	if (loaded.error)
		return loaded;

	const guest = find_guest(loaded.guests, name);

	if (!guest)
		return NOT_FOUND;

	const settings = store.load_settings();
	const names = {};

	for (let ap in settings.aps)
		names[ap.address] = ap.name;

	return {
		connections: map(sessions.history(loaded.data, guest), c => ({
			...c,
			ap_name: names[c.ap] ?? '',
			...((settings.router_is_ap && c.ap === settings.listen_addr) ? { ap_name: settings.router_name, router: true } : {})
		}))
	};
};

export function collect() {
	const loaded = load_connections();

	return loaded.error ? loaded : { ok: true };
};

export function add_guest(name, expires, note) {
	note ??= '';

	if (!is_name(name))
		return INVALID_NAME;

	if (!is_note(note))
		return failure('invalid_note', 'The note is too long or contains control characters');

	return server.with_lock(() => {
		const settings = store.load_settings();
		const guests = store.load_guests().guests;

		if (!settings.enabled)
			return failure('disabled', 'The guest server is switched off');

		if (!is_expires(expires, time(), settings.max_days))
			return INVALID_EXPIRES;

		if (find_guest(guests, name))
			return failure('exists', 'There is already a guest with this name');

		const guest = { name, id: hexenc(random_bytes(8)), password: make_password(), expires, note };
		const problem = change_guests(settings, [ ...guests, guest ], () => store.save_guest(guest));

		if (problem)
			return problem;

		server.log('notice', `Guest ${name} added`);

		return { card: make_card(guest, settings) };
	});
};

export function extend_guest(name, expires) {
	if (!is_name(name))
		return INVALID_NAME;

	return server.with_lock(() => {
		const settings = store.load_settings();
		const guests = store.load_guests().guests;
		const guest = find_guest(guests, name);

		if (!guest)
			return NOT_FOUND;

		if (!is_expires(expires, time(), settings.max_days))
			return INVALID_EXPIRES;

		guest.expires = expires;

		const problem = change_guests(settings, guests, () => store.save_guest(guest));

		if (problem)
			return problem;

		server.log('notice', `End date of guest ${name} changed`);

		return { ok: true };
	});
};

export function remove_guest(name) {
	if (!is_name(name))
		return INVALID_NAME;

	return server.with_lock(() => {
		const settings = store.load_settings();
		const guests = store.load_guests().guests;

		if (!find_guest(guests, name))
			return NOT_FOUND;

		const problem = change_guests(settings, filter(guests, guest => guest.name !== name),
			() => store.delete_guests([ name ]));

		if (problem)
			return problem;

		server.log('notice', `Guest ${name} removed`);

		return { ok: true };
	});
};

export function get_card(name) {
	if (!is_name(name))
		return INVALID_NAME;

	const guest = find_guest(store.load_guests().guests, name);

	return guest ? { card: make_card(guest, store.load_settings()) } : NOT_FOUND;
};

export function get_status() {
	const settings = store.load_settings();

	return {
		...server.get_state(),
		enabled: settings.enabled,
		now: time(),
		ssid: settings.ssid,
		default_days: settings.default_days,
		max_days: settings.max_days
	};
};

export function get_settings() {
	const settings = store.load_settings();

	settings.has_secret = length(settings.secret) > 0;
	delete settings.secret;
	settings.aps = map(settings.aps, ap => ({
		id: ap.id,
		name: ap.name,
		address: ap.address,
		own_secret: length(ap.secret) > 0
	}));

	return { settings, networks: store.load_networks() };
};

export function set_settings(input) {
	if (type(input) != 'object')
		return { ...failure('invalid_settings', 'Settings are missing'), field: '' };

	return server.with_lock(() => {
		const settings = store.load_settings();
		const old = {};
		const used = {};

		for (let ap in settings.aps)
			old[ap.id] = ap;

		// Settings that are not given stay as they are. The page does not know the secret, and sends an
		// empty one if it stays the same
		for (let name in settings)
			if (name != 'aps' && exists(input, name) && !(name == 'secret' && input.secret === ''))
				settings[name] = input[name];

		if (exists(input, 'aps')) {
			if (type(input.aps) != 'array')
				return { ...failure('invalid_settings', 'Must be a list'), field: 'aps' };

			settings.aps = map(input.aps, ap => {
				const known = is_id(ap?.id) && !used[ap.id] ? old[ap.id] : null;
				const id = known?.id ?? `ap_${hexenc(random_bytes(6))}`;

				used[id] = true;

				return {
					id,
					name: ap?.name ?? '',
					address: ap?.address,
					secret: (ap?.own_secret === true) ? (known?.secret ?? '') : ''
				};
			});
		}

		const save = () => store.save_settings(settings);
		let problem = check_settings(settings);

		if (problem)
			return { ...failure('invalid_settings', problem.message), field: problem.field };

		if (settings.enabled) {
			problem = server.check_certificate(settings) ??
				server.apply(settings, store.load_guests().guests, save);

			if (problem)
				return problem;
		}
		else {
			if (!save())
				return failure('save_failed', 'Cannot write the configuration');

			server.stop();
		}

		server.log('notice', 'Settings changed');

		return { ok: true };
	});
};

function apply_saved() {
	const settings = store.load_settings();

	if (!settings.enabled) {
		server.stop();
		return { ok: true };
	}

	const stored = store.load_guests();

	if (stored.invalid)
		server.log('warning', `${stored.invalid} invalid entries in /etc/config/peaphole_guests are left out`);

	const problem = server.apply(settings, stored.guests);

	if (problem)
		server.log('err', problem.message);

	return problem ?? { ok: true };
}

// Uses what is in UCI, for example after a change by hand
export function apply() {
	return server.with_lock(apply_saved);
};

export function stop() {
	return server.with_lock(() => {
		server.stop();
		return { ok: true };
	});
};

// Daily: deletes guests that expired long ago, and takes over a renewed certificate
export function maintain() {
	return server.with_lock(() => {
		const settings = store.load_settings();
		const limit = time() - settings.retention_days * 86400;
		const names = map(filter(store.load_guests().guests, guest => guest.expires <= limit), guest => guest.name);

		if (length(names)) {
			if (!store.delete_guests(names))
				return failure('save_failed', 'Cannot write the configuration');

			server.log('notice', `${length(names)} expired guests deleted`);
		}

		return apply_saved();
	});
};

// Before the package is removed. Settings and guests contain passwords, so they do not stay behind
export function uninstall() {
	const crontab = '/etc/crontabs/root';

	server.with_lock(() => {
		server.stop();

		const lines = filter(split(readfile(crontab) ?? '', '\n'), line => index(line, '/usr/libexec/peaphole ') < 0);

		if (trim(join('\n', lines)) == '')
			unlink(crontab);
		else
			writefile(crontab, join('\n', lines));

		for (let path in [ '/etc/config/peaphole', '/etc/config/peaphole.apk-new', '/etc/config/peaphole_guests' ])
			unlink(path);

		return {};
	});

	system([ '/etc/init.d/cron', 'restart' ]);
	server.remove_run_directory();

	return { ok: true };
};
