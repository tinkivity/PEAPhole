// Unit tests of the input rules and the password generator. Runs on a router, needs no server

'use strict';

import * as v from 'peaphole.validate';
import * as a from 'peaphole.access_points';
import { make_request, read_answer } from 'peaphole.disconnect';
import { make_password } from 'peaphole.api';
import { find_errors, quote } from 'peaphole.server';
import * as s from 'peaphole.sessions';

let failed = 0;

function check(what, actual, expected) {
	if (actual !== expected) {
		printf('FAILED: %s: %J instead of %J\n', what, actual, expected);
		failed++;
	}
}

function check_all(what, rule, good, bad) {
	for (let value in good)
		check(sprintf('%s(%J)', what, value), rule(value), true);

	for (let value in bad)
		check(sprintf('%s(%J)', what, value), rule(value), false);
}

const LONG = 'abcdefghijklmnopqrstuvwxyz012345';

check_all('is_name', v.is_name,
	[ 'a', 'exampleguest', 'example.guest_2-b', LONG, '..', '0' ],
	[ '', 'ExampleGuest', 'DEFAULT', '$INCLUDE x', '$include', 'a b', 'a"b', "a'b", 'a\nb', 'a\n', '\na', 'abc\nDEFAULT',
	  'a\tb', 'a#b', 'a,b', 'a\\b', '<b>x</b>', 'ä', LONG + 'x', 'a\0b', 5, null, true, [ 'a' ], {} ]);

check_all('is_note', v.is_note, [ '', 'Friend of Example, room 2 <b>', 'Größe' ], [ 'a\nb', 'a\x7f', 'a\0', 5, null ]);

check_all('is_password', v.is_password, [ 'acid-acorn-acre-acts-afar' ],
	[ '', 'short', "acid-acorn'-acre", 'acid acorn acre', 'acid-acorn\nacre', 'acid-%{User-Name}' ]);

check_all('is_address', v.is_address, [ '192.0.2.1', '0.0.0.0', '::', '2001:db8::1' ],
	[ '', '192.0.2', '192.0.2.256', '192.0.2.1 ', '192.0.2.1\n}', '192.0.2.0/24', 'radius.example.org', '2001:db8::1%br-lan', null ]);

check_all('is_subnet', v.is_subnet, [ '192.0.2.1', '192.0.2.0/24', '192.0.2.1/32', '2001:db8::/64', '2001:db8::1/128' ],
	[ '192.0.2.0/0', '192.0.2.0/33', '192.0.2.0/', '192.0.2.0/24/1', '192.0.2.0/-1', '2001:db8::/129', '/24', '192.0.2.0/2\n4' ]);

for (let address, expected in {
	'192.0.2.1': '192.0.2.1', '192.0.2.77/24': '192.0.2.0/24', '192.0.2.77/25': '192.0.2.0/25', '192.0.2.200/25': '192.0.2.128/25',
	'192.0.2.1/32': '192.0.2.1', '2001:DB8:0::1': '2001:db8::1', '2001:db8:ffff::1/33': '2001:db8:8000::/33', '2001:db8::1/128': '2001:db8::1',
	'router': 'router', '192.0.2.1/33': '192.0.2.1/33', '': ''
})
	check(`address ${address}`, v.normalize_address(address), expected);

check('address of another type', v.normalize_address(null), null);

check_all('is_secret', v.is_secret, [ '0123456789abcdef', '!#%&()*+,-./:;<=>?@[]^_{|}~' ],
	[ '0123456789abcde', '0123456789 abcdef', '0123456789abcdef"', "0123456789abcdef'", '0123456789abcdef\\',
	  '0123456789abcdef`', '${raddbdir}0123456789', '0123456789abcdef\n', '0123456789abcdefä',
	  LONG + LONG + 'x', null ]);

check_all('is_path', v.is_path, [ '/etc/peaphole/server.pem' ],
	[ '', 'server.pem', '/etc/a b', '/etc/a"b', '/etc/a\\b', '/etc/a\n/b', '/etc/${x}', '/etc/$(x)' ]);

