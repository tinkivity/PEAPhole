// Who is connected, and since when. The guest server writes a line for every login and every report
// of an access point. This turns the lines into connections. Everything is only in memory

'use strict';

import * as fs from 'fs';
import { RUN, log } from 'peaphole.common';

const EVENTS = `${RUN}/events`;
const STORE = `${RUN}/sessions.json`;
const LEASES = '/tmp/dhcp.leases';
const FIELDS = 15;
// Reading more would block LuCI for too long. The collector does not let the file get that large
const MAX_READ = 256 * 1024;

const MAX_AGE = 30 * 86400;
const MAX_CONNECTIONS = 1000;
const MAX_PER_GUEST = 100;
// Connections that may still exist
const MAX_LIVE_PER_GUEST = 200;
const MAX_STRAYS = 50;
const MAX_REFUSED_PER_GUEST = 20;
// Refused logins of one device within this time are counted as one entry
const SAME_ATTEMPT = 600;
// The report about a connection arrives this soon after the login
const SAME_LOGIN = 120;

// Access points are asked to report this often, in seconds
export const REPORT_INTERVAL = 300;
const SILENCE = 3 * REPORT_INTERVAL;
// The clock was set, and did not only drift
const CLOCK_JUMP = 60;

// Tells apart two guests who have the same name one after the other
export function guest_key(guest) {
	return `${guest.name}/${guest.id}`;
};

export function empty() {
	// updating: access points that send updates
	// good:     when each access point sent the last message
	// boot:     when the router started, which changes when its clock is set
	// dropped:  when a connection was left out that may still exist, for each guest
	// strays:   connections of guests who do not exist anymore
	return { reports: false, updating: {}, good: {}, boot: 0, dropped: {}, strays: [], connections: [] };
};

function number(text) {
	return match(text, /^[0-9]+$/) && length(text) <= 10 ? int(text) : 0;
}

function is_utf8(text) {
	let expected = 0;

	for (let i = 0; i < length(text); i++) {
		const c = ord(text, i);

		if (expected ? (c & 0xc0) != 0x80 : (c >= 0x80 && (c < 0xc2 || c > 0xf4)))
			return false;

		expected = expected ? expected - 1 : (c >= 0xf0) ? 3 : (c >= 0xe0) ? 2 : (c >= 0xc2) ? 1 : 0;
	}

	return !expected;
}

// Text from outside, which is hexadecimal in the file. It can contain anything
export function clean_text(hex) {
	const text = substr(hexdec(hex) ?? '', 0, 64);

	if (match(text, /^[ -~]*$/)?.[0] === text)
		return text;

	const utf8 = is_utf8(text);
	let result = '';

	for (let i = 0; i < length(text); i++) {
		const c = ord(text, i);

		result += (c < 32 || c == 127 || (c > 127 && !utf8)) ? '?' : chr(c);
	}

	return result;
};

// The formats differ: B2-DB-78-11-FE-76, b2db.7811.fe76, ...
export function device_address(text) {
	const digits = lc(replace(text, /[^0-9A-Fa-f]/g, ''));

	return length(digits) == 12 ? join(':', map([ 0, 2, 4, 6, 8, 10 ], i => substr(digits, i, 2))) : text;
};

// "02-00-00-00-00-00:Example Guest" has the address of the radio and the name of the network, which can
// have colons, too
function network_name(text) {
	const address = match(text, /^([0-9A-Fa-f][0-9A-Fa-f][.:-]?){5}[0-9A-Fa-f][0-9A-Fa-f]:/)?.[0];

	return address ? substr(text, length(address)) : '';
}

function is_online(connection) {
	return connection.kind == 'session' && !connection.end;
}

function parse(f, time) {
	const radio = clean_text(f[5]);

	return {
		time: time - (number(f[13]) < 3600 ? number(f[13]) : 0),
		type: f[1],
		device: device_address(clean_text(f[4])),
		radio,
		network: network_name(radio),
		ap: f[6],
		id: substr(f[7], 0, 128),
		seconds: number(f[8]),
		received: number(f[10]) * 0x100000000 + number(f[9]),
		sent: number(f[12]) * 0x100000000 + number(f[11]),
		reason: index(hexdec(f[14]) ?? '', 'xpired') >= 0 ? 'expired' : 'password'
	};
}

