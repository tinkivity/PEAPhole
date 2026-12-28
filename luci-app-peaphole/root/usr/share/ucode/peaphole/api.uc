// What the ubus methods and the command line do

'use strict';

import { access, open, readfile, unlink, writefile } from 'fs';
import { failure, log } from 'peaphole.common';
import * as store from 'peaphole.store';
import * as server from 'peaphole.server';
import * as sessions from 'peaphole.sessions';
import { card_network, check_log, check_networks, describe_access_point, read_log } from 'peaphole.access_points';
import { disconnect } from 'peaphole.disconnect';
import { check_settings, is_expires, is_id, is_name, is_note, normalize_address } from 'peaphole.validate';

const WORDS = '/usr/share/peaphole/words.txt';
const WORDS_IN_PASSWORD = 5;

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

// Saves a change of the guests, and gives it to the server if it is running. A server that somebody has
// stopped stays stopped
function change_guests(settings, guests, save) {
	if (!settings.enabled || !server.is_started())
		return save() ? null : failure('save_failed', 'Cannot write the configuration');

	const problem = server.apply(settings, guests, save, true);

	if (!problem)
		return;

	// Hosts must not see paths and addresses
	log('err', problem.message);

	return failure(problem.error, 'The guest server did not accept the change. See the system log');
}

// The guests and their connections, with all reports taken over
function load_connections() {
	return server.with_lock(() => {
		const settings = store.load_settings();
		const guests = store.load_guests().guests;

		return { settings, guests, data: sessions.collect(guests, settings.session_hours) };
	});
}

export function list_guests() {
	const loaded = load_connections();

	if (loaded.error)
		return loaded;

	const summaries = sessions.summarize(loaded.data);

	return {
		guests: map(loaded.guests, guest => ({
			name: guest.name,
			note: guest.note,
			expires: guest.expires,
			...(summaries[sessions.guest_key(guest)] ?? sessions.NEVER_SEEN)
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

	return {
		connections: map(sessions.history(loaded.data, guest), c => ({ ...c, ...describe_access_point(loaded.settings, c.ap) }))
	};
};

// Asks the access points to end connections. Returns those that may still exist
function end_connections(settings, connections, name) {
	let left;

	try {
		left = disconnect(settings, connections);
	}
	catch (e) {
		log('err', `${e.type}: ${e.message}`);
		left = connections;
	}

	for (let c in left)
		log('warning', `Guest ${name} may still be online: access point ${c.ap} did not disconnect ${c.device}`);

	return left;
}

// What is needed to disconnect a guest whose access has changed. Must be called under the lock, after
// the change: until then, the guest could log in
function find_connections(settings, guests, guest) {
	const data = sessions.collect(guests, settings.session_hours);

	return { settings, guest, ...sessions.possible_connections(data, guest, settings.session_hours, time()) };
}

// Returns how many devices may still be online, and until when at most. Which ones is only in the log, as
// hosts must not see it. Without the lock, as access points may take seconds to answer
function disconnect_guest(change) {
	const left = end_connections(change.settings, change.connections, change.guest.name);

	if (change.incomplete)
		log('warning', `Guest ${change.guest.name} may still be online: there were too many logins to remember all`);

	return {
		ok: true,
		still_online: length(uniq(map(left, c => c.device))) + (change.incomplete ? 1 : 0),
		until: min(change.guest.expires, time() + change.settings.session_hours * 3600)
	};
}

// Takes over the reports of the access points, and ends connections that must not exist
export function collect() {
	const found = server.with_lock(() => {
		const settings = store.load_settings();
		const guests = store.load_guests().guests;
		let unwanted;

		sessions.collect(guests, settings.session_hours, data => {
			unwanted = sessions.take_unwanted(data, guests, settings.session_hours, time());
		});

		return { settings, unwanted };
	});

	if (found.error)
		return found;

	end_connections(found.settings, found.unwanted, 'without access');

	return { ok: true };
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

		if (!server.is_started())
			return failure('stopped', 'The guest server is stopped');

		if (!is_expires(expires, time(), settings.max_days))
			return INVALID_EXPIRES;

		if (find_guest(guests, name))
			return failure('exists', 'There is already a guest with this name');

		const guest = { name, id: hexenc(random_bytes(8)), password: make_password(), expires, note };
		const problem = change_guests(settings, [ ...guests, guest ], () => store.save_guest(guest));

		if (problem)
			return problem;

		log('notice', `Guest ${name} added`);

		return { card: make_card(guest, settings) };
	});
};

export function extend_guest(name, expires) {
	if (!is_name(name))
		return INVALID_NAME;

	const change = server.with_lock(() => {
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

		log('notice', `End date of guest ${name} changed`);

		// A device that is online knows only the old end. It logs in again, and gets the new one
		return expires < before.expires ? find_connections(settings, guests, before) : { ok: true };
	});

	return change.connections ? disconnect_guest(change) : change;
};

export function remove_guest(name) {
	if (!is_name(name))
		return INVALID_NAME;

	const change = server.with_lock(() => {
		const settings = store.load_settings();
		const guests = store.load_guests().guests;
		const guest = find_guest(guests, name);

		if (!guest)
			return NOT_FOUND;

		const problem = change_guests(settings, filter(guests, guest => guest.name !== name),
			() => store.delete_guests([ name ]));

		if (problem)
			return problem;

		log('notice', `Guest ${name} removed`);

		// With the guest still in the list, as the connections would be deleted otherwise
		return find_connections(settings, guests, guest);
	});

	return change.connections ? disconnect_guest(change) : change;
};

export function get_card(name) {
	if (!is_name(name))
		return INVALID_NAME;

	return server.guard(() => {
		const guest = find_guest(store.load_guests().guests, name);

		return guest ? { card: make_card(guest, store.load_settings()) } : NOT_FOUND;
	});
};

// For hosts, too. What is wrong with the configuration is only in get_problems()
export function get_status() {
	return server.guard(() => {
		const settings = store.load_settings();
		const state = server.get_state();

		return {
			running: state.running,
			check: state.check,
			cert: state.cert,
			clock: state.clock,
			enabled: settings.enabled,
			now: time(),
			ssid: card_network(settings, store.load_networks()),
			router_is_ap: settings.router_is_ap,
			default_days: settings.default_days,
			max_days: settings.max_days
		};
	});
};

export function get_settings() {
	return server.guard(() => {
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
	});
};

export function get_secret() {
	return server.guard(() => ({ secret: store.load_settings().secret }));
};

// What keeps guests from logging in
export function get_problems() {
	const state = server.get_state();
	const problems = state.check === false ? [ { kind: 'config', message: state.message } ] : [];
	const loaded = load_connections();

	if (loaded.error)
		return length(problems) ? { problems } : loaded;

	if (loaded.settings.enabled)
		push(problems,
			...check_networks(loaded.settings, store.load_networks()),
			...check_log(loaded.settings, read_log(), loaded.data.good, time()));

	return { problems };
};

export function set_settings(input) {
	if (type(input) != 'object')
		return failure('invalid_settings', 'Settings are missing', { field: '' });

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

		settings.listen_addr = normalize_address(settings.listen_addr);

		if (exists(input, 'aps')) {
			if (type(input.aps) != 'array')
				return failure('invalid_settings', 'Must be a list', { field: 'aps' });

			settings.aps = map(input.aps, ap => {
				const known = is_id(ap?.id) && !used[ap.id] ? old[ap.id] : null;
				const id = known?.id ?? `ap_${hexenc(random_bytes(6))}`;

				used[id] = true;

				return {
					id,
					name: ap?.name ?? '',
					address: normalize_address(ap?.address),
					secret: (ap?.own_secret === true) ? (known?.secret ?? '') : ''
				};
			});
		}

		const save = () => store.save_settings(settings);
		let problem = check_settings(settings);

		// Logins would work, but PEAPhole could not disconnect devices. Settings by hand may still have it
		if (!problem && length(filter(settings.aps, ap => ap.address !== '' && ap.address === settings.listen_addr)))
			problem = { field: 'aps', message: 'This router does not belong in the list of other access points. Switch on router_is_ap instead', reason: 'is_router' };

		if (problem)
			return failure('invalid_settings', problem.message, problem);

		if (settings.enabled) {
			problem = server.check_certificate(settings) ??
				server.apply(settings, store.load_guests().guests, save);

			if (problem)
				return problem;
		}
		else {
			if (!save())
				return failure('save_failed', 'Cannot write the configuration');

			server.stop(true);
		}

		log('notice', 'Settings changed');

		return { ok: true };
	});
};