check('expires in the past', v.is_expires(999, 1000, 90), false);
check('expires now', v.is_expires(1000, 1000, 90), false);
check('expires after now', v.is_expires(1001, 1000, 90), true);
check('expires on the last day', v.is_expires(1000 + 91 * 86400, 1000, 90), true);
check('expires too late', v.is_expires(1001 + 91 * 86400, 1000, 90), false);
check('expires as text', v.is_expires('1001', 1000, 90), false);

const settings = {
	enabled: true, ssid: 'Example Guest', listen_addr: '192.0.2.1', listen_port: 1822, acct_port: 1823, disconnect_port: 3799,
	cert: '/a', key: '/b', ca: '/c', default_days: 7, max_days: 90, session_hours: 8, retention_days: 30,
	secret: '0123456789abcdef', router_is_ap: false, router_name: '',
	aps: [ { id: 'a', name: 'Office', address: '192.0.2.2', secret: '' } ]
};
const ap = settings.aps[0];

check('good settings', v.check_settings(settings), null);
check('empty settings, off', v.check_settings({
	...settings, enabled: false, ssid: '', listen_addr: '', secret: '', cert: '', key: '', ca: '', aps: [] }), null);
check('no name for the cards', v.check_settings({ ...settings, ssid: '' }), null);
check('only this router', v.check_settings({ ...settings, router_is_ap: true, aps: [] }), null);
check('this router, and others', v.check_settings({ ...settings, router_is_ap: true }), null);
check('this router twice', v.check_settings({ ...settings, router_is_ap: true, aps: [ { ...ap, address: '192.0.2.1' } ] })?.field, 'aps');

for (let bad in [
	{ enabled: 1 }, { enabled: 'true' }, { secret: '' }, { secret: 'short' }, { secret: null }, { router_is_ap: 1 }, { router_name: 'a\nb' },
	{ ssid: LONG + 'x' }, { ssid: 'a\nb' }, { ssid: null },
	{ listen_addr: '' }, { listen_addr: 'router' }, { listen_port: 0 }, { listen_port: 65536 }, { listen_port: '1822' },
	{ listen_addr: '0.0.0.0', router_is_ap: true }, { listen_addr: '::', router_is_ap: true },
	{ aps: [ { ...ap, address: '0.0.0.0' } ] }, { aps: [ { ...ap, address: '::/1' } ] },
	{ disconnect_port: 0 }, { acct_port: 0 }, { acct_port: 1822 }, { acct_port: '1823' },
	{ cert: '' }, { key: 'b' }, { ca: '/c d' }, { default_days: 91 }, { default_days: 0 }, { max_days: 366 },
	{ session_hours: 25 }, { session_hours: 0.5 }, { retention_days: -1 },
	{ aps: [] }, { aps: null }, { aps: [ null ] }, { aps: [ { ...ap, address: '' } ] }, { aps: [ { ...ap, secret: 'short' } ] }, { aps: [ { ...ap, name: 'a\nb' } ] },
	{ aps: [ ap, { ...ap, id: 'b' } ] }
]) {
	const field = keys(bad)[0];

	check(sprintf('problem with %J', bad), v.check_settings({ ...settings, ...bad })?.field,
		(field == 'max_days') ? 'max_days' : field);
}

check('all missing settings are named', v.check_settings({ ...settings, secret: '', cert: '', key: '', ca: '', aps: [] })?.message,
	'To switch on the guest server, also fill in: Shared secret, Access points, Certificate, Private key, CA certificate');

check('listen on all addresses, without this router', v.check_settings({ ...settings, listen_addr: '0.0.0.0' }), null);
check('missing fields', sprintf('%J', v.check_settings({ ...settings, key: '', ca: '' }).fields), sprintf('%J', [ 'key', 'ca' ]));
check('reason', v.check_settings({ ...settings, acct_port: 1822 }).reason, 'same_port');