function device_key(c) {
	return `${c.guest}\t${c.device}`;
}

function ap_key(c) {
	return `${device_key(c)}\t${c.ap}`;
}

function index_open(found, c) {
	found.open[c.ap] ??= {};
	found.open[c.ap][c.radio] ??= [];
	push(found.open[c.ap][c.radio], c);
}

function index_connection(found, c) {
	found.any[device_key(c)] = c;

	if (c.kind == 'refused')
		return;

	found.last[ap_key(c)] = c;

	if (c.kind == 'session') {
		found.ids[`${ap_key(c)}\t${c.id}`] = c;

		if (!c.end || c.silent)
			index_open(found, c);
	}
}

// Finds connections without a search through all of them. "any" has the last entry of a device, "last"
// the last one at an access point that is not a refused login, "ids" the sessions, and "open" the
// sessions of each radio that have not ended
function make_index(connections) {
	const found = { any: {}, last: {}, ids: {}, open: {} };

	for (let c in connections)
		index_connection(found, c);

	return found;
}

function add(data, found, event, more) {
	const connection = {
		guest: event.guest, device: event.device, ap: event.ap, radio: event.radio, network: event.network,
		start: event.time, seen: event.time, ...more
	};

	push(data.connections, connection);
	index_connection(found, connection);
}

function apply_login(data, found, event, session_hours) {
	const known = found.last[ap_key(event)];

	// A device logs in again from time to time while it is connected
	if (known && (known.kind == 'login' ? event.time - known.seen < session_hours * 3600 + SILENCE : !known.end))
		known.seen = max(known.seen, event.time);
	else
		add(data, found, event, { kind: 'login' });
}

function apply_refusal(data, found, event) {
	const known = found.any[device_key(event)];

	if (known?.kind == 'refused' && known.reason == event.reason && event.time - known.seen < SAME_ATTEMPT) {
		known.seen = event.time;
		known.count++;
	}
	else {
		add(data, found, event, { kind: 'refused', reason: event.reason, count: 1 });
	}
}

function apply_report(data, found, event) {
	const start = event.time - event.seconds;
	let session = found.ids[`${ap_key(event)}\t${event.id}`];

	if (!session) {
		// The login itself was noted a moment before
		const login = found.last[ap_key(event)];

		if (login?.kind == 'login' && start - login.seen < SAME_LOGIN) {
			session = login;
			session.kind = 'session';
			session.id = event.id;
			session.radio = event.radio;
			session.network = event.network;
			session.start = start;
			index_connection(found, session);
		}
		else {
			add(data, found, event, { kind: 'session', id: event.id, start });
			session = found.last[ap_key(event)];
		}
	}

	session.seen = max(session.seen, event.time);

	if (event.type == 'Start')
		return;

	session.sent = event.sent;
	session.received = event.received;

	if (event.type == 'Stop') {
		session.end = event.time;
		session.stopped = true;
		delete session.silent;
	}
	else if (!session.stopped) {
		data.updating[event.ap] = true;

		// It was silent for too long before
		if (session.end) {
			delete session.end;
			delete session.silent;
			index_open(found, session);
		}
	}
}

// The access point starts or stops, so nobody is connected to it. It may have several radios, and
// reports each one
function apply_restart(found, event) {
	const radios = found.open[event.ap] ?? {};

	for (let radio in (event.radio === '' ? keys(radios) : [ event.radio ])) {
		for (let c in radios[radio] ?? []) {
			if (!c.end || c.silent) {
				c.end = c.seen;
				delete c.silent;
			}
		}

		delete radios[radio];
	}
}

// An access point reports a guest who was removed
function apply_stray(data, event) {
	data.strays = filter(data.strays, c => c.device !== event.device || c.ap !== event.ap);

	if (event.type != 'Stop' && length(data.strays) < MAX_STRAYS)
		push(data.strays, { device: event.device, ap: event.ap, network: event.network, id: event.id });
}

