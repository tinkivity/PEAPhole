// The guest server: a FreeRADIUS process of its own, with generated configuration

'use strict';

import { connect } from 'ubus';
import * as fs from 'fs';
import { RUN, failure, log, run } from 'peaphole.common';
import { list_access_points } from 'peaphole.access_points';
import { check_settings } from 'peaphole.validate';
import { REPORT_INTERVAL, guest_key } from 'peaphole.sessions';

const ACTIVE = `${RUN}/active`;
const STATE = `${RUN}/state.json`;
const TEMPLATES = '/usr/share/peaphole';
const CLOCK_FILES = [ `${RUN}/clock`, '/var/state/dnsmasqsec' ];
const GENERATED = [ 'radiusd.conf', 'accounts' ];
// Copies of the files in the settings, so that guests can be changed while somebody replaces those
const CERTIFICATES = { cert: 'cert.pem', key: 'key.pem', ca: 'ca.pem' };
const MAX_CERTIFICATE = 256 * 1024;
const LIBRARIES = '/usr/lib/freeradius3';
const START_TIMEOUT = 10000;
const POLL = 50;

function make_directory() {
	if (!fs.access(RUN))
		fs.mkdir(RUN, 0700);
}

function remove_directory(path) {
	for (let name in fs.lsdir(path) ?? [])
		fs.unlink(`${path}/${name}`);

	fs.rmdir(path);
}

// Deletes everything that PEAPhole keeps in memory. The server must be stopped
export function remove_run_directory() {
	remove_directory(`${RUN}/uci`);

	for (let name in fs.lsdir(RUN) ?? [])
		if (match(name, /^conf\./))
			remove_directory(`${RUN}/${name}`);

	remove_directory(RUN);
};

function write_file(path, content) {
	const file = fs.open(path, 'w', 0600);

	if (!file)
		return false;

	const written = file.write(content);

	return file.close() && written == length(content);
}

function load_state() {
	try {
		return json(fs.readfile(STATE));
	}
	catch (e) {
		return {};
	}
}

function save_state(state) {
	if (write_file(`${STATE}.new`, sprintf('%J', state)))
		fs.rename(`${STATE}.new`, STATE);
}

// Keeps a problem with the saved configuration for the page. The server goes on running as before
export function save_problem(message) {
	save_state({ ...load_state(), check: false, message });
};

// ---- Certificate ----

function parse_date(text) {
	const d = match(text, /([0-9]{4})-([0-9]{2})-([0-9]{2}) ([0-9]{2}):([0-9]{2}):([0-9]{2})Z/);

	return d ? timegm({ year: +d[1], mon: +d[2], mday: +d[3], hour: +d[4], min: +d[5], sec: +d[6] }) : 0;
}

// Only files: reading a device could take forever
function read_file(path) {
	const info = fs.stat(path);

	return (info?.type == 'file' && info.size <= MAX_CERTIFICATE) ? fs.readfile(path) : null;
}

function read_certificate(path) {
	const output = `${RUN}/certificate`;
	const done = run([ 'openssl', 'x509', '-in', path, '-noout', '-out', output, '-subject', '-startdate',
		'-enddate', '-fingerprint', '-sha256', '-dateopt', 'iso_8601', '-nameopt', 'sep_multiline,utf8,sname',
		'-ext', 'subjectAltName' ]);
	const text = fs.readfile(output) ?? '';

	fs.unlink(output);

	const fingerprint = match(text, /sha256 Fingerprint=([0-9A-F:]+)/i)?.[1];

	if (!done || !fingerprint)
		return null;

	return {
		name: match(text, /\n *CN=([^\n]+)/)?.[1] ?? match(text, /DNS:([^,\n ]+)/)?.[1] ?? '',
		fingerprint,
		not_before: parse_date(match(text, /notBefore=([^\n]+)/)?.[1] ?? ''),
		not_after: parse_date(match(text, /notAfter=([^\n]+)/)?.[1] ?? '')
	};
}

// ---- Process ----

function find_instance(ubus) {
	return ubus.call('service', 'list', { name: 'peaphole' })?.peaphole?.instances?.guests;
}

function listens(pid, port) {
	const suffix = sprintf(':%04X', port);
	const sockets = {};

	for (let path in [ '/proc/net/udp', '/proc/net/udp6' ]) {
		for (let line in split(fs.readfile(path) ?? '', '\n')) {
			const fields = split(trim(line), /[ \t]+/);

			if (substr(fields[1] ?? '', -5) == suffix)
				sockets[`socket:[${fields[9]}]`] = true;
		}
	}

	for (let name in fs.lsdir(`/proc/${pid}/fd`) ?? [])
		if (sockets[fs.readlink(`/proc/${pid}/fd/${name}`)])
			return true;

	return false;
}

function is_running(port) {
	const instance = find_instance(connect());

	return !!instance?.running && !!port && listens(instance.pid, port);
}