check('quote', quote("a'b\\c"), "'a\\'b\\\\c'");
check('errors without secrets', find_errors("x : Info: y\nx : Error: bad secret0123456789\nx : Error: worse\n", [ 'secret0123456789' ]), 'bad *** worse');

const seen = {};

for (let i = 0; i < 50; i++) {
	const password = make_password();

	check(`format of a password`, v.is_password(password) && length(split(password, '-')) == 5, true);
	check('unique password', exists(seen, password), false);
	seen[password] = true;
}

// ---- Access points ----

const some = { ...settings, router_is_ap: true, router_name: 'Hall', aps: [
	{ address: '192.0.2.0/25', name: 'All', secret: '' }, { address: '192.0.2.7', name: 'Office', secret: 'own' },
	{ address: '2001:db8::/33', name: '', secret: '' } ] };

for (let address, expected in {
	'192.0.2.1': 'Hall', '192.0.2.7': 'Office', '192.0.2.127': 'All', '192.0.2.128': null, '2001:db8:7fff::1': '', '2001:db8:8000::1': null
})
	check(`access point ${address}`, a.find_access_point(some, address)?.name, expected);

check('own secret', a.find_access_point(some, '192.0.2.7').secret, 'own');
check('shared secret', a.find_access_point(some, '192.0.2.8').secret, settings.secret);
check('no name for a device in a subnet', a.describe_access_point(some, '192.0.2.8').ap_name, '');

const network = { ssid: 'Guests', auth_server: '192.0.2.1', auth_port: '1822', auth_secret: settings.secret,
	acct_server: '192.0.2.1', acct_port: '1823', acct_secret: settings.secret };
const automatic = { ...some, ssid: '' };
const kinds = (more, s) => join(' ', map(a.check_networks(s ?? automatic, [ { ...network, ...more } ]), p => p.kind));

check('automatic name', a.card_network(automatic, [ network, network, { ...network, ssid: 'Other', auth_server: '192.0.2.9' } ]), 'Guests');
check('no automatic name yet', a.card_network(automatic, []), '');
check('no automatic name with two networks', a.card_network(automatic, [ network, { ...network, ssid: 'B' } ]), '');
check('chosen name', a.card_network(some, [ network ]), 'Example Guest');
check('no automatic name with other access points only', a.card_network({ ...automatic, router_is_ap: false }, [ network ]), '');
check('good network', kinds({}), '');
check('wrong secret of the network', kinds({ auth_secret: '/etc/peaphole/server.pem' }), 'wifi_secret');
check('wrong port of the network', kinds({ auth_port: '1812' }), 'wifi_port');
check('network without accounting', kinds({ acct_server: '' }), 'wifi_accounting');
check('no network with this server', kinds({ auth_server: '192.0.2.9' }), 'wifi_none');
check('another network with another server', join(' ', map(a.check_networks(automatic, [ network, { ...network, ssid: 'B', auth_server: '192.0.2.9' } ]), p => p.kind)), '');
check('no network yet', length(a.check_networks(automatic, [])), 0);
check('chosen network with another server', kinds({ ssid: 'Example Guest', auth_server: '192.0.2.9' }, some), 'wifi_server');
check('this router is not switched on', kinds({}, { ...automatic, router_is_ap: false }), 'router_off');
check('this router is not used', kinds({ auth_server: '192.0.2.9' }, { ...automatic, router_is_ap: false }), '');
check('chosen network does not exist', kinds({}, some), 'wifi_missing');

const line = (time, msg) => ({ time: time * 1000, msg: `radiusd[12]: ${msg}` });
const wrong = address => `Dropping packet without response because of error: Received packet from ${address} with invalid Message-Authenticator!  (Shared secret is incorrect.) (from client ap0)`;
const strange = (address, port) => `Ignoring request to auth address 192.0.2.1 port ${port} bound to server outer from unknown client ${address} port 5 proto udp`;
const found = (lines, good) => join(' ', map(a.check_log(some, lines, good ?? {}, 10000), p => `${p.kind}:${p.ap}`));

