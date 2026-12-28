// Who is connected, and since when. The guest server writes a line for every login and every report
// of an access point. This turns the lines into connections. Everything is only in memory

'use strict';

import * as fs from 'fs';

const EVENTS = '/var/run/peaphole/events';
const STORE = '/var/run/peaphole/sessions.json';
const LEASES = '/tmp/dhcp.leases';
const FIELDS = 15;
const MAX_READ = 4 * 1024 * 1024;

const MAX_AGE = 30 * 86400;
const MAX_CONNECTIONS = 2000;
const MAX_PER_GUEST = 100;
const MAX_REFUSED_PER_GUEST = 20;
// Refused logins of one device within this time are counted as one entry
const SAME_ATTEMPT = 600;
// The report about a connection arrives this soon after the login
const SAME_LOGIN = 120;

// Access points are asked to report this often, in seconds
export const REPORT_INTERVAL = 300;
const SILENCE = 3 * REPORT_INTERVAL;

// Tells apart two guests who have the same name one after the other
export function guest_key(guest) {
	return `${guest.name}/${guest.id}`;
};

export function empty() {
	// "good" has the time of the last message of each access point
	return { reports: false, updating: {}, good: {}, connections: [] };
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

// "02-00-00-00-00-00:Example Guest" has the address of the radio and the name of the network
function network_name(text) {
	const found = match(text, /^[0-9A-Fa-f.:-]*[0-9A-Fa-f]:(.*)$/);

	return found ? found[1] : '';
}

function parse(line) {
	const f = split(line, '\t');

	if (length(f) != FIELDS)
		return;

	const radio = clean_text(f[5]);

	return {
		time: number(f[0]) - (number(f[13]) < 3600 ? number(f[13]) : 0),
		type: f[1],
		guest: lc(f[2]),
		user: hexdec(f[3]) ?? '',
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

function find_last(connections, test) {
	for (let i = length(connections) - 1; i >= 0; i--)
		if (test(connections[i]))
			return connections[i];
}

function add(data, event, more) {
	const connection = {
		guest: event.guest, device: event.device, ap: event.ap, radio: event.radio, network: event.network,
		start: event.time, seen: event.time, ...(more ?? {})
	};

	push(data.connections, connection);

	return connection;
}

function apply_login(data, event) {
	const known = find_last(data.connections, c => c.guest === event.guest && c.device === event.device && c.kind != 'refused');

	// A device logs in again from time to time while it is connected
	if (known?.kind == 'session' && !known.end)
		known.seen = max(known.seen, event.time);
	else
		add(data, event, { kind: 'login' });
}

function apply_refusal(data, event) {
	const known = find_last(data.connections, c => c.guest === event.guest && c.device === event.device);

	if (known?.kind == 'refused' && known.reason == event.reason && event.time - known.seen < SAME_ATTEMPT) {
		known.seen = event.time;
		known.count++;
	}
	else {
		add(data, event, { kind: 'refused', reason: event.reason, count: 1 });
	}
}

function apply_report(data, event) {
	let session = find_last(data.connections, c => c.kind == 'session' && c.id === event.id &&
		c.ap === event.ap && c.device === event.device && c.guest === event.guest);

	if (!session) {
		// The login itself was noted a moment before
		session = find_last(data.connections, c => c.kind == 'login' && c.guest === event.guest &&
			c.device === event.device && c.ap === event.ap && event.time - event.seconds - c.start < SAME_LOGIN);
		session ??= add(data, event);
		session.kind = 'session';
		session.id = event.id;
		session.radio = event.radio;
		session.network = event.network;
		session.start = event.time - event.seconds;
	}

	session.seen = max(session.seen, event.time);

	if (event.type == 'Start')
		return;

	session.sent = event.sent;
	session.received = event.received;

	if (event.type == 'Stop') {
		session.end = event.time;
		session.stopped = true;
	}
	else if (!session.stopped) {
		// Also if it was silent for too long before
		delete session.end;
		data.updating[event.ap] = true;
	}
}

// The access point starts or stops, so nobody is connected to it. It may have several radios, and
// reports each one
function apply_restart(data, event) {
	for (let c in data.connections)
		if (c.kind == 'session' && !c.end && c.ap === event.ap && (event.radio === '' || c.radio === event.radio))
			c.end = c.seen;
}

export function apply_events(data, text, guests) {
	const by_class = {};
	const by_name = {};

	for (let guest in guests) {
		const key = guest_key(guest);

		by_class[hexenc(key)] = key;
		by_name[guest.name] = key;
	}

	for (let line in split(text, '\n')) {
		const event = parse(line);

		if (!event)
			continue;

		data.good[event.ap] = max(data.good[event.ap] ?? 0, number(split(line, '\t', 2)[0]));

		const report = event.type in [ 'Start', 'Interim-Update', 'Stop' ];

		if (report)
			data.reports = true;

		if (event.type in [ 'Accounting-On', 'Accounting-Off' ]) {
			data.reports = true;
			apply_restart(data, event);
			continue;
		}

		// Some access points may not repeat the class
		event.guest = event.guest === '' ? by_name[event.user] : by_class[event.guest];

		if (!event.guest)
			continue;

		if (report)
			apply_report(data, event);
		else if (event.type == 'Access-Accept')
			apply_login(data, event);
		else if (event.type == 'Access-Reject')
			apply_refusal(data, event);
	}
};

// Ends connections that nobody reports anymore, and deletes what is old or too much
export function clean(data, guests, session_hours, now) {
	const valid = {};
	const total = {};
	const refused = {};
	const kept = [];

	for (let guest in guests)
		valid[guest_key(guest)] = true;

	for (let c in data.connections) {
		// Without updates, only the end of the session is certain: the device must log in again then
		const silence = data.updating[c.ap] ? SILENCE : session_hours * 3600 + SILENCE;

		if (c.kind == 'session' && !c.end && now - c.seen > silence)
			c.end = c.seen;
	}

	// The newest first, as they are kept
	for (let c in sort(data.connections, (a, b) => b.seen - a.seen)) {
		if (!valid[c.guest] || now - c.seen > MAX_AGE || length(kept) >= MAX_CONNECTIONS)
			continue;

		const counter = c.kind == 'refused' ? refused : total;

		counter[c.guest] = (counter[c.guest] ?? 0) + 1;

		if (counter[c.guest] <= (c.kind == 'refused' ? MAX_REFUSED_PER_GUEST : MAX_PER_GUEST))
			push(kept, c);
	}

	data.connections = reverse(kept);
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

	if (size > MAX_READ)
		file.seek(size - MAX_READ);

	const text = file.read('all');

	file.close();

	return text ?? '';
}

// Must be called under the lock
export function collect(guests, session_hours) {
	const data = load();
	const before = sprintf('%J', data);

	apply_events(data, take_events(), guests);
	clean(data, guests, session_hours, time());

	if (sprintf('%J', data) !== before)
		save(data);

	return data;
};

function is_online(connection) {
	return connection.kind == 'session' && !connection.end;
}

// The connections of a guest that may exist, also those that an access point does not report
export function possible_connections(data, guest, session_hours, now) {
	const key = guest_key(guest);

	return filter(data.connections, c => c.guest === key &&
		(is_online(c) || (c.kind == 'login' && now - c.seen < session_hours * 3600)));
};

// For the list: how many devices are online, and when the guest was seen last
export function summary(data, guest) {
	const key = guest_key(guest);
	const devices = {};
	let last_seen = 0;

	for (let c in data.connections) {
		if (c.guest !== key || c.kind == 'refused')
			continue;

		last_seen = max(last_seen, c.end ?? c.seen);

		if (is_online(c))
			devices[c.device] = true;
	}

	return { online: length(devices), last_seen };
};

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