// procd applies a change by hand after "reload_config"
const TRIGGERS = map([ 'peaphole', 'peaphole_guests' ], config => [ 'config.change',
	[ 'if', [ 'eq', 'package', config ], [ 'run_script', '/etc/init.d/peaphole', 'reload' ] ], 1000 ]);

// Takes over the reports regularly, and earlier if there are many. The server only adds to the file
const COLLECTOR = `while sleep 5; do
	waited=$((waited + 5))
	[ $waited -ge ${REPORT_INTERVAL} ] || [ -n "$(find ${RUN}/events -size +128k 2>/dev/null)" ] || continue
	waited=0
	/usr/libexec/peaphole collect
done`;

// Starts the server with the active configuration, or restarts it if it runs with another one.
// Waits until it listens
function start(port) {
	const ubus = connect();
	const old = find_instance(ubus);
	const directory = `${RUN}/${fs.readlink(ACTIVE)}`;
	const same = old?.command?.[-1] == directory;

	if (same && old.running && listens(old.pid, port))
		return true;

	ubus.call('service', 'set', {
		name: 'peaphole',
		triggers: TRIGGERS,
		instances: {
			guests: {
				// Every configuration has a new directory. procd restarts the process if the command
				// has changed
				command: [ '/usr/sbin/radiusd', '-s', '-d', directory ],
				env: { LD_LIBRARY_PATH: LIBRARIES, PEAPHOLE_CONF: directory },
				// Without a limit: at boot, the listen address may appear later than the server
				respawn: [ '3600', '5', '0' ]
			},
			collector: {
				command: [ '/bin/sh', '-c', COLLECTOR ],
				respawn: []
			}
		}
	});

	let stopped = 0;

	for (let waited = 0; waited < START_TIMEOUT; waited += POLL) {
		const now = find_instance(ubus);

		// With the same command, procd may just have started it again after it ended
		if (now?.running && (same || now.pid != old?.pid)) {
			if (listens(now.pid, port))
				return true;

			stopped = 0;
		}
		else if (!now?.running && ++stopped > 4) {
			// It ended by itself. procd would try again only after some seconds
			return false;
		}

		sleep(POLL);
	}

	return false;
}

// If the server is only switched off in the settings, procd goes on watching them
export function stop(watch) {
	const ubus = connect();
	const pid = find_instance(ubus)?.pid;

	if (watch)
		ubus.call('service', 'set', { name: 'peaphole', triggers: TRIGGERS, instances: {} });
	else
		ubus.call('service', 'delete', { name: 'peaphole' });

	for (let waited = 0; pid && fs.access(`/proc/${pid}`) && waited < START_TIMEOUT; waited += POLL)
		sleep(POLL);

	const revision = fs.readlink(ACTIVE);

	if (revision) {
		fs.unlink(ACTIVE);
		remove_directory(`${RUN}/${revision}`);
	}

	fs.unlink(STATE);
};

// ---- Configuration ----

export function quote(value) {
	return `'${replace(replace(value, /\\/g, '\\\\'), /'/g, "\\'")}'`;
};

// The errors in the output of FreeRADIUS, without secrets
export function find_errors(output, secrets) {
	const problems = [];

	for (let line in split(output, '\n')) {
		const problem = match(line, /Error: (.+)$/)?.[1];

		if (problem)
			push(problems, problem);
	}

	let text = join(' ', problems);

	for (let secret in secrets)
		text = join('***', split(text, secret));

	return substr(text, 0, 500);
};

function same_content(a, b) {
	for (let name in [ ...GENERATED, ...values(CERTIFICATES) ])
		if (fs.readfile(`${a}/${name}`) !== fs.readfile(`${b}/${name}`))
			return false;

	return true;
}

// Writes and checks the files. Returns { revision, cert } or an error. With "keep_certificate", the files
// of the running server are used again
function prepare(settings, guests, keep_certificate) {
	const problem = check_settings(settings);

	if (problem)
		return failure('invalid_settings', problem.message, problem);

	const files = {};

	for (let field, name in CERTIFICATES) {
		files[name] = (keep_certificate ? read_file(`${ACTIVE}/${name}`) : null) ?? read_file(settings[field]);

		if (files[name] == null)
			return failure('cert_invalid', `Cannot read ${settings[field]}`, { field, reason: 'unreadable' });
	}

	const revision = `conf.${time()}.${clock(true)[1]}`;
	const directory = `${RUN}/${revision}`;
	const clients = list_access_points(settings);

	const write = (name, content) => write_file(`${directory}/${name}`, content);
	const give_up = error => {
		remove_directory(directory);
		return error;
	};

	fs.mkdir(directory, 0700);

	for (let name, content in files)
		if (!write(name, content))
			return give_up(failure('save_failed', 'Cannot write the FreeRADIUS files'));

	const cert = read_certificate(`${directory}/${CERTIFICATES.cert}`);

	if (!cert)
		return give_up(failure('cert_invalid', `${settings.cert} is not a certificate in PEM format`, { field: 'cert', reason: 'not_pem' }));

	const scope = { settings, clients, guests, cert, quote, guest_key, RUN, REPORT_INTERVAL, CERTIFICATES };

	for (let name in GENERATED)
		if (!write(name, render(`${TEMPLATES}/${name}.ut`, scope)))
			return give_up(failure('save_failed', 'Cannot write the FreeRADIUS files'));

	const report = `${RUN}/check.log`;

	fs.unlink(report);

	const good = run([ 'env', `LD_LIBRARY_PATH=${LIBRARIES}`, `PEAPHOLE_CONF=${directory}`,
		'/usr/sbin/radiusd', '-C', '-l', report, '-d', directory ]);
	const message = good ? '' : find_errors(fs.readfile(report) ?? '', [
		...map(clients, ap => ap.secret), ...map(guests, guest => guest.password) ]);

	fs.unlink(report);

	if (!good)
		return give_up(failure('check_failed', message));

	return { revision, cert };
}