check('wrong secret', found([ line(9000, wrong('192.0.2.7')) ]), 'secret:192.0.2.7');
check('wrong secret of reports', found([ line(9000, 'Dropping packet without response because of error: Received Accounting-Request packet from client 192.0.2.7 with invalid Request Authenticator!  (Shared secret is incorrect.)') ]), 'secret:192.0.2.7');
check('wrong secret, corrected', found([ line(9000, wrong('192.0.2.7')) ], { '192.0.2.7': 9001 }), '');
check('wrong secret, long ago', found([ line(6000, wrong('192.0.2.7')) ]), '');
check('unknown access point', found([ line(9000, strange('198.51.100.1', 1822)) ]), 'unknown:198.51.100.1');
check('unknown access point, added', found([ line(9000, strange('192.0.2.9', 1822)) ]), '');
check('unknown access point of another server', found([ line(9000, strange('198.51.100.1', 1812)) ]), '');
check('this router asks', length(a.check_log({ ...some, router_is_ap: false, aps: [] }, [ line(9000, strange(some.listen_addr, 1822)) ], {}, 10000)), 0);
check('message in a user name', found([ line(9000, `Login incorrect: [${wrong('192.0.2.7')}]`), line(9000, `Login incorrect: [x\nradiusd[12]: ${wrong('192.0.2.7')}]`) ]), '');
check('many unknown access points', length(a.check_log(some, map([ 1, 2, 3, 4, 5, 6, 7, 8 ], i => line(9000, strange(`198.51.100.${i}`, 1822))), {}, 10000)), 5);

// Genuine answers are in test_access_points.py. Here are only broken ones
const request = make_request(7, { device: 'b2:db:78:11:fe:76', id: '53' }, settings.secret, 1800000000);

for (let answer in [ '', 'x', substr(request.packet, 0, 20), request.packet, chr(41) + chr(7) + chr(0) + chr(20) + substr(request.packet, 4, 16) ])
	check('answer that is not genuine', read_answer(request, answer), null);

// ---- Connections ----

for (let text in [ 'B2-DB-78-11-FE-76', 'b2:db:78:11:fe:76', 'b2db.7811.fe76', 'B2DB7811FE76' ])
	check(`device ${text}`, s.device_address(text), 'b2:db:78:11:fe:76');

check('device that is not an address', s.device_address('phone\\n<b>'), 'phone\\n<b>');

const NOW = 1800000000;
const anna = { name: 'exampleguest', id: '01' }, other = { name: 'other', id: '' };
const guests = [ anna, other ];

function event(time, type, more) {
	const e = { guest: anna, device: 'B2-DB-78-11-FE-76', radio: '02-00-00-00-00-00:Example Guest', ap: '192.0.2.10', id: 'S1',
		seconds: '', received: '', sent: '', delay: '', reason: '', ...(more ?? {}) };

	return join('\t', [ time, type, e.class ?? hexenc(s.guest_key(e.guest)), hexenc(e.user ?? ''), hexenc(e.device),
		hexenc(e.radio), e.ap, hexenc(e.id), e.seconds, e.received, '', e.sent, '1', e.delay, hexenc(e.reason) ]);
}

function play(events, now, hours) {
	const data = s.empty();

	s.apply_events(data, join('\n', events) + '\n', guests, hours ?? 8);
	s.clean(data, guests, hours ?? 8, now, true);

	return data;
}

function check_state(what, data, guest, online, last_seen) {
	check(what, sprintf('%J', s.summarize(data)[s.guest_key(guest)] ?? s.NEVER_SEEN), sprintf('%J', { online, last_seen }));
}

const start = event(NOW, 'Start');
const update = event(NOW + 300, 'Interim-Update', { seconds: '300', received: '10', sent: '20' });
let data, list;

data = play([ event(NOW - 1, 'Access-Accept', { id: '' }), start, update ], NOW + 1199);
list = s.history(data, anna);
check('login and report are one connection', length(list), 1);
check('kind', list[0].kind, 'session');
check('start', list[0].start, NOW);
check('no end yet', list[0].end, 0);
check('network', list[0].network, 'Example Guest');
check('data with more than 32 bits', list[0].downloaded, '4294967316');
check('uploaded', list[0].uploaded, '10');
check('reports', data.reports, true);
check_state('online', data, anna, 1, NOW + 300);
check_state('another guest', data, other, 0, 0);

