// Ends connections at the access points. This router's own Wi-Fi is asked directly. Others get a
// Disconnect-Request (RFC 5176), the standard of all brands

'use strict';

import { connect } from 'ubus';
import { md5 } from 'digest';
import * as socket from 'socket';
import { find_access_point } from 'peaphole.access_points';
import { clean_text } from 'peaphole.sessions';

const DISCONNECT_REQUEST = 40;
const DISCONNECT_ACK = 41;
const DISCONNECT_NAK = 42;

const CALLING_STATION_ID = 31;
const ACCT_SESSION_ID = 44;
const EVENT_TIMESTAMP = 55;
const MESSAGE_AUTHENTICATOR = 80;
const ERROR_CAUSE = 101;

const SESSION_NOT_FOUND = 503;

// An access point that does not answer must not keep the page waiting for long
const TRIES = 2;
const TIMEOUT = 1000;
const POLL = 50;
const HEADER = 20;

// "Disassociated because the access point is unable to handle all stations", as LuCI does it
const REASON = 5;

function repeat(text, count) {
	let result = '';

	while (count-- > 0)
		result += text;

	return result;
}

// A whole number as bytes, the highest first
function bytes(value, count) {
	let result = '';

	for (let i = count - 1; i >= 0; i--)
		result += chr((value >> (i * 8)) & 0xff);

	return result;
}

function read_number(text, start, count) {
	let value = 0;

	for (let i = 0; i < count; i++)
		value = value * 256 + ord(text, start + i);

	return value;
}

function digest(text) {
	return hexdec(md5(text));
}

// HMAC-MD5 (RFC 2104). A shared secret has at most 64 characters, which is the size of a block
function hmac(key, text) {
	const padded = key + repeat(chr(0), 64 - length(key));
	let inner = '', outer = '';

	for (let i = 0; i < 64; i++) {
		inner += chr(ord(padded, i) ^ 0x36);
		outer += chr(ord(padded, i) ^ 0x5c);
	}

	return digest(outer + digest(inner + text));
}

function attribute(type, value) {
	return chr(type) + chr(length(value) + 2) + value;
}

export function make_request(id, connection, secret, now) {
	const mac = match(connection.device, /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/);
	let attributes = '';

	if (connection.device !== '')
		attributes += attribute(CALLING_STATION_ID, mac ? uc(replace(connection.device, /:/g, '-')) : connection.device);

	// Longer ones are cut off when they are stored
	if (length(connection.id) && length(connection.id) < 128)
		attributes += attribute(ACCT_SESSION_ID, hexdec(connection.id));

	attributes += attribute(EVENT_TIMESTAMP, bytes(now, 4));

	const head = chr(DISCONNECT_REQUEST) + chr(id) + bytes(HEADER + length(attributes) + 18, 2);
	const empty = repeat(chr(0), 16);
	const check = hmac(secret, head + empty + attributes + attribute(MESSAGE_AUTHENTICATOR, empty));

	attributes += attribute(MESSAGE_AUTHENTICATOR, check);

	const authenticator = digest(head + empty + attributes + secret);

	return { id, authenticator, secret, packet: head + authenticator + attributes };
};

// Returns whether the device is offline now, or nothing if this is not a genuine answer
export function read_answer(request, answer) {
	const size = length(answer) >= HEADER ? read_number(answer, 2, 2) : 0;

	if (size < HEADER || size > length(answer) || ord(answer, 1) != request.id)
		return;

	const attributes = substr(answer, HEADER, size - HEADER);

	if (digest(substr(answer, 0, 4) + request.authenticator + attributes + request.secret) !== substr(answer, 4, 16))
		return;

	if (ord(answer, 0) == DISCONNECT_ACK)
		return true;

	if (ord(answer, 0) != DISCONNECT_NAK)
		return;

	for (let i = 0; i + 2 <= length(attributes) && ord(attributes, i + 1) >= 2; i += ord(attributes, i + 1))
		if (ord(attributes, i) == ERROR_CAUSE && ord(attributes, i + 1) == 6 && i + 6 <= length(attributes))
			return read_number(attributes, i + 2, 4) == SESSION_NOT_FOUND;

	return false;
};