function apply_saved() {
	const settings = store.load_settings();

	if (!settings.enabled) {
		server.stop(true);
		return { ok: true };
	}

	const stored = store.load_guests();

	if (stored.invalid)
		log('warning', `${stored.invalid} invalid entries in /etc/config/peaphole_guests are left out`);

	const problem = server.apply(settings, stored.guests);

	if (problem)
		log('err', problem.message);

	return problem ?? { ok: true };
}

// Uses what is in UCI, for example after a change by hand
export function apply() {
	return server.with_lock(() => {
		try {
			return apply_saved();
		}
		catch (e) {
			// For example an error in the file. If the server runs, it goes on as before
			server.save_problem(e.message);
			log('err', e.message);

			return failure('internal', e.message);
		}
	});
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

			log('notice', `${length(names)} expired guests deleted`);
		}

		// A server that somebody has stopped stays stopped
		return server.is_started() ? apply_saved() : { ok: true };
	});
};

// Before the package is removed. Settings and guests contain passwords, so they do not stay behind
export function uninstall() {
	const crontab = '/etc/crontabs/root';
	const files = [ '/etc/config/peaphole', '/etc/config/peaphole.apk-new', '/etc/config/peaphole_guests' ];

	// First, so that nothing can keep them
	const delete_files = () => {
		for (let path in files)
			unlink(path);

		const text = readfile(crontab) ?? '';
		const lines = filter(split(text, '\n'), line => index(line, '/usr/libexec/peaphole ') < 0);

		if (trim(join('\n', lines)) == '')
			unlink(crontab);
		else if (join('\n', lines) !== text)
			writefile(crontab, join('\n', lines));

		server.stop();

		return { ok: true };
	};

	const result = server.with_lock(delete_files);

	if (result.error)
		server.guard(delete_files);

	system([ '/etc/init.d/cron', 'restart' ]);
	server.remove_run_directory();

	const left = filter(files, path => access(path));

	return length(left) ? failure('internal', `Cannot delete ${join(', ', left)}`) : result;
};