// The access point went silent
check_state('silent after updates', play([ start, update ], NOW + 1201), anna, 0, NOW + 300);
check_state('silent, never updates', play([ start ], NOW + 8 * 3600), anna, 1, NOW);
check_state('silent, after the session', play([ start ], NOW + 8 * 3600 + 901), anna, 0, NOW);

// ... and came back
data = play([ start, update ], NOW + 2000);
s.apply_events(data, event(NOW + 2100, 'Interim-Update', { seconds: '2100' }), guests, 8);
check_state('back after silence', data, anna, 1, NOW + 2100);
check('back after silence, same connection', length(data.connections), 1);

data = play([ start, event(NOW + 60, 'Stop', { seconds: '60' }), event(NOW + 61, 'Interim-Update', { seconds: '59' }) ], NOW + 70);
check_state('late update after the end', data, anna, 0, NOW + 60);
check('end', s.history(data, anna)[0].end, NOW + 60);

for (let text, expected in { 'Café': 'Café', 'a\tb\nc': 'a?b?c', 'x\xff': 'x?', 'Caf\xc3': 'Caf?', '<b>': '<b>' })
	check(sprintf('text %J', text), s.clean_text(hexenc(text)), expected);

check('zero byte', s.clean_text('00'), '?');
check('text that is not hexadecimal', s.clean_text('xyz'), '');
check('text length', length(s.clean_text(hexenc(LONG + LONG + LONG))), 64);

// Lost messages, and the router started later than the connection
check('only an update', s.history(play([ event(NOW, 'Interim-Update', { seconds: '500' }) ], NOW), anna)[0].start, NOW - 500);
check('only the end', s.history(play([ event(NOW, 'Stop', { seconds: '500' }) ], NOW), anna)[0].start, NOW - 500);
check('delayed', s.history(play([ event(NOW, 'Start', { delay: '7' }) ], NOW), anna)[0].start, NOW - 7);

check_state('two devices', play([ start, event(NOW, 'Start', { device: '02-00-00-00-00-02', id: 'S2' }) ], NOW), anna, 2, NOW);
check_state('one device, moved to another access point',
	play([ start, event(NOW + 5, 'Start', { ap: '192.0.2.11' }) ], NOW + 5), anna, 1, NOW + 5);

for (let type in [ 'Accounting-On', 'Accounting-Off' ]) {
	check_state(type, play([ start, event(NOW + 9, type) ], NOW + 9), anna, 0, NOW);
	check_state(`${type} without a radio`, play([ start, event(NOW + 9, type, { radio: '' }) ], NOW + 9), anna, 0, NOW);
	check_state(`${type} of another radio`, play([ start, event(NOW + 9, type, { radio: 'x' }) ], NOW + 9), anna, 1, NOW);
	check_state(`${type} of another access point`, play([ start, event(NOW + 9, type, { ap: '192.0.2.11' }) ], NOW + 9), anna, 1, NOW);
}

// Who it is
check_state('by name, without a class', play([ event(NOW, 'Start', { class: '', user: 'exampleguest' }) ], NOW), anna, 1, NOW);
check('an earlier guest with this name', length(play([ event(NOW, 'Start', {
	guest: { name: 'exampleguest', id: '00' }, user: 'exampleguest' }) ], NOW).connections), 0);
check('unknown name', length(play([ event(NOW, 'Access-Reject', { class: '', user: 'x' }) ], NOW).connections), 0);

for (let line in [ '', 'x', '\t\t\t', start + '\tx', replace(start, 'Start', 'constructor') ])
	check(sprintf('bad line %J', line), length(play([ line ], NOW).connections), 0);