export function apply_events(data, text, guests, session_hours, fix_time) {
	const by_class = {};
	const by_name = {};
	const found = make_index(data.connections);

	for (let guest in guests) {
		const key = guest_key(guest);

		by_class[hexenc(key)] = key;
		by_name[guest.name] = key;
	}

	for (let line in split(text, '\n')) {
		const f = split(line, '\t');

		if (length(f) != FIELDS)
			continue;

		const ap = f[6];
		const time = fix_time ? fix_time(number(f[0])) : number(f[0]);

		data.good[ap] = max(data.good[ap] ?? 0, time);

		const report = f[1] in [ 'Start', 'Interim-Update', 'Stop' ];

		if (report)
			data.reports = true;

		if (f[1] in [ 'Accounting-On', 'Accounting-Off' ]) {
			data.reports = true;
			apply_restart(found, parse(f, time));
			continue;
		}

		// Some access points may not repeat the class
		const guest = f[2] === '' ? by_name[hexdec(f[3]) ?? ''] : by_class[lc(f[2])];

		if (!guest) {
			if (report && f[2] !== '')
				apply_stray(data, parse(f, time));

			continue;
		}

		const event = { ...parse(f, time), guest };

		if (report)
			apply_report(data, found, event);
		else if (event.type == 'Access-Accept')
			apply_login(data, found, event, session_hours);
		else if (event.type == 'Access-Reject')
			apply_refusal(data, found, event);
	}
};

// After a start, the clock may be wrong until it is synchronized. Moves the times from before, and
// returns a function that does the same for new events. "boot" is when the router started, according
// to the clock now
export function adjust_clock(data, boot, now) {
	const jump = data.boot ? boot - data.boot : 0;
	const set = max(jump, -jump) > CLOCK_JUMP;

	if (set) {
		for (let c in data.connections)
			for (let name in [ 'start', 'seen', 'end', 'asked' ])
				if (c[name])
					c[name] += jump;

		for (let times in [ data.good, data.dropped ])
			for (let key in times)
				times[key] += jump;
	}

	if (set || !data.boot)
		data.boot = boot;

	return time => {
		if (set && (time < boot || time > now + CLOCK_JUMP))
			time += jump;

		// Nothing was written before the start, or in the future
		return min(max(time, boot), now);
	};
};

// Whether the device may still be there. An access point that does not report anymore, or never did, is
// certain only at the end of the session, when the device must log in again
function may_exist(c, session_hours, now) {
	return is_online(c) || ((c.kind == 'login' || c.silent) && now - c.seen < session_hours * 3600);
}

// Ends connections that nobody reports anymore, and deletes what is old or too much. Returns whether
// anything has changed. Without new events, the limits cannot be reached
export function clean(data, guests, session_hours, now, has_events) {
	const valid = {};
	let changed = false;

	for (let guest in guests)
		valid[guest_key(guest)] = true;

	for (let c in data.connections) {
		// Without updates, only the end of the session is certain
		const silence = data.updating[c.ap] ? SILENCE : session_hours * 3600 + SILENCE;

		if (is_online(c) && now - c.seen > silence) {
			c.end = c.seen;
			c.silent = true;
			changed = true;
		}
	}

	const good = filter(data.connections, c => valid[c.guest] && now - c.seen <= MAX_AGE);

	for (let key in keys(data.dropped))
		if (!valid[key])
			delete data.dropped[key];

	if (!has_events && length(good) == length(data.connections))
		return changed;

	// What may still exist is kept first, and then the newest
	const by_time = sort(good, (a, b) => b.seen - a.seen);
	const lists = [ [], [], [] ];

	for (let c in by_time)
		push(lists[may_exist(c, session_hours, now) ? 0 : c.kind == 'refused' ? 2 : 1], c);

	const kept = [];

	for (let i, limit in [ MAX_LIVE_PER_GUEST, MAX_PER_GUEST, MAX_REFUSED_PER_GUEST ]) {
		const count = {};

		for (let c in lists[i]) {
			count[c.guest] = (count[c.guest] ?? 0) + 1;

			if (count[c.guest] <= limit && length(kept) < MAX_CONNECTIONS)
				push(kept, c);
			else if (i == 0)
				data.dropped[c.guest] = max(data.dropped[c.guest] ?? 0, c.seen);
		}
	}

	// The events rely on this order
	data.connections = sort(kept, (a, b) => a.seen - b.seen);

	return true;
};