function open_socket(address, port, source) {
	const family = index(address, ':') >= 0 ? socket.AF_INET6 : socket.AF_INET;
	const udp = socket.create(family, socket.SOCK_DGRAM | socket.SOCK_CLOEXEC | socket.SOCK_NONBLOCK);

	// Access points accept the request only from the address of their server
	if (udp?.bind({ address: source, port: 0 }) && udp.connect({ address, port }))
		return udp;

	udp?.close();
}

// Asks all access points at the same time. Returns the connections that may still exist
function disconnect_remote(settings, connections) {
	const failed = [];
	let waiting = [];

	for (let i, connection in connections) {
		const ap = find_access_point(settings, connection.ap);
		const udp = ap && open_socket(connection.ap, settings.disconnect_port, settings.listen_addr);

		if (udp)
			push(waiting, { connection, udp, request: make_request(i % 256, connection, ap.secret, time()) });
		else
			push(failed, connection);
	}

	for (let i = 0; i < TRIES && length(waiting); i++) {
		for (let item in waiting)
			item.udp.send(item.request.packet);

		const started = clock(true);
		let left = TIMEOUT;

		while (left > 0 && length(waiting)) {
			const ready = socket.poll(left, ...map(waiting, item => [ item.udp, socket.POLLIN ]));

			for (let j, item in waiting) {
				if (!ready?.[j]?.[1])
					continue;

				const answer = item.udp.recv(4096);

				// Without an answer, nothing listens there
				item.result = answer == null ? false : read_answer(item.request, answer);

				if (item.result === false)
					push(failed, item.connection);
			}

			for (let item in filter(waiting, item => item.result != null))
				item.udp.close();

			waiting = filter(waiting, item => item.result == null);

			const now = clock(true);

			left = TIMEOUT - (now[0] - started[0]) * 1000 - int((now[1] - started[1]) / 1000000);
		}
	}

	for (let item in waiting) {
		item.udp.close();
		push(failed, item.connection);
	}

	return failed;
}

// The Wi-Fi service may remember the keys of a device, which then comes back without a login. It cannot
// answer here, as it runs as another user
function forget_keys(name) {
	const unix = socket.create(socket.AF_UNIX, socket.SOCK_DGRAM | socket.SOCK_CLOEXEC | socket.SOCK_NONBLOCK);

	if (unix?.connect(`/var/run/hostapd/${substr(name, length('hostapd.'))}`))
		unix.send('PMKSA_FLUSH');

	unix?.close();
}

// Returns the connections that still exist
function disconnect_local(connections) {
	if (!length(connections))
		return [];

	const ubus = connect();
	const radios = {};

	for (let name in ubus?.list() ?? []) {
		const ssid = index(name, 'hostapd.') == 0 ? ubus.call(name, 'get_status')?.ssid : null;

		// In the same form as in the reports
		if (ssid != null)
			radios[name] = clean_text(hexenc(ssid));
	}

	// Without the Wi-Fi service, nothing is known
	if (!length(radios))
		return connections;

	// The device may also use another network of this router, which is not the guests' one
	const used = connection => filter(keys(radios), name =>
		connection.network === '' || radios[name] === connection.network);
	const get_client = (name, connection) => ubus.call(name, 'get_clients')?.clients?.[connection.device];
	const flushed = {};
	let left = connections;

	for (let waited = 0; waited < TIMEOUT; waited += POLL) {
		left = filter(left, connection => {
			let exists = false;

			for (let name in used(connection)) {
				if (!flushed[name]) {
					forget_keys(name);
					flushed[name] = true;
				}

				const client = get_client(name, connection);

				// At first also one that is still about to log in
				if (!client || (waited && !client.authorized))
					continue;

				ubus.call(name, 'del_client', { addr: connection.device, reason: REASON, deauth: true, ban_time: 0 });
				exists = true;
			}

			return exists;
		});

		if (!length(left))
			break;

		sleep(POLL);
	}

	return left;
}

export function disconnect(settings, connections) {
	const is_local = connection => find_access_point(settings, connection.ap)?.router;

	return [
		...disconnect_local(filter(connections, is_local)),
		...disconnect_remote(settings, filter(connections, connection => !is_local(connection)))
	];
};