// Refused logins
list = s.history(play([
	event(NOW, 'Access-Reject', { class: '', user: 'exampleguest', reason: 'mschap: MS-CHAP2-Response is incorrect' }),
	event(NOW + 5, 'Access-Reject', { class: '', user: 'exampleguest' }),
	event(NOW + 9, 'Access-Reject', { class: '', user: 'exampleguest', reason: 'Account expired at x' })
], NOW + 9), anna);
check('refused', sprintf('%J', map(list, c => [ c.kind, c.reason, c.count ])), sprintf('%J', [ [ 'refused', 'expired', 1 ], [ 'refused', 'password', 2 ] ]));
check_state('a refused login is not a visit', play([ event(NOW, 'Access-Reject', { class: '', user: 'exampleguest' }) ], NOW), anna, 0, 0);

// Without reports, only the login is known
data = play([ event(NOW, 'Access-Accept') ], NOW + 5);
check_state('login only', data, anna, 0, NOW);
check('no reports', data.reports, false);

// Limits
let many = [];

for (let i = 0; i < 150; i++)
	push(many, event(NOW + i, 'Stop', { id: `S${i}` }), event(NOW + i, 'Access-Reject', { device: sprintf('%012x', i) }));

list = s.history(play(many, NOW + 150), anna);
check('connections per guest', length(filter(list, c => c.kind == 'session')), 100);
check('refused logins per guest', length(filter(list, c => c.kind == 'refused')), 20);
check('the newest are kept', list[0].start, NOW + 149);
check('too old', length(play([ start, event(NOW + 1, 'Stop') ], NOW + 31 * 86400).connections), 0);

// Network names
for (let text, expected in {
	'02-00-00-00-00-00:Cafe:Guest': 'Cafe:Guest', '020000000000:B: x': 'B: x', '0200.0000.0000:a:b:c': 'a:b:c', '02:00:00:00:00:00:1': '1',
	'02-00-00-00-00-00': '', 'Cafe:Guest': '', '': ''
})
	check(`network of ${text}`, play([ event(NOW, 'Start', { radio: text }) ], NOW).connections[0].network, expected);

// Whom to disconnect
function possible(data, now) {
	const found = s.possible_connections(data, anna, 8, now);

	return join(' ', sort(map(found.connections, c => c.ap))) + (found.incomplete ? ' and more' : '');
}

const login = event(NOW, 'Access-Accept');
const elsewhere = { ap: '192.0.2.11', id: 'S2' };

check('online', possible(play([ login, start ], NOW + 5), NOW + 5), '192.0.2.10');
check('only a login', possible(play([ login ], NOW + 5), NOW + 5), '192.0.2.10');
check('a login after the session', possible(play([ login ], NOW + 8 * 3600), NOW + 8 * 3600), '');
check('ended', possible(play([ login, start, event(NOW + 60, 'Stop') ], NOW + 70), NOW + 70), '');
check('silent', possible(play([ start, update ], NOW + 2000), NOW + 2000), '192.0.2.10');
check('silent, after the session', possible(play([ start, update ], NOW + 300 + 8 * 3600), NOW + 300 + 8 * 3600), '');
check('silent, then a restart', possible(play([ start, update, event(NOW + 3000, 'Accounting-On') ], NOW + 3000), NOW + 3000), '');
check('second access point without reports', possible(play([ login, start, event(NOW + 9, 'Access-Accept', elsewhere) ], NOW + 9), NOW + 9), '192.0.2.10 192.0.2.11');
check('second access point, the first one ended', possible(play([ login, start, event(NOW + 9, 'Access-Accept', elsewhere), event(NOW + 10, 'Stop') ], NOW + 10), NOW + 10), '192.0.2.11');

data = play([ start, update ], NOW + 2000);
s.apply_events(data, event(NOW + 3000, 'Accounting-On'), guests, 8);
check('silent, then a restart later', possible(data, NOW + 3000), '');

many = [ start ];

for (let i = 0; i < 100; i++)
	push(many, event(NOW + i, 'Access-Accept', { device: '02-00-00-00-00-02' }));

check('repeated logins are one connection', length(play(many, NOW + 100).connections), 2);

