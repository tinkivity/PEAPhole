// What the ubus methods and the command line do

'use strict';

import { open, readfile, unlink, writefile } from 'fs';
import * as store from 'peaphole.store';
import * as server from 'peaphole.server';
import * as sessions from 'peaphole.sessions';
import { card_network, check_log, check_networks, describe_access_point, read_log } from 'peaphole.access_points';
import { disconnect } from 'peaphole.disconnect';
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
		ssid: card_network(settings, store.load_networks()),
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

	return {
		connections: map(sessions.history(loaded.data, guest), c => ({ ...c, ...describe_access_point(settings, c.ap) }))
	};
};

export function collect() {
	const loaded = load_connections();

	return loaded.error ? loaded : { ok: true };
};

// Ends the connections of a guest whose access has changed. Returns how many devices may still be
// online, and until when at most. Which ones is only in the log, as hosts must not see it
function end_connections(settings, guest, data) {
	const now = time();
	const left = disconnect(settings, sessions.possible_connections(data, guest, settings.session_hours, now));

	for (let c in left)
		server.log('warning', `Guest ${guest.name} may still be online: access point ${c.ap} did not disconnect ${c.device}`);

	return {
		still_online: length(left),
		until: min(guest.expires, now + settings.session_hours * 3600)
	};
}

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

		const before = { ...guest };

		guest.expires = expires;

		const problem = change_guests(settings, guests, () => store.save_guest(guest));

		if (problem)
			return problem;

		server.log('notice', `End date of guest ${name} changed`);

		// A device that is online knows only the old end. It logs in again, and gets the new one
		const ended = (expires < before.expires)
			? end_connections(settings, before, sessions.collect(guests, settings.session_hours)) : {};

		return { ok: true, ...ended };
	});
};

export function remove_guest(name) {
	if (!is_name(name))
		return INVALID_NAME;

	return server.with_lock(() => {
		const settings = store.load_settings();
		const guests = store.load_guests().guests;

		const guest = find_guest(guests, name);

		if (!guest)
			return NOT_FOUND;

		// Before the guest is gone, as the connections are then deleted
		const data = sessions.collect(guests, settings.session_hours);
		const problem = change_guests(settings, filter(guests, guest => guest.name !== name),
			() => store.delete_guests([ name ]));

		if (problem)
			return problem;

		server.log('notice', `Guest ${name} removed`);

		return { ok: true, ...end_connections(settings, guest, data) };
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
		ssid: card_network(settings, store.load_networks()),
		default_days: settings.default_days,
		max_days: settings.max_days
	};
};

export function get_settings() {
	const settings = store.load_settings();

	const networks = store.load_networks();

	// For the page, get_secret() has it
	delete settings.secret;
	settings.aps = map(settings.aps, ap => ({
		id: ap.id,
		name: ap.name,
		address: ap.address,
		own_secret: length(ap.secret) > 0
	}));

	return {
		settings,
		networks: sort(uniq(map(networks, network => network.ssid))),
		automatic: card_network({ ...settings, ssid: '', router_is_ap: true }, networks)
	};
};

export function get_secret() {
	return { secret: store.load_settings().secret };
};

// What keeps access points from working with the guest server
export function get_problems() {
	const settings = store.load_settings();

	if (!settings.enabled)
		return { problems: [] };

	const loaded = load_connections();

	if (loaded.error)
		return loaded;

	return {
		problems: [
			...check_networks(settings, store.load_networks()),
			...check_log(settings, read_log(), loaded.data.good, time())
		]
	};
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

		// Settings that are not given stay as they are
		for (let name in settings)
			if (name != 'aps' && exists(input, name))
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