function activate(revision) {
	fs.unlink(`${ACTIVE}.new`);

	return fs.symlink(revision, `${ACTIVE}.new`) && fs.rename(`${ACTIVE}.new`, ACTIVE);
}

// Makes a configuration the active one, and calls save() to store it once the server runs with it.
// Without save(), the configuration is the one in UCI. Returns undefined or an error. After an
// error, the previous configuration is active again
export function apply(settings, guests, save, keep_certificate) {
	const old_state = load_state();
	const next = prepare(settings, guests, keep_certificate);

	if (next.error) {
		if (!save)
			save_state({ ...old_state, check: false, message: next.message });

		return next;
	}

	const state = { check: true, message: '', cert: next.cert, port: settings.listen_port };
	const previous = fs.readlink(ACTIVE);
	let result;

	if (previous && same_content(`${RUN}/${previous}`, `${RUN}/${next.revision}`)) {
		remove_directory(`${RUN}/${next.revision}`);
		next.revision = previous;
	}

	if (next.revision != previous && !activate(next.revision))
		result = failure('save_failed', 'Cannot write the FreeRADIUS files');
	else if (!start(settings.listen_port))
		result = failure('start_failed',
			`The guest server cannot listen on ${settings.listen_addr} ports ${settings.listen_port} and ${settings.acct_port}`);
	else if (save && !save())
		result = failure('save_failed', 'Cannot write the configuration');

	if (!result) {
		save_state(state);

		if (previous && previous != next.revision)
			remove_directory(`${RUN}/${previous}`);

		return;
	}

	if (previous && previous != next.revision) {
		activate(previous);
		start(old_state.port);
		remove_directory(`${RUN}/${next.revision}`);

		if (!save)
			save_state({ ...old_state, check: false, message: result.message });
	}
	else if (!previous && save) {
		stop();
	}
	else if (!previous) {
		// There is nothing to go back to. procd keeps trying, as the address may appear later
		save_state(state);
	}

	return result;
};

// Checks what only matters when settings are changed. A certificate that expires later must not
// keep the server from starting
export function check_certificate(settings) {
	const problem = (field, reason, message) => failure('cert_invalid', message, { field, reason });

	for (let field in keys(CERTIFICATES))
		if (read_file(settings[field]) == null)
			return problem(field, 'unreadable', `Cannot read ${settings[field]}`);

	const cert = read_certificate(settings.cert);
	const now = time();

	if (!cert)
		return problem('cert', 'not_pem', `${settings.cert} is not a certificate in PEM format`);

	if (cert.not_before > now || cert.not_after <= now)
		return problem('cert', 'expired', 'The server certificate is expired or not valid yet, according to the clock of the router');

	if (!run([ 'openssl', 'verify', '-partial_chain', '-purpose', 'sslserver',
		'-CAfile', settings.ca, '-untrusted', settings.cert, settings.cert ]))
		return problem('ca', 'wrong_ca', 'The server certificate was not issued by this CA for a server');
};

// Whether somebody has started the server. It may still not run, because something is wrong
export function is_started() {
	return load_state().check != null;
};

export function get_state() {
	const state = load_state();

	return {
		running: is_running(state.port),
		check: state.check ?? null,
		message: state.message ?? '',
		cert: state.cert ?? null,
		clock: length(filter(CLOCK_FILES, path => fs.access(path))) > 0
	};
};

// Calls the function, and turns an exception into a failure
export function guard(call) {
	try {
		return call();
	}
	catch (e) {
		log('err', `${e.type}: ${e.message}`);

		return failure('internal', 'Unexpected error. See the system log');
	}
};

// Calls the function while no other process changes anything
export function with_lock(call) {
	make_directory();

	const file = fs.open(`${RUN}/lock`, 'w', 0600);

	if (!file?.lock('x'))
		return failure('internal', 'Cannot get the lock');

	const result = guard(call);

	file.close();

	return result;
};