for (let i = 0; i < 150; i++)
	push(many, event(NOW + 100 + i, 'Access-Accept', { device: sprintf('%012x', i) }), event(NOW + 100 + i, 'Stop', { id: `X${i}` }));

data = play(many, NOW + 300);
check('the history does not push out who is online', length(s.possible_connections(data, anna, 8, NOW + 300).connections), 152);
check('sorted', join(' ', map(data.connections, c => c.seen)), join(' ', sort(map(data.connections, c => c.seen), (a, b) => a - b)));

for (let i = 0; i < 100; i++)
	push(many, event(NOW + 300 + i, 'Access-Accept', { device: sprintf('%012x', 1000 + i) }));

check('too many devices are noticed', s.possible_connections(play(many, NOW + 400), anna, 8, NOW + 400).incomplete, true);
check('nothing is changed without need', s.clean(play([ start ], NOW), guests, 8, NOW, false), false);

// Connections that must not exist
const ended = [ { ...anna, expires: NOW + 1000 }, { ...other, expires: NOW + 1000 } ];
const unwanted = (data, now) => join(' ', map(s.take_unwanted(data, ended, 8, now), c => c.device));
const gone = { guest: { name: 'exampleguest', id: '00' }, user: 'exampleguest' };

data = play([ start, event(NOW + 900, 'Interim-Update') ], NOW + 1100);
check('usual end', unwanted(data, NOW + 1100), '');
s.apply_events(data, event(NOW + 1200, 'Interim-Update'), guests, 8);
check('online after the end', unwanted(data, NOW + 1200), 'b2:db:78:11:fe:76');
check('is asked only once', unwanted(data, NOW + 1210), '');
s.apply_events(data, event(NOW + 1500, 'Interim-Update'), guests, 8);
check('is asked again after an update', unwanted(data, NOW + 1500), 'b2:db:78:11:fe:76');
data = play([ event(NOW, 'Start', gone), event(NOW + 5, 'Interim-Update', gone) ], NOW + 5);
check('a removed guest', unwanted(data, NOW + 5), 'b2:db:78:11:fe:76');
check('a removed guest, once', unwanted(data, NOW + 5), '');
check('a removed guest who left', unwanted(play([ event(NOW, 'Start', gone), event(NOW + 5, 'Stop', gone) ], NOW + 5), NOW + 5), '');

// The router starts with the clock three days back, and gets the time later
const LATE = 3 * 86400;

data = s.empty();
let fix = s.adjust_clock(data, NOW - LATE, NOW - LATE + 60);
s.apply_events(data, event(NOW - LATE + 50, 'Start'), guests, 8, fix);
s.clean(data, guests, 8, NOW - LATE + 60, true);
fix = s.adjust_clock(data, NOW, NOW + 90);
s.apply_events(data, event(NOW - LATE + 70, 'Start', { id: 'S2', device: '02-00-00-00-00-02' }), guests, 8, fix);
s.clean(data, guests, 8, NOW + 90, true);
check('times after the clock was set', join(' ', map(data.connections, c => c.start - NOW)), '50 70');
check_state('online after the clock was set', data, anna, 2, NOW + 70);
fix = s.adjust_clock(data, NOW + 3, NOW + 100);
check('the clock only drifts', data.connections[0].start, NOW + 50);
check('time before the start', fix(5), NOW + 3);

// Somebody sends as much as possible. Without an index, this takes minutes
many = [];

for (let i = 0; i < 1500; i++)
	push(many, event(NOW + i, i % 3 ? 'Start' : 'Access-Reject', { id: `S${i}`, device: sprintf('%012x', i), class: i % 3 ? null : '', user: 'exampleguest' }));

const before = clock(true);
play(many, NOW + 1500);
const seconds = clock(true)[0] - before[0];

check(`1500 lines in ${seconds} seconds`, seconds < 12, true);
printf('1500 lines: %d s\n', seconds);

print(failed ? `${failed} checks failed\n` : 'All unit checks passed\n');
exit(failed ? 1 : 0);
