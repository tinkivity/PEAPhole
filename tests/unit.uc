// Unit tests of the input rules and the password generator. Runs on a router, needs no server

'use strict';

import * as v from 'peaphole.validate';
import { make_password } from 'peaphole.api';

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
	enabled: true, ssid: 'Example Guest', listen_addr: '192.0.2.1', listen_port: 1822,
	cert: '/a', key: '/b', ca: '/c', default_days: 7, max_days: 90, session_hours: 8, retention_days: 30,
	aps: [ { id: 'a', address: '192.0.2.2', secret: '0123456789abcdef' } ]
};
const ap = settings.aps[0];

check('good settings', v.check_settings(settings), null);
check('empty settings, off', v.check_settings({
	...settings, enabled: false, ssid: '', listen_addr: '', cert: '', key: '', ca: '', aps: [] }), null);

for (let bad in [
	{ enabled: 1 }, { enabled: 'true' }, { ssid: '' }, { ssid: LONG + 'x' }, { ssid: 'a\nb' }, { ssid: null },
	{ listen_addr: '' }, { listen_addr: 'router' }, { listen_port: 0 }, { listen_port: 65536 }, { listen_port: '1822' },
	{ cert: '' }, { key: 'b' }, { ca: '/c d' }, { default_days: 91 }, { default_days: 0 }, { max_days: 366 },
	{ session_hours: 25 }, { session_hours: 0.5 }, { retention_days: -1 },
	{ aps: [] }, { aps: null }, { aps: [ null ] }, { aps: [ { ...ap, address: '' } ] }, { aps: [ { ...ap, secret: 'short' } ] },
	{ aps: [ ap, { ...ap, id: 'b' } ] }
]) {
	const field = keys(bad)[0];

	check(sprintf('problem with %J', bad), v.check_settings({ ...settings, ...bad })?.field,
		(field == 'max_days') ? 'max_days' : field);
}

const seen = {};

for (let i = 0; i < 50; i++) {
	const password = make_password();

	check(`format of a password`, v.is_password(password) && length(split(password, '-')) == 5, true);
	check('unique password', exists(seen, password), false);
	seen[password] = true;
}

print(failed ? `${failed} checks failed\n` : 'All unit checks passed\n');
exit(failed ? 1 : 0);