function load() {
	try {
		return { ...empty(), ...json(fs.readfile(STORE)) };
	}
	catch (e) {
		return empty();
	}
}

function save(data) {
	const file = fs.open(`${STORE}.new`, 'w', 0600);
	const text = sprintf('%J', data);

	if (file?.write(text) == length(text) && file.close())
		fs.rename(`${STORE}.new`, STORE);
}

// Takes the new lines away from the guest server, which then starts a new file
function take_events() {
	const file = fs.open(EVENTS, 'r');

	if (!file)
		return '';

	fs.unlink(EVENTS);
	// It may just be writing a line
	sleep(20);

	const size = fs.stat(`/proc/self/fd/${file.fileno()}`)?.size ?? 0;

	if (size > MAX_READ) {
		file.seek(size - MAX_READ);
		log('warning', 'Too many reports of access points. The oldest are left out');
	}

	const text = file.read('all');

	file.close();

	return text ?? '';
}

// Must be called under the lock. "more" can change the data before it is saved
export function collect(guests, session_hours, more) {
	const data = load();
	const now = time();
	const old_boot = data.boot;
	const fix_time = adjust_clock(data, now - clock(true)[0], now);
	const text = take_events();

	apply_events(data, text, guests, session_hours, fix_time);

	const changed = clean(data, guests, session_hours, now, text !== '');

	more?.(data);

	if (changed || more || text !== '' || data.boot != old_boot)
		save(data);

	return data;
};

// The connections of a guest that may exist, also those that an access point does not report.
// "incomplete" says that there may be more
export function possible_connections(data, guest, session_hours, now) {
	const key = guest_key(guest);

	return {
		connections: filter(data.connections, c => c.guest === key && may_exist(c, session_hours, now)),
		incomplete: now - (data.dropped[key] ?? 0) < session_hours * 3600
	};
};

// Connections that must not exist: of guests who were removed, and after the end date. Usually, the access
// point has ended them. But it may have refused that, or the clock was wrong at the login. Every
// connection is returned again only after a new sign of it
export function take_unwanted(data, guests, session_hours, now) {
	const expires = {};
	const found = data.strays;

	data.strays = [];

	for (let guest in guests)
		expires[guest_key(guest)] = guest.expires;

	for (let c in data.connections) {
		if (may_exist(c, session_hours, now) && c.seen > expires[c.guest] + SAME_LOGIN && c.asked != c.seen) {
			c.asked = c.seen;
			push(found, c);
		}
	}

	return found;
};

// For the list: how many devices of each guest are online, and when the guest was seen last
export function summarize(data) {
	const devices = {};
	const result = {};

	for (let c in data.connections) {
		if (c.kind == 'refused')
			continue;

		result[c.guest] ??= { online: 0, last_seen: 0 };
		result[c.guest].last_seen = max(result[c.guest].last_seen, c.end ?? c.seen);

		if (is_online(c) && !devices[device_key(c)]) {
			devices[device_key(c)] = true;
			result[c.guest].online++;
		}
	}

	return result;
};

export const NEVER_SEEN = { online: 0, last_seen: 0 };

// Device names from the DHCP server of the router
function load_names() {
	const names = {};

	for (let line in split(fs.readfile(LEASES) ?? '', '\n')) {
		const f = split(line, ' ');

		if (length(f) >= 4 && f[3] != '*')
			names[lc(f[1])] = f[3];
	}

	return names;
}

// All entries of a guest, the newest first
export function history(data, guest) {
	const key = guest_key(guest);
	const names = load_names();

	return map(sort(filter(data.connections, c => c.guest === key), (a, b) => b.start - a.start), c => ({
		kind: c.kind,
		start: c.start,
		end: is_online(c) ? 0 : (c.end ?? c.seen),
		device: c.device,
		device_name: names[c.device] ?? '',
		ap: c.ap,
		network: c.network,
		// As the device sees it. A string, as ubus has only numbers up to 32 bits
		downloaded: `${c.sent ?? 0}`,
		uploaded: `${c.received ?? 0}`,
		reason: c.reason ?? '',
		count: c.count ?? 1
	}));
};
